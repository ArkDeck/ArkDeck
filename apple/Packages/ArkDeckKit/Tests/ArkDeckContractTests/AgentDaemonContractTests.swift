@testable import ArkDeckClientKit
import CryptoKit
import Darwin
import XCTest

@testable import ArkDeckAgentClient
@testable import ArkDeckAgentDaemon
@testable import ArkDeckBootstrap
@testable import ArkDeckCore
@testable import ArkDeckOpenHarmony
@testable import ArkDeckProcess
@testable import ArkDeckRuntime
@testable import ArkDeckStorage
@testable import ArkDeckWorkflows

/// Anti-hang bound for the daemon fixtures that hand real work to another
/// thread and wait for it to arrive somewhere. It is not a contract bound: the
/// assertions around each wait decide the outcome, and an expired wait reports
/// only that the host never got there.
///
/// The five seconds this replaced sat inside the noise of a saturated
/// `swift test --parallel --num-workers 4` run. The graceful-drain fixture
/// takes 0.98 s on an idle host and 2.4–7.1 s under host load, and it failed
/// on CI as well as in a full local parallel run while passing in isolation.
/// This is set far above any stall observed there and still fails a genuine
/// deadlock well inside one test.
let daemonRendezvousTimeout: TimeInterval = 60

/// A one-shot gate an `async` dispatcher can park on until a fixture opens it.
/// Waiting suspends the calling task instead of blocking a cooperative-pool
/// thread, which an `async` function must never do.
final class DispatchGate: @unchecked Sendable {
  let mutex = NSLock()
  var isOpen = false
  var parked: [CheckedContinuation<Void, Never>] = []

  func open() {
    mutex.lock()
    guard !isOpen else { return mutex.unlock() }
    isOpen = true
    let resumed = parked
    parked = []
    mutex.unlock()
    for continuation in resumed { continuation.resume() }
  }

  func wait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      mutex.lock()
      if isOpen {
        mutex.unlock()
        continuation.resume()
      } else {
        parked.append(continuation)
        mutex.unlock()
      }
    }
  }
}

func availableDaemonLoopbackPort() throws -> UInt16 {
  let descriptor = socket(AF_INET, SOCK_STREAM, 0)
  guard descriptor >= 0 else { throw POSIXError(.ENOTSOCK) }
  defer { close(descriptor) }
  var address = sockaddr_in(
    sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
    sin_family: sa_family_t(AF_INET), sin_port: 0,
    sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
    sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
  let bound = withUnsafePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  guard bound == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE) }
  var length = socklen_t(MemoryLayout<sockaddr_in>.size)
  let named = withUnsafeMutablePointer(to: &address) { pointer in
    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      getsockname(descriptor, $0, &length)
    }
  }
  guard named == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
  return UInt16(bigEndian: address.sin_port)
}

final class AgentDaemonContractTests: XCTestCase {
  var stateDirectory: URL!
  var server: AgentDaemonServer?

  override func setUpWithError() throws {
    stateDirectory = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-daemon-tests", directoryHint: .isDirectory)
      .appending(path: UUID().uuidString.prefix(8).lowercased(), directoryHint: .isDirectory)
  }

  override func tearDownWithError() throws {
    server?.stop()
    server = nil
    if let stateDirectory { try? FileManager.default.removeItem(at: stateDirectory) }
  }

  struct FactsPort: HDCObservationFactsPort {
    func currentFacts(targetID: String) async throws -> ProviderFacts {
      ProviderFacts(
        providerID: "hdc", toolVersion: "3.2.0f",
        toolSHA256: String(repeating: "a", count: 64), serverFacts: [:],
        targetID: targetID, bindingRevision: 7,
        deviceIdentitySHA256:
          "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
        executionConnectKey: "150100424a544e4600",
        deviceMode: nil, buildFingerprint: nil,
        profileID: "openharmony-standard@1", collectedAtUTC: "2026-07-29T00:00:00Z")
    }
  }

  struct HappyDispatcher: RuntimeProcessDispatching {
    func dispatch(_ plan: TypedProcessPlan) async throws -> ProviderProcessReceipt {
      switch plan.action {
      case .hdc(.observeTool):
        return ProviderProcessReceipt(
          exitStatus: 0, stdout: Data("Ver: 3.2.0f\n".utf8), stderr: Data(),
          stdoutTruncated: false, durationSeconds: 0.01)
      case .hdc(.observeServer):
        // checkserver has its own shape; a fake that returned the `-v`
        // shape here is what let the real defect through to hardware.
        return ProviderProcessReceipt(
          exitStatus: 0,
          stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n".utf8),
          stderr: Data(), stdoutTruncated: false, durationSeconds: 0.01)
      case .hdc(.observeDevice), .hdc(.listDeviceCandidates):
        return ProviderProcessReceipt(
          exitStatus: 0,
          stdout: Data("150100424a544e4600\t\tUSB\tConnected\tlocalhost\n".utf8),
          stderr: Data(), stdoutTruncated: false, durationSeconds: 0.01)
      case .hdc(.queryProperty(.productName)):
        return ProviderProcessReceipt(
          exitStatus: 0, stdout: Data("OpenHarmony Reference Device\n".utf8), stderr: Data(),
          stdoutTruncated: false, durationSeconds: 0.01)
      case .hdc(.queryProperty(.fullBuildVersion)):
        return ProviderProcessReceipt(
          exitStatus: 0, stdout: Data("OpenHarmony-4.1-release\n".utf8), stderr: Data(),
          stdoutTruncated: false, durationSeconds: 0.01)
      default:
        throw RuntimeDispatchFailure.failed("unexpected action")
      }
    }
  }

  struct FailingDispatcher: RuntimeProcessDispatching {
    func dispatch(_ plan: TypedProcessPlan) async throws -> ProviderProcessReceipt {
      throw RuntimeDispatchFailure.failed("fixture detail that clients must not classify")
    }
  }

  /// Holds every dispatch until the fixture releases it, and announces each
  /// arrival. This replaced a fixed 150 ms sleep per dispatch: the sleep both
  /// left the "is the request still in flight?" question to a wall-clock bet
  /// and charged the drain budget ~750 ms of invented latency, one sleep per
  /// dispatch `observe.device` makes.
  final class GatedDispatcher: RuntimeProcessDispatching, @unchecked Sendable {
    let dispatchArrived = DispatchSemaphore(value: 0)
    private let gate = DispatchGate()

    func dispatch(_ plan: TypedProcessPlan) async throws -> ProviderProcessReceipt {
      dispatchArrived.signal()
      await gate.wait()
      return try await HappyDispatcher().dispatch(plan)
    }

    /// Let the parked dispatch — and every later one — through.
    func release() { gate.open() }
  }

  final class ProgressGatedDispatcher: RuntimeProcessDispatching, @unchecked Sendable {
    let dispatchArrived = DispatchSemaphore(value: 0)
    private let gate = DispatchGate()

    func dispatch(_ plan: TypedProcessPlan) async throws -> ProviderProcessReceipt {
      dispatchArrived.signal()
      await gate.wait()
      return try await HappyDispatcher().dispatch(plan)
    }

    func dispatch(
      _ plan: TypedProcessPlan,
      progress: @escaping RuntimeProcessProgressHandler
    ) async throws -> ProviderProcessReceipt {
      await progress(
        RuntimeProcessProgress(
          phase: .writing,
          unitName: "system",
          completedUnitCount: 4,
          totalUnitCount: 9,
          currentUnitPercent: 35))
      return try await dispatch(plan)
    }

    func release() { gate.open() }
  }

  /// Wait for `semaphore` without blocking a cooperative-pool thread: the
  /// block happens on a Dispatch worker while the test task suspends.
  func waitForSemaphore(
    _ semaphore: DispatchSemaphore, timeout: TimeInterval
  ) async -> DispatchTimeoutResult {
    await withCheckedContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(returning: semaphore.wait(timeout: .now() + timeout))
      }
    }
  }

  /// §13.2: `operation describe` carried none of the fields an Agent needs to
  /// decide *whether* to submit — only enough to build the request.
  ///
  /// Which effects the operation may reach and what authorises each of them,
  /// what the plan does step by step and whether any of it compensates, what it
  /// will produce and how private that is: all of it was in the catalog and
  /// none of it was reachable from an installed daemon.
  func testOperationDescribeCarriesTheDecisionFieldsNotJustTheInputContract() async throws {
    let (handler, _) = try makeStack()
    let response = try await request(
      handler, method: "operation.describe",
      params: ["reference": .string("capture.diagnostics@1")])
    guard case .object(let result)? = response.result else {
      return XCTFail("describe must return a bound object")
    }
    XCTAssertTrue(response.ok)

    for key in [
      "permittedEffects", "authorization", "defaultPolicyIssuanceEnabled", "concurrencyKey",
      "outputByteBudget", "preflightAttempts", "profiles", "steps", "artifacts",
      "completeOverwriteRecovery", "aliasFor",
    ] {
      XCTAssertNotNil(result[key], "describe must publish \(key)")
    }
    // The fields it already had must survive: this is additive.
    for key in ["reference", "title", "inputs", "outputs", "exampleRequest", "availability"] {
      XCTAssertNotNil(result[key], "\(key) must not have been dropped")
    }

    guard case .array(let steps)? = result["steps"], case .object(let step)? = steps.first
    else { return XCTFail("a diagnostics capture declares steps") }
    for key in ["stepId", "kind", "effect", "cancellation", "binding", "optional", "compensation"]
    {
      XCTAssertNotNil(step[key], "a projected step must carry \(key)")
    }

    guard case .array(let artifacts)? = result["artifacts"],
      case .object(let artifact)? = artifacts.first
    else { return XCTFail("a diagnostics capture declares artifacts") }
    // Privacy decides whether reading or exporting needs an explicit opt-in, so
    // a caller has to be able to see it before it starts the work.
    XCTAssertNotNil(artifact["privacy"])
    XCTAssertNotNil(artifact["role"])
    XCTAssertNotNil(artifact["retentionClass"])
  }

  /// §6.1 asks the list to carry alias lineage, effect, binding and profile, so
  /// an Agent can narrow the catalog without one describe call per operation.
  func testOperationListCarriesEnoughToNarrowTheCatalog() async throws {
    let (handler, _) = try makeStack()
    let response = try await request(handler, method: "operation.list")
    guard case .array(let rows)? = response.result, case .object(let row)? = rows.first else {
      return XCTFail("operation.list must return an array of objects")
    }
    for key in [
      "reference", "canonicalReference", "aliasFor", "minimumEffect", "binding", "profiles",
      "availability", "reasons", "reasonCodes", "reasonOrigins",
    ] {
      XCTAssertNotNil(row[key], "operation.list must publish \(key)")
    }
  }

  /// §13.2: `target show` is not an alias of `target.list`.
  ///
  /// A caller deciding whether it can drive a device needs the binding it will
  /// pin, the identity that binding is against, and the last facts the Runtime
  /// confirmed. `target.list` publishes none of the last two, so the only way
  /// to learn them was to adopt and see.
  func testTargetShowReturnsTheBindingIdentityAndFactsThatTargetListOmits() async throws {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-show", directoryHint: .isDirectory))
    let identity = String(repeating: "b", count: 64)
    let target = try targets.adopt(
      stableIdentitySHA256: identity,
      connectKey: "fixture-connect-key", toolVersion: "3.2.0f",
      nowUTC: "2026-08-08T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(targetStore: targets)

    let response = try await request(
      handler, method: "target.show", params: ["targetId": .string(target.targetID)])
    guard case .object(let result)? = response.result else {
      return XCTFail("target.show must return a bound object")
    }
    XCTAssertTrue(response.ok)
    XCTAssertEqual(result["targetId"], .string(target.targetID))
    XCTAssertEqual(result["bindingRevision"], .integer(Int64(target.bindingRevision)))
    XCTAssertEqual(result["toolVersion"], .string("3.2.0f"))
    XCTAssertEqual(result["adoptedAtUtc"], .string("2026-08-08T00:00:00Z"))
    // The three fields `target.list` does not publish.
    XCTAssertEqual(result["connectKey"], .string("fixture-connect-key"))
    XCTAssertEqual(result["stablePhysicalIdentitySha256"], .string(identity))
    XCTAssertNotNil(result["observedFacts"], "the key is present even with no facts yet")
    // No bootstrap is configured in this stack, so live state is absent rather
    // than invented: an unobserved device must not read as offline.
    XCTAssertEqual(result["live"], .null)

    let listed = try await request(handler, method: "target.list")
    guard case .array(let rows)? = listed.result, case .object(let row)? = rows.first else {
      return XCTFail("target.list must still return its compact array")
    }
    XCTAssertNil(
      row["connectKey"],
      "target.list stays the compact projection; widening it would be the breaking change §12 "
        + "defers to 2.x")
  }

  func testTargetShowFailsClosedOnAnUnknownOrMissingTarget() async throws {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-show-missing", directoryHint: .isDirectory))
    let (handler, _) = try makeStack(targetStore: targets)

    let unknown = try await request(
      handler, method: "target.show", params: ["targetId": .string("target-missing")])
    XCTAssertFalse(unknown.ok)
    XCTAssertEqual(unknown.error?.code, "notFound")

    let missing = try await request(handler, method: "target.show")
    XCTAssertFalse(missing.ok)
    XCTAssertEqual(missing.error?.code, "invalidParams")

    let empty = try await request(
      handler, method: "target.show", params: ["targetId": .string("")])
    XCTAssertFalse(empty.ok)
    XCTAssertEqual(empty.error?.code, "invalidParams")
  }

  func testTargetDisplayNameIsADurableCASResourceSeparateFromIdentity() async throws {
    let directory = stateDirectory.appending(
      path: "targets-display-name", directoryHint: .isDirectory)
    let targets = try RuntimeTargetStore(directoryURL: directory)
    let adopted = try targets.adopt(
      stableIdentitySHA256: String(repeating: "d", count: 64),
      connectKey: "display-name-device", toolVersion: "3.2.0f",
      nowUTC: "2026-09-01T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(targetStore: targets)

    let initial = try await targetRequest(
      handler, method: "target.show", params: ["targetId": .string(adopted.targetID)])
    guard case .object(let initialFields)? = initial.result else {
      return XCTFail("target.show must expose the display-name resource")
    }
    XCTAssertEqual(initialFields["displayName"], .null)
    XCTAssertEqual(initialFields["displayNameGeneration"], .string("1"))

    let set = try await targetRequest(
      handler, method: "target.display-name.set",
      params: [
        "targetId": .string(adopted.targetID),
        "expectedGeneration": .string("1"),
        "name": .string("Lab device"),
      ])
    guard case .object(let setFields)? = set.result else {
      return XCTFail("set must return the complete resource")
    }
    XCTAssertEqual(setFields["schemaVersion"], .string("arkdeck.target-display-name/1"))
    XCTAssertEqual(setFields["name"], .string("Lab device"))
    XCTAssertEqual(setFields["generation"], .string("2"))

    let staleSet = try await targetRequest(
      handler, method: "target.display-name.set",
      params: [
        "targetId": .string(adopted.targetID),
        "expectedGeneration": .string("1"),
        "name": .string("Stale write"),
      ])
    XCTAssertEqual(staleSet.error?.code, "resourceConflict")
    XCTAssertEqual(staleSet.error?.details?["newDispatchCount"], .integer(0))

    let stale = try await targetRequest(
      handler, method: "target.display-name.clear",
      params: [
        "targetId": .string(adopted.targetID),
        "expectedGeneration": .string("1"),
      ])
    XCTAssertFalse(stale.ok)
    XCTAssertEqual(stale.error?.code, "resourceConflict")
    XCTAssertEqual(stale.error?.details?["phase"], .string("targetDisplayNameOwner"))
    XCTAssertEqual(stale.error?.details?["newDispatchCount"], .integer(0))

    let listed = try await request(handler, method: "target.list")
    guard case .array(let rows)? = listed.result, case .object(let row)? = rows.first else {
      return XCTFail("target.list must expose active display names")
    }
    XCTAssertEqual(row["displayName"], .string("Lab device"))
    XCTAssertEqual(row["displayNameGeneration"], .string("2"))

    let cleared = try await targetRequest(
      handler, method: "target.display-name.clear",
      params: [
        "targetId": .string(adopted.targetID),
        "expectedGeneration": .string("2"),
      ])
    guard case .object(let clearedFields)? = cleared.result else {
      return XCTFail("clear must return the complete resource")
    }
    XCTAssertEqual(clearedFields["name"], .null)
    XCTAssertEqual(clearedFields["generation"], .string("3"))

    let reloaded = try RuntimeTargetStore(directoryURL: directory)
    XCTAssertEqual(try reloaded.targetDisplayName(targetID: adopted.targetID).generation, 3)
    XCTAssertNil(try reloaded.targetDisplayName(targetID: adopted.targetID).name)
    XCTAssertEqual(
      try reloaded.find(targetID: adopted.targetID), adopted,
      "presentation mutations must not rewrite target identity or binding")
    if let destination = ProcessInfo.processInfo.environment["ARKDECK_SWIFT_TARGET_COPY"] {
      // Copy actual Swift owner bytes from this synthetic contract fixture.
      // This export is format evidence, never hardware acceptance.
      let output = URL(filePath: destination)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
      for name in ["targets.json", "target-display-names.json"] {
        try Data(contentsOf: directory.appending(path: name)).write(to: output.appending(path: name))
      }
    }
  }

  func testTargetDisplayNameRejectsUnknownTargetsInvalidNamesAndNonCanonicalGenerations()
    async throws
  {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-display-name-refusal", directoryHint: .isDirectory))
    let adopted = try targets.adopt(
      stableIdentitySHA256: String(repeating: "e", count: 64),
      connectKey: "display-name-refusal", toolVersion: "3.2.0f",
      nowUTC: "2026-09-01T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(targetStore: targets)

    for (targetID, generation, name, expected) in [
      ("target-missing", "1", "Known name", "resourceNotFound"),
      (adopted.targetID, "01", "Known name", "invalidParams"),
      (adopted.targetID, "1", " leading space", "invalidInput"),
      (adopted.targetID, "1", "control\u{0085}character", "invalidInput"),
      (adopted.targetID, "1", String(repeating: "a", count: 257), "invalidInput"),
    ] {
      let response = try await targetRequest(
        handler, method: "target.display-name.set",
        params: [
          "targetId": .string(targetID), "expectedGeneration": .string(generation),
          "name": .string(name),
        ])
      XCTAssertFalse(response.ok)
      XCTAssertEqual(response.error?.code, expected)
    }
    XCTAssertEqual(try targets.targetDisplayName(targetID: adopted.targetID).generation, 1)
  }

  func testCLITargetDisplayNameUsesCurrentIdentityAndPreservesTypedCASFailures() throws {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-display-name-cli", directoryHint: .isDirectory))
    let adopted = try targets.adopt(
      stableIdentitySHA256: String(repeating: "f", count: 64),
      connectKey: "display-name-cli", toolVersion: "3.2.0f",
      nowUTC: "2026-09-01T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(targetStore: targets)
    let server = try startServer(handler)

    let (setExit, setEnvelope) = try runObservationCLI([
      "target", "display-name", "set", "--target", adopted.targetID,
      "--expected-generation", "1", "--name", "Bench device",
    ], server: server)
    XCTAssertEqual(setExit, 0)
    XCTAssertEqual(setEnvelope["command"], .string("target.display-name.set"))
    guard case .object(let setResult)? = setEnvelope["result"],
      case .object(let setMeta)? = setEnvelope["meta"]
    else { return XCTFail("CLI set must return one typed envelope") }
    XCTAssertEqual(setResult["generation"], .string("2"))
    XCTAssertEqual(setMeta["controlProtocolVersion"], .string(ArkDeckControlProtocol.currentVersion))

    let (staleExit, staleEnvelope) = try runObservationCLI([
      "target", "display-name", "clear", "--target", adopted.targetID,
      "--expected-generation", "1",
    ], server: server)
    XCTAssertEqual(staleExit, 65)
    guard case .object(let staleError)? = staleEnvelope["error"],
      case .object(let details)? = staleError["details"]
    else { return XCTFail("CLI CAS refusal must stay machine-readable") }
    XCTAssertEqual(staleError["code"], .string("resourceConflict"))
    XCTAssertEqual(details["phase"], .string("targetDisplayNameOwner"))
    XCTAssertEqual(details["newDispatchCount"], .integer(0))

    let (clearExit, clearEnvelope) = try runObservationCLI([
      "target", "display-name", "clear", "--target", adopted.targetID,
      "--expected-generation", "2",
    ], server: server)
    XCTAssertEqual(clearExit, 0)
    guard case .object(let clearResult)? = clearEnvelope["result"] else {
      return XCTFail("CLI clear must return the resource after publication")
    }
    XCTAssertEqual(clearResult["name"], .null)
    XCTAssertEqual(clearResult["generation"], .string("3"))
  }

  func testCandidateDisplayNameProducerCapturesExactTupleAndRefusals() async throws {
    let directory = stateDirectory.appending(path: "candidate-name-producer", directoryHint: .isDirectory)
    let port = TargetObservationCoordinatorContractTests.Port()
    let targets = try RuntimeTargetStore(directoryURL: directory)
    let owner = TargetObservationCoordinator(
      observation: port, targetStore: targets, usbRelations: { [] },
      nowUTC: { "2026-09-12T00:00:00Z" })
    let (handler, _) = try makeStack(targetStore: targets, targetObservations: owner)
    let snapshot = try await owner.snapshot()
    let row = try XCTUnwrap(snapshot.observations.first)
    var parameters: [String: JSONValue] = [
      "candidate": .string(row.candidate.connectKey), "observationId": .string(row.observationID),
      "observationGeneration": .string(String(snapshot.generation)), "name": .string("Fixture name"),
    ]
    let set = try await targetRequest(handler, method: "device.display-name.set", params: parameters)
    XCTAssertTrue(set.ok)
    let staleSet = try await targetRequest(handler, method: "device.display-name.set", params: parameters)
    XCTAssertEqual(staleSet.error?.code, "resourceConflict")
    parameters.removeValue(forKey: "name")
    let staleClear = try await targetRequest(handler, method: "device.display-name.clear", params: parameters)
    XCTAssertEqual(staleClear.error?.code, "resourceConflict")
    parameters["observationGeneration"] = .string(String(snapshot.generation + 1))
    let clear = try await targetRequest(handler, method: "device.display-name.clear", params: parameters)
    XCTAssertTrue(clear.ok)
    parameters["observationGeneration"] = .string(String(snapshot.generation + 2))
    parameters["name"] = .string(" invalid")
    let invalid = try await targetRequest(handler, method: "device.display-name.set", params: parameters)
    XCTAssertEqual(invalid.error?.code, "invalidInput")
    try Data("invalid-json".utf8).write(to: directory.appending(path: "target-display-names.json"))
    parameters["name"] = .string("Valid")
    let corruptSet = try await targetRequest(handler, method: "device.display-name.set", params: parameters)
    XCTAssertEqual(corruptSet.error?.code, "recordUnreadable")
    parameters.removeValue(forKey: "name")
    let corruptClear = try await targetRequest(handler, method: "device.display-name.clear", params: parameters)
    XCTAssertEqual(corruptClear.error?.code, "recordUnreadable")
  }

  func testTargetDisplayNameProducerRecordsCorruptDocumentRefusal() async throws {
    let directory = stateDirectory.appending(path: "target-name-corrupt-producer", directoryHint: .isDirectory)
    let targets = try RuntimeTargetStore(directoryURL: directory)
    let record = try targets.adopt(stableIdentitySHA256: String(repeating: "a", count: 64),
      connectKey: "synthetic-target-name-fixture", toolVersion: "fixture", nowUTC: "2026-09-12T00:00:00Z").record
    let (handler, _) = try makeStack(targetStore: targets)
    try Data("invalid-json".utf8).write(to: directory.appending(path: "target-display-names.json"))
    for method in ["target.display-name.set", "target.display-name.clear"] {
      var parameters: [String: JSONValue] = ["targetId": .string(record.targetID), "expectedGeneration": .string("1")]
      if method.hasSuffix(".set") { parameters["name"] = .string("Valid") }
      let response = try await targetRequest(handler, method: method, params: parameters)
      XCTAssertEqual(response.error?.code, "recordUnreadable")
      XCTAssertEqual(response.error?.details?["newDispatchCount"], .integer(0))
    }
  }

  func testDisplayNameProducerRecordsRealSaveSyscallFailures() async throws {
    for candidate in [false, true] {
      for verb in ["set", "clear"] {
        for expected in ["ioFailure", "outcomeUnknown"] {
          let directory = stateDirectory.appending(path: "name-save-fault-\(UUID().uuidString)", directoryHint: .isDirectory)
          let targets = try RuntimeTargetStore(directoryURL: directory, displayNameTestSaveHook: { point, root in
            if expected == "ioFailure", point == .beforeCreate {
              XCTAssertEqual(Darwin.fchmod(root, 0o500), 0)
            } else if expected == "outcomeUnknown", point == .beforePublish {
              // The actual rename syscall must refuse a directory destination.
              XCTAssertEqual(Darwin.unlinkat(root, "target-display-names.json", 0), 0)
              XCTAssertEqual(Darwin.mkdirat(root, "target-display-names.json", 0o700), 0)
            }
          })
          defer { _ = Darwin.chmod(directory.path, 0o700) }
          let port = TargetObservationCoordinatorContractTests.Port()
          let owner = TargetObservationCoordinator(observation: port, targetStore: targets,
            usbRelations: { [] }, nowUTC: { "2026-09-12T00:00:00Z" })
          var parameters: [String: JSONValue]
          if candidate {
            let snapshot = try await owner.snapshot()
            let row = try XCTUnwrap(snapshot.observations.first)
            parameters = ["candidate": .string(row.candidate.connectKey), "observationId": .string(row.observationID),
              "observationGeneration": .string(String(snapshot.generation))]
          } else {
            let record = try targets.adopt(stableIdentitySHA256: String(repeating: "a", count: 64),
              connectKey: "synthetic-save-fault", toolVersion: "fixture", nowUTC: "2026-09-12T00:00:00Z").record
            parameters = ["targetId": .string(record.targetID), "expectedGeneration": .string("1")]
          }
          if verb == "set" { parameters["name"] = .string("Fixture") }
          let (handler, _) = try makeStack(targetStore: targets, targetObservations: owner)
          let response = try await targetRequest(handler,
            method: "\(candidate ? "device" : "target").display-name.\(verb)", params: parameters)
          XCTAssertEqual(response.error?.code, expected)
          XCTAssertEqual(response.error?.details?["newDispatchCount"], .integer(0))
        }
      }
    }
  }

  func testDisplayNameProducerRecordsCountAndByteQuotaRefusals() async throws {
    for candidate in [false, true] {
      for verb in ["set", "clear"] {
        let directory = stateDirectory.appending(path: "name-quota-\(UUID().uuidString)", directoryHint: .isDirectory)
        let targets = try RuntimeTargetStore(directoryURL: directory)
        let port = TargetObservationCoordinatorContractTests.Port()
        if candidate && verb == "clear" { port.setDuplicate() }
        let owner = TargetObservationCoordinator(observation: port, targetStore: targets,
          usbRelations: { [] }, nowUTC: { "2026-09-12T00:00:00Z" })
        var parameters: [String: JSONValue]
        var candidateRecords: [[String: Any]] = []
        if candidate {
          let snapshot = try await owner.snapshot()
          let row = try XCTUnwrap(snapshot.observations.first)
          var generation = snapshot.generation
          if verb == "clear" {
            for _ in 0..<8 {
              generation = try await owner.clearDisplayName(TargetObservationReference(
                candidate: row.candidate.connectKey, observationID: row.observationID,
                generation: generation)).generation
            }
            let kept = try XCTUnwrap(snapshot.observations.last)
            XCTAssertNotEqual(kept.observationID, row.observationID)
            candidateRecords = [["candidate": kept.candidate.connectKey, "observationID": kept.observationID,
              "generation": generation, "name": "Kept", "updatedAtUTC": "2026-09-12T00:00:00Z"]]
          }
          parameters = ["candidate": .string(row.candidate.connectKey), "observationId": .string(row.observationID),
            "observationGeneration": .string(String(generation))]
        } else {
          let record = try targets.adopt(stableIdentitySHA256: String(repeating: "a", count: 64),
            connectKey: "synthetic-quota", toolVersion: "fixture", nowUTC: "2026-09-12T00:00:00Z").record
          parameters = ["targetId": .string(record.targetID), "expectedGeneration": .string("1")]
        }
        if verb == "set" { parameters["name"] = .string(String(repeating: "n", count: 256)) }
        var records: [[String: Any]] = (0..<(candidate ? 3000 : 4096)).map { index in
          ["targetID": String(format: "target-fixture-%04d", index), "generation": 2, "updatedAtUTC": "2026-09-12T00:00:00Z"]
        }
        let encode: ([[String: Any]]) throws -> Data = { rows in
          try JSONSerialization.data(withJSONObject: ["schemaVersion": "arkdeck.target-display-names/1", "records": rows, "candidateRecords": candidateRecords], options: [.sortedKeys, .withoutEscapingSlashes])
        }
        if candidate {
          // A valid near-bound input, then the real owner save exceeds its byte limit.
          var remaining = 512 * 1024 - (verb == "clear" ? 0 : 20) - (try encode(records).count)
          for index in records.indices where remaining > 10 {
            let length = min(256, remaining - 10)
            records[index]["name"] = String(repeating: "x", count: length)
            remaining -= length + 10
          }
          // At generation 9, clear advances the other active record to 10.
          // Its extra digit crosses the valid input's exact byte bound.
        }
        let document = try encode(records)
        XCTAssertLessThanOrEqual(document.count, 512 * 1024)
        try document.write(to: directory.appending(path: "target-display-names.json"))
        let (handler, _) = try makeStack(targetStore: targets, targetObservations: owner)
        let response = try await targetRequest(handler,
          method: "\(candidate ? "device" : "target").display-name.\(verb)", params: parameters)
        XCTAssertEqual(response.error?.code, "quotaExceeded")
        XCTAssertEqual(response.error?.details?["newDispatchCount"], .integer(0))
      }
    }
  }

  func testCLIHistoryFilterUsesOneRuntimeOwnedCASResource() throws {
    let filters = RuntimeHistoryFilterStore(
      rootURL: stateDirectory, nowUTC: { "2026-09-01T08:30:00.000Z" })
    let (handler, _) = try makeStack(historyFilterStore: filters)
    let server = try startServer(handler)

    let (listExit, listEnvelope) = try runObservationCLI(
      ["history", "filter", "list"], server: server)
    XCTAssertEqual(listExit, 0)
    guard case .object(let initial)? = listEnvelope["result"],
      case .object(let listMeta)? = listEnvelope["meta"]
    else { return XCTFail("History filter list must return one versioned resource list") }
    XCTAssertEqual(initial["generation"], .string("1"))
    XCTAssertEqual(initial["filters"], .array([]))
    XCTAssertEqual(listMeta["controlProtocolVersion"], .string(ArkDeckControlProtocol.currentVersion))

    let (saveExit, saveEnvelope) = try runObservationCLI([
      "history", "filter", "save", "--expected-generation", "1",
      "--search", "flash failure", "--status", "needsAttention", "--mode", "execute",
      "--session", "session-1", "--target", "target-1", "--time", "lastWeek",
      "--activity", "flash",
    ], server: server)
    XCTAssertEqual(saveExit, 0)
    guard case .object(let saved)? = saveEnvelope["result"],
      case .object(let query)? = saved["query"]
    else { return XCTFail("History filter save must return the complete query") }
    XCTAssertEqual(saved["generation"], .string("2"))
    XCTAssertEqual(query["search"], .string("flash failure"))
    XCTAssertEqual(query["status"], .string("needsAttention"))
    XCTAssertEqual(query["sessionId"], .string("session-1"))
    XCTAssertEqual(query["targetId"], .string("target-1"))

    // Record the list shape with actual non-null identities, not only the
    // empty/default preset: this is a published response consumed by ClientKit.
    let (savedListExit, savedListEnvelope) = try runObservationCLI(
      ["history", "filter", "list"], server: server)
    XCTAssertEqual(savedListExit, 0)
    guard case .object(let savedList)? = savedListEnvelope["result"],
      case .array(let savedRows)? = savedList["filters"]
    else { return XCTFail("saved History filter must be listed") }
    XCTAssertEqual(savedRows, [.object(saved)])

    let (staleExit, staleEnvelope) = try runObservationCLI([
      "history", "filter", "delete", "--expected-generation", "1",
    ], server: server)
    XCTAssertEqual(staleExit, 65)
    guard case .object(let staleError)? = staleEnvelope["error"],
      case .object(let staleDetails)? = staleError["details"]
    else { return XCTFail("History filter CAS refusal must remain typed") }
    XCTAssertEqual(staleError["code"], .string("resourceConflict"))
    XCTAssertEqual(staleDetails["phase"], .string("historyFilterOwner"))
    XCTAssertEqual(staleDetails["newDispatchCount"], .integer(0))

    let (deleteExit, deleteEnvelope) = try runObservationCLI([
      "history", "filter", "delete", "--expected-generation", "2",
    ], server: server)
    XCTAssertEqual(deleteExit, 0)
    guard case .object(let deleted)? = deleteEnvelope["result"] else {
      return XCTFail("History filter delete must return its tombstone")
    }
    XCTAssertEqual(deleted["generation"], .string("3"))
    XCTAssertEqual(deleted["query"], .null)
    XCTAssertEqual(try RuntimeHistoryFilterStore(rootURL: stateDirectory).read().generation, 3)
  }

  /// Behind the paired Rust transport the History filter has one owner, the
  /// facade: the authority composed behind it never opens the store, so the
  /// two processes never share its lock (TASK-XPA-012).
  func testFacadeCompositionLeavesTheHistoryFilterStoreToTheTransport() async throws {
    let pairing = try AgentFacadeConfiguration(
      socketURL: stateDirectory.appending(path: "paired.sock"),
      secret: String(repeating: "a", count: 64))
    XCTAssertNotNil(
      AgentFacadeHostOwnership.historyFilterStore(stateDirectory: stateDirectory, facade: nil))
    let filters = AgentFacadeHostOwnership.historyFilterStore(
      stateDirectory: stateDirectory, facade: pairing)
    XCTAssertNil(filters)
    let (handler, _) = try makeStack(historyFilterStore: filters)
    let params: [String: [String: JSONValue]] = [
      "history.filter.list": [:],
      "history.filter.save": [
        "expectedGeneration": .string("1"), "search": .string(""), "status": .string("all"),
        "mode": .string("all"), "sessionId": .null, "targetId": .null,
        "timeRange": .string("anyTime"), "activity": .string("all"),
      ],
      "history.filter.delete": ["expectedGeneration": .string("1")],
    ]
    XCTAssertEqual(Set(params.keys), AgentFacadeHostOwnership.methods)
    for method in AgentFacadeHostOwnership.methods.sorted() {
      let response = try await request(handler, method: method, params: params[method])
      XCTAssertFalse(response.ok, method)
    }
    for name in ["history-filter.json", ".history-filter.lock"] {
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: stateDirectory.appending(path: name).path), name)
    }
    // The App reaches each locally owned method through the facade's XPC door.
    XCTAssertTrue(AgentFacadeHostOwnership.methods.isSubset(of: ArkDeckAgentXPC.forwardableMethods))
  }

  func testCLICandidateDisplayNameUsesExactObservationCASAndMigratesOnAdopt() async throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "candidate-display-name-cli", directoryHint: .isDirectory))
    let owner = TargetObservationCoordinator(
      observation: port, targetStore: targets, usbRelations: { try port.relations() },
      nowUTC: { "2026-09-01T01:00:00Z" })
    let (handler, engine) = try makeStack(
      targetStore: targets, targetObservations: owner)
    let server = try startServer(handler)

    func observation(_ envelope: [String: JSONValue]) throws
      -> (candidate: String, observation: String, generation: String, row: [String: JSONValue])
    {
      guard case .object(let snapshot)? = envelope["result"],
        case .string(let generation)? = snapshot["snapshotGeneration"],
        case .array(let rows)? = snapshot["observations"],
        case .object(let row)? = rows.first,
        case .string(let candidate)? = row["candidateKey"],
        case .string(let observation)? = row["observationId"]
      else { throw AgentClientError.malformedResponse("candidate display-name observation missing") }
      return (candidate, observation, generation, row)
    }
    func candidates() throws -> [String: JSONValue] {
      try runObservationCLI(
        ["device", "candidates"], server: server).1
    }

    let initial = try observation(candidates())
    XCTAssertEqual(initial.row["displayName"], .null)
    XCTAssertEqual(initial.row["displayNameGeneration"], .string(initial.generation))
    let exact = [
      "--candidate", initial.candidate,
      "--observation", initial.observation,
      "--observation-generation", initial.generation,
    ]
    let (setExit, setEnvelope) = try runObservationCLI(
      ["device", "display-name", "set"] + exact + ["--name", "Bench candidate"],
      server: server)
    XCTAssertEqual(setExit, 0)
    XCTAssertEqual(setEnvelope["command"], .string("device.display-name.set"))
    guard case .object(let setResult)? = setEnvelope["result"],
      case .object(let setMeta)? = setEnvelope["meta"],
      case .string(let namedGeneration)? = setResult["generation"]
    else { return XCTFail("candidate set must return one typed resource") }
    XCTAssertEqual(setResult["name"], .string("Bench candidate"))
    XCTAssertEqual(setMeta["controlProtocolVersion"], .string(ArkDeckControlProtocol.currentVersion))

    let named = try observation(candidates())
    XCTAssertEqual(named.generation, namedGeneration)
    XCTAssertEqual(named.row["displayName"], .string("Bench candidate"))
    XCTAssertEqual(named.row["displayNameGeneration"], .string(namedGeneration))

    let (staleExit, staleEnvelope) = try runObservationCLI(
      ["device", "display-name", "clear"] + exact, server: server)
    XCTAssertEqual(staleExit, 65)
    guard case .object(let staleError)? = staleEnvelope["error"],
      case .object(let staleDetails)? = staleError["details"]
    else { return XCTFail("stale candidate CAS must be machine-readable") }
    XCTAssertEqual(staleError["code"], .string("resourceConflict"))
    XCTAssertEqual(staleDetails["phase"], .string("candidateDisplayNameOwner"))
    XCTAssertEqual(staleDetails["newDispatchCount"], .integer(0))

    let currentExact = [
      "--candidate", named.candidate,
      "--observation", named.observation,
      "--observation-generation", named.generation,
    ]
    let (invalidExit, invalidEnvelope) = try runObservationCLI(
      ["device", "display-name", "set"] + currentExact + ["--name", " leading"],
      server: server)
    XCTAssertEqual(invalidExit, 65)
    guard case .object(let invalidError)? = invalidEnvelope["error"] else {
      return XCTFail("invalid candidate name must be a typed refusal")
    }
    XCTAssertEqual(invalidError["code"], .string("invalidInput"))

    let (clearExit, clearEnvelope) = try runObservationCLI(
      ["device", "display-name", "clear"] + currentExact, server: server)
    XCTAssertEqual(clearExit, 0)
    guard case .object(let clearResult)? = clearEnvelope["result"],
      case .string(let clearedGeneration)? = clearResult["generation"]
    else { return XCTFail("candidate clear must return its new generation") }
    XCTAssertEqual(clearResult["name"], .null)

    let clearedExact = [
      "--candidate", named.candidate,
      "--observation", named.observation,
      "--observation-generation", clearedGeneration,
    ]
    let (renamedExit, renamedEnvelope) = try runObservationCLI(
      ["device", "display-name", "set"] + clearedExact + ["--name", "Lab board"],
      server: server)
    XCTAssertEqual(renamedExit, 0)
    guard case .object(let renamedResult)? = renamedEnvelope["result"],
      case .string(let adoptGeneration)? = renamedResult["generation"]
    else { return XCTFail("candidate rename must advance generation") }

    let (adoptExit, adoptEnvelope) = try runObservationCLI([
      "target", "adopt", "--candidate", named.candidate,
      "--observation", named.observation,
      "--observation-generation", adoptGeneration,
    ], server: server)
    XCTAssertEqual(adoptExit, 0)
    guard case .object(let adoptResult)? = adoptEnvelope["result"],
      case .string(let targetID)? = adoptResult["targetId"]
    else { return XCTFail("adopt must return the durable target") }

    let (showExit, showEnvelope) = try runObservationCLI(
      ["target", "show", "--target", targetID], server: server)
    XCTAssertEqual(showExit, 0)
    guard case .object(let target)? = showEnvelope["result"] else {
      return XCTFail("target show must expose the migrated name")
    }
    XCTAssertEqual(target["displayName"], .string("Lab board"))
    XCTAssertEqual(target["displayNameGeneration"], .string("2"))

    let adopted = try observation(candidates())
    XCTAssertEqual(adopted.row["adoptedTargetId"], .string(targetID))
    XCTAssertEqual(adopted.row["displayName"], .null)
    XCTAssertGreaterThan(Int(adopted.generation) ?? 0, Int(adoptGeneration) ?? 0)
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty, "display names and adoption must not create a Job")
  }

  /// §6.1's `target availability`, and the reason it is a Runtime method.
  ///
  /// §7.2 forbids the CLI from issuing several reads and declaring from them
  /// that a device is usable, so the aggregate is assembled here. What that
  /// buys is only real if each leg says how it knows: this asserts that a leg
  /// the Runtime could not establish reports `unresolved` with a reason code
  /// rather than passing, because a caller reading a placeholder `ready` would
  /// be told the device is fine by a check that never ran.
  func testTargetAvailabilityReportsEachLegSeparatelyAndNeverPassesAnUncheckedOne()
    async throws
  {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-availability", directoryHint: .isDirectory))
    let identity = String(repeating: "c", count: 64)
    let target = try targets.adopt(
      stableIdentitySHA256: identity,
      connectKey: "availability-connect-key", toolVersion: "3.2.0f",
      nowUTC: "2026-08-31T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(targetStore: targets)

    let response = try await request(
      handler, method: "target.availability", params: ["targetId": .string(target.targetID)])
    XCTAssertTrue(response.ok)
    guard case .object(let result)? = response.result else {
      return XCTFail("target.availability must return a bound object")
    }
    XCTAssertEqual(result["targetId"], .string(target.targetID))
    XCTAssertNotNil(result["observedAtUtc"], "the aggregate publishes when it was taken")

    // The binding leg is the one thing this stack really knows.
    guard case .object(let binding)? = result["binding"] else {
      return XCTFail("the binding leg must be an object")
    }
    XCTAssertEqual(binding["state"], .string("ready"))
    XCTAssertEqual(binding["bindingRevision"], .integer(Int64(target.bindingRevision)))
    XCTAssertEqual(binding["stablePhysicalIdentitySha256"], .string(identity))

    // No bootstrap and no managed HDC in this stack, so neither leg may claim
    // anything. This is the assertion that matters: an unobserved device must
    // not read as available, and it must not read as merely absent either.
    guard case .object(let presence)? = result["presence"] else {
      return XCTFail("the presence leg must be an object")
    }
    XCTAssertEqual(presence["state"], .string("unresolved"))
    XCTAssertNotNil(presence["reasonCode"], "an unresolved leg must say what is missing")
    XCTAssertEqual(presence["observedAtUtc"], .null, "there is no observation to date")

    guard case .object(let tool)? = result["tool"] else {
      return XCTFail("the tool leg must be an object")
    }
    XCTAssertEqual(tool["state"], .string("absent"))
    XCTAssertEqual(tool["reasonCode"], .string("runtime_tool_unavailable"))

    // The operation leg is host-scoped and says so. §7.2 permits
    // target-dependent availability only from fresh binding/profile/tool
    // facts, and `operationAvailability()` resolves none of them — publishing
    // it unlabelled would let a caller read "available" as "available on this
    // device", which is exactly the claim this command exists to make honest.
    guard case .object(let operations)? = result["operations"] else {
      return XCTFail("the operation leg must be an object")
    }
    XCTAssertEqual(operations["scope"], .string("host"))
    XCTAssertEqual(operations["targetResolution"], .string("unresolved"))
    XCTAssertNotNil(operations["reasonCode"])
    guard case .array(let items)? = operations["items"] else {
      return XCTFail("the operation leg must carry its items")
    }
    XCTAssertFalse(items.isEmpty, "the catalog is not empty, so neither is this")

    // Nothing resolves a target to a device profile in this build.
    guard case .object(let profile)? = result["profile"] else {
      return XCTFail("the profile leg must be an object")
    }
    XCTAssertEqual(profile["state"], .string("unresolved"))
    XCTAssertEqual(profile["reasonCode"], .string("profile_resolver_unavailable"))

    // No leg anywhere in the aggregate may be a bare `ready` with nothing
    // behind it: every non-ready leg names a reason, and that is what lets a
    // caller tell "checked and true" from "not checked".
    for (name, leg) in [("presence", presence), ("tool", tool), ("profile", profile)] {
      if leg["state"] != .string("ready") {
        XCTAssertNotNil(leg["reasonCode"], "\(name) is not ready and must say why")
        XCTAssertNotNil(leg["reason"], "\(name) must carry a human reason too")
      }
    }
  }

  /// An unknown target is `notFound`, not an aggregate of absences: reporting
  /// legs for a device the Runtime never adopted would answer a question about
  /// nothing.
  func testTargetAvailabilityRefusesAnUnknownTarget() async throws {
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-availability-missing", directoryHint: .isDirectory))
    let (handler, _) = try makeStack(targetStore: targets)
    let response = try await request(
      handler, method: "target.availability", params: ["targetId": .string("T-nope")])
    XCTAssertFalse(response.ok)
    XCTAssertEqual(response.error?.code, "notFound")

    let missingParam = try await request(handler, method: "target.availability")
    XCTAssertFalse(missingParam.ok)
    XCTAssertEqual(missingParam.error?.code, "invalidParams")
  }

  /// The seam that actually keeps the host root out of the projection.
  ///
  /// Asserting that a hand-built publication does not contain a root proves
  /// nothing — the root was never put in. This starts from a real
  /// `WorkspaceProjectProfile`, which *does* hold the root and the resolved
  /// executables with their fixed argv, runs it through the builder the daemon
  /// uses, and checks that none of the three survive. That is the claim §7.9
  /// makes, and it is the one that would break if the builder ever grew a
  /// convenience field.
  func testTheBuilderDropsTheHostRootAndExecutableFromARealProfile() throws {
    let root = stateDirectory.appending(path: "secret-checkout", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let sleepTool = try WorkspaceExecutableIdentity.hashing(path: "/bin/sleep")
    let inspection = try WorkspaceCommandPreset(
      presetID: "inspect", executable: sleepTool, fixedArguments: ["0.01"], timeoutSeconds: 10)
    let patching = try WorkspaceCommandPreset(
      presetID: "patch", executable: sleepTool, fixedArguments: ["0.01"], timeoutSeconds: 10)
    let build = try WorkspaceCommandPreset(
      presetID: "release", executable: sleepTool,
      fixedArguments: ["--secret-flag-value"], timeoutSeconds: 900)
    let profile = try WorkspaceProjectProfile(
      profileID: "leak-test@1", projectRef: "leak-test",
      projectRoot: root.path, allowedFileGlobs: ["Sources/**"],
      inspectionPreset: inspection, patchPreset: patching,
      buildPresets: [build.presetID: build], testPresets: [:], symbolPresets: [:])

    let publication = WorkspaceProjectPublication.make(
      profile: profile, availability: { _ in .available })
    // `.withoutEscapingSlashes` matters more than it looks: the default
    // encoder writes `\/Users\/…`, so a `contains(root.path)` assertion could
    // never fire for any path and the test would pass while leaking. It was
    // written that way first, and only failed to fail when a leak was
    // deliberately injected to check it.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    let rendered = String(
      data: try encoder.encode(
        RuntimeControlPlaneHandler.encodeWorkspaceProject(publication)),
      encoding: .utf8) ?? ""

    XCTAssertTrue(rendered.contains("leak-test"), "the reference must be published")
    XCTAssertTrue(rendered.contains("release"), "the preset reference must be published")
    XCTAssertFalse(
      rendered.contains(root.path), "the host root must never reach the projection")
    XCTAssertFalse(
      rendered.contains("/bin/sleep"), "the executable must never reach the projection")
    XCTAssertFalse(
      rendered.contains("--secret-flag-value"), "fixed argv must never reach the projection")
    XCTAssertFalse(
      rendered.contains(sleepTool.sha256),
      "the pinned tool digest is host configuration, not a caller-facing reference")
  }

  /// §7.9's discovery half, and the one property it must never lose.
  ///
  /// The section says these leaves publish references, kinds, availability and
  /// typed constraints and "不暴露 host root、executable、argv 或秘密". The daemon
  /// cannot leak them here because the value it receives has nowhere to put
  /// them — but a future projection could reintroduce the field, so the test
  /// looks for the strings rather than for the shape.
  func testWorkspaceDiscoveryPublishesReferencesAndNeverTheHostRootOrArgv() async throws {
    let published = WorkspaceProjectPublication(
      projectRef: "demo-app", kind: "primary", available: true,
      reasonCode: nil, reason: nil,
      allowedFileGlobs: ["entry/src/**"],
      presets: [
        .init(presetRef: "debug", kind: "build", timeoutSeconds: 900),
        .init(presetRef: "unit", kind: "test", timeoutSeconds: 600),
      ],
      operations: [
        .init(reference: "workspace.build-openharmony@1", available: true,
          reasonCode: nil, reason: nil),
        .init(reference: "workspace.inspect-git-status@1", available: false,
          reasonCode: "workspace_preset_unavailable", reason: "workspace.presetUnavailable"),
      ])
    let (handler, _) = try makeStack(workspaceProjects: [published])

    let listed = try await request(handler, method: "workspace.project.list")
    XCTAssertTrue(listed.ok)
    let rendered = String(
      data: try JSONEncoder().encode(listed.result ?? .null), encoding: .utf8) ?? ""
    XCTAssertTrue(rendered.contains("demo-app"), "the reference is the point of the projection")
    XCTAssertTrue(rendered.contains("debug"), "preset refs are published")

    // An unavailable operation says why, so a caller learns what to install
    // rather than that the project is simply broken.
    guard case .object(let page)? = listed.result, case .array(let rows)? = page["projects"], case .object(let row)? = rows.first,
      case .array(let operations)? = row["operations"]
    else { return XCTFail("the projection must carry its operations") }
    let unavailable = operations.compactMap { value -> [String: JSONValue]? in
      guard case .object(let fields) = value,
        fields["availability"] == .string("unavailable")
      else { return nil }
      return fields
    }
    XCTAssertEqual(unavailable.count, 1)
    XCTAssertEqual(unavailable.first?["reasonCode"], .string("workspace_preset_unavailable"))
  }
}
