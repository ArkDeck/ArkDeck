@testable import ArkDeckClientKit
import Darwin
import Foundation
import XCTest

@testable import ArkDeckAgentClient
@testable import ArkDeckAgentDaemon
@testable import ArkDeckCLI
@testable import ArkDeckCore
@testable import ArkDeckOpenHarmony
@testable import ArkDeckRuntime
@testable import ArkDeckStorage
@testable import ArkDeckWorkflows

/// Host-only fixtures: actual owner persistence, daemon and CLI. No device acceptance.
final class DurableImportContractTests: XCTestCase {
  private var root: URL!
  private var artifacts: RuntimeArtifactStore!
  private var targets: RuntimeTargetStore!
  private var target: RuntimeTargetRecord!
  private var server: AgentDaemonServer?
  private var handler: RuntimeControlPlaneHandler?
  private var engine: RuntimeJobEngine!
  private var dispatcher: RuntimeAgentExecutionContractTests.Dispatcher!
  private let now = "2026-09-01T00:00:00Z"
  private let hap = Data([0x50, 0x4b, 0x03, 0x04]) + Data(repeating: 0x61, count: 4092)
  private enum FixtureError: Error { case missing, injected }

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory.appending(path: "di-\(UUID().uuidString.prefix(8))")
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:00Z" })
    targets = try RuntimeTargetStore(directoryURL: root.appending(path: "targets"))
    let key = "150100424a544e4600"
    target = try targets.adopt(stableIdentitySHA256: HDCObservationProviderAdapter.stableIdentitySHA256(connectKey: key),
      connectKey: key, toolVersion: "3.2.0f", nowUTC: now).record
  }
  override func tearDownWithError() throws {
    server?.stop(); server = nil; engine = nil; artifacts = nil; targets = nil
    try? FileManager.default.removeItem(at: root)
  }
  private func intent(_ id: String = "upload-test", bytes: Data? = nil, kind: String = "hap", name: String = "fixture.hap") throws -> ArtifactImportIntent {
    let data = bytes ?? hap
    return try ArtifactImportIntent(["schemaVersion": .string(ArtifactImportIntent.schemaVersion),
      "importRequestId": .string(id), "kind": .string(kind), "targetId": .string(target.targetID),
      "bindingRevision": .string(String(target.bindingRevision)), "deviceProfile": kind == "flash-bundle" ? .string("dayu200") : .null,
      "name": .string(name), "byteCount": .string(String(data.count)), "sha256": .string(SHA256Hex.string(of: data))])
  }
  private var binding: ArtifactBindingSnapshot { .init(targetID: target.targetID, bindingRevision: target.bindingRevision, stableIdentitySHA256: target.stablePhysicalIdentitySHA256) }
  private func object(_ value: JSONValue) throws -> [String: JSONValue] {
    guard case .object(let fields) = value else { throw FixtureError.missing }; return fields
  }
  private func text(_ value: JSONValue?) throws -> String {
    guard case .string(let text)? = value else { throw FixtureError.missing }; return text
  }
  private func assertCode(_ code: String, _ operation: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
    do { try await operation(); XCTFail("expected \(code)", file: file, line: line) }
    catch let failure as AgentExecutionControlFailure { XCTAssertEqual(failure.code, code, file: file, line: line) }
    catch { XCTFail("unexpected \(error)", file: file, line: line) }
  }
  private func begin(_ id: String = "upload-test") async throws -> ArtifactImportProjection {
    try ArtifactImportProjection(await artifacts.beginImport(intent(id), binding: binding))
  }
  private func append(_ record: ArtifactImportProjection, data: Data, offset: Int = 0) async throws -> ArtifactImportProjection {
    try ArtifactImportProjection(await artifacts.appendImport(id: record.id, generation: record.generation,
      offset: offset, chunk: data, sha256: SHA256Hex.string(of: data)))
  }
  private func commit(_ record: ArtifactImportProjection) async throws -> ArtifactImportProjection {
    try ArtifactImportProjection(await artifacts.commitImport(id: record.id, generation: record.generation) { _, value in
      ["kind": .string(value.intent.kind), "container": .string("zip")]
    })
  }
  private func startServer(policy: FlashBundleImportPolicy? = nil, observer: (@Sendable (String) -> Void)? = nil) throws {
    let capabilities = try RuntimeCapabilityStore(directoryURL: root.appending(path: "capabilities"))
    dispatcher = RuntimeAgentExecutionContractTests.Dispatcher()
    engine = try RuntimeJobEngine(configuration: .init(stateDirectory: root.appending(path: "engine")),
      providers: DeviceProviderRegistry(providers: [HDCObservationProviderAdapter(
        factsPort: RuntimeAgentExecutionContractTests.Facts(targets: targets, clock: .init()))]),
      dispatcher: dispatcher, capabilityStore: capabilities, artifactStore: artifacts, nowUTC: { "2026-09-01T00:00:00Z" })
    let handler: RuntimeControlPlaneHandler
    if let policy {
      handler = RuntimeControlPlaneHandler(engine: engine, capabilityStore: capabilities, providerIDs: ["hdc"],
        nowUTC: { "2026-09-01T00:00:00Z" }, targetStore: targets, bootstrap: nil, artifactStore: artifacts,
        flashBundleImportDirectory: nil, flashBundleImportPolicy: policy, methodObserver: observer)
    } else {
      handler = RuntimeControlPlaneHandler(engine: engine, capabilityStore: capabilities, providerIDs: ["hdc"],
        nowUTC: { "2026-09-01T00:00:00Z" }, targetStore: targets, artifactStore: artifacts, methodObserver: observer)
    }
    self.handler = handler
    server = AgentDaemonServer(stateDirectory: root.appending(path: "control"), handler: handler, nowUTC: { "2026-09-01T00:00:00Z" })
    _ = try server?.start()
  }
  private func cli(_ args: [String], socketPath: String? = nil) throws -> (Int32, [String: JSONValue]) {
    let process = Process()
    process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: "arkdeck")
    process.arguments = args + ["--socket", try socketPath ?? XCTUnwrap(server).socketURL.path, "--output", "json"]
    let output = root.appending(path: "out-\(UUID()).json")
    FileManager.default.createFile(atPath: output.path, contents: nil)
    let handle = try FileHandle(forWritingTo: output)
    process.standardOutput = handle; process.standardError = FileHandle.nullDevice
    try process.run()
    let watchdog = DispatchWorkItem {
      if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + 25, execute: watchdog)
    process.waitUntilExit()
    watchdog.cancel()
    defer { try? handle.close() }
    guard process.terminationReason == .exit else { throw FixtureError.missing }
    try handle.close()
    return (process.terminationStatus, try object(CLIStrictJSON.decode(Data(contentsOf: output))))
  }

  func testRustImportUploadCurrentFixtureAndUnavailableOwners() async throws {
    try startServer()
    let configured = try XCTUnwrap(handler)
    let capabilities = try RuntimeCapabilityStore(directoryURL: root.appending(path: "unconfigured-capabilities"))
    let unavailable = RuntimeControlPlaneHandler(engine: engine, capabilityStore: capabilities, providerIDs: [],
      nowUTC: { "2026-09-01T00:00:00Z" })
    var samples: [JSONValue] = []
    func send(_ method: String, _ params: [String: JSONValue], code: String? = nil,
      owner: RuntimeControlPlaneHandler? = nil) async throws -> JSONValue? {
      let request = try ArkDeckAgentXPC.requestFrame(method: method, params: params, requestID: "rust-import-fixture")
      let bytes = await (owner ?? configured).handleLine(request)
      let response = try JSONDecoder().decode(AgentWireProtocol.Response.self, from: bytes)
      XCTAssertEqual(response.error?.code, code)
      if let result = response.result {
        samples.append(.object(["method": .string(method), "params": .object(params), "result": result]))
      }
      return response.result
    }
    let metadata = try object(intent("rust-import-upload").projection)
    let beginValue = try await send("artifact.import.begin", metadata)
    let began = try ArtifactImportProjection(XCTUnwrap(beginValue))
    let half = hap.prefix(2048)
    let appendFields: [String: JSONValue] = ["importId": .string(began.id), "generation": .string("1"),
      "offset": .string("0"), "byteCount": .string(String(half.count)),
      "sha256": .string(SHA256Hex.string(of: half)), "base64": .string(half.base64EncodedString())]
    _ = try await send("artifact.import.append", appendFields)
    _ = try await send("artifact.import.inspect", ["importRequestId": .string("rust-import-upload")])
    var changed = metadata; changed["name"] = .string("another.hap")
    _ = try await send("artifact.import.begin", changed, code: "idempotencyConflict")
    var corrupt = appendFields; corrupt["sha256"] = .string(String(repeating: "0", count: 64))
    _ = try await send("artifact.import.append", corrupt, code: "artifactIntegrityFailed")
    let missing = "imp-00000000-0000-0000-0000-000000000001"
    var absentAppend = appendFields; absentAppend["importId"] = .string(missing)
    _ = try await send("artifact.import.append", absentAppend, code: "resourceNotFound")
    _ = try await send("artifact.import.abort", ["importRequestId": .string("missing-import"), "generation": .string("1")], code: "resourceNotFound")
    _ = try await send("artifact.import.abort", ["importRequestId": .string("rust-import-upload"), "generation": .string("9")], code: "resourceConflict")
    for (method, params) in [
      ("artifact.import.begin", metadata), ("artifact.import.append", appendFields),
      ("artifact.import.abort", ["importRequestId": .string("rust-import-upload"), "generation": .string("1")]),
      ("artifact.import.inspect", ["importId": .string(began.id)]),
      ("artifact.import.inspection", ["importId": .string(began.id)]),
      ("artifact.import.commit", ["importId": .string(began.id), "generation": .string("1")]),
      ("artifact.import.release", ["importId": .string(began.id), "generation": .string("2")]),
    ] { _ = try await send(method, params, code: "operationUnavailable", owner: unavailable) }
    let abortMetadata = try object(intent("rust-import-aborted").projection)
    _ = try await send("artifact.import.begin", abortMetadata)
    _ = try await send("artifact.import.abort", ["importRequestId": .string("rust-import-aborted"), "generation": .string("1")])
    XCTAssertEqual(dispatcher.dispatchCount, 0)
    guard let output = ProcessInfo.processInfo.environment["ARKDECK_RUST_IMPORT_FIXTURE_OUTPUT"] else { return }
    let destination = URL(fileURLWithPath: output, isDirectory: true)
    guard destination.path.hasPrefix("/private/tmp/"), !FileManager.default.fileExists(atPath: destination.path) else { throw FixtureError.missing }
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    try FileManager.default.copyItem(at: root.appending(path: "artifacts"), to: destination.appending(path: "artifacts"))
    try PortableCanonicalJSON.canonicalBytes(.array(samples)).write(to: destination.appending(path: "swift-results.json"))
    try hap.write(to: destination.appending(path: "fixture.hap"))
  }

  func testRustImportUploadQuotaFrames() async throws {
    try startServer()
    let bytes = Data(repeating: 0x61, count: 16_385)
    let metadata = try intent("rust-import-chunk-quota", bytes: bytes)
    _ = try await artifacts.beginImport(metadata, binding: binding)
    // A valid maximal checkpoint keeps this test bounded: 16,384 historical
    // one-byte chunks are fixture state, then the actual owner enforces its quota.
    var stored = try await artifacts.inspectImport(requestID: metadata.importRequestID)
    let one = Data([0x61]); let digest = SHA256Hex.string(of: one)
    stored.chunks = (0..<16_384).map { RuntimeImportChunk(offset: $0, byteCount: 1, sha256: digest) }
    stored.nextOffset = 16_384
    let directory = root.appending(path: "artifacts/.imports-v1")
    let checkpoint = directory.appending(path: "records/\(SHA256Hex.string(of: Data(metadata.importRequestID.utf8))).json")
    try DurableFileWriter.createOrReplaceAtomically(destination: checkpoint, data: CanonicalJSONEncoders.canonical().encode(stored))
    let stage = directory.appending(path: "payloads/\(stored.importID).stage")
    try bytes.prefix(16_384).write(to: stage)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stage.path)
    try restartImportDaemon()
    let owner = try XCTUnwrap(handler)
    func refusal(_ method: String, _ params: [String: JSONValue]) async throws {
      let request = try ArkDeckAgentXPC.requestFrame(method: method, params: params, requestID: "rust-import-quota")
      let response = try JSONDecoder().decode(AgentWireProtocol.Response.self, from: await owner.handleLine(request))
      XCTAssertEqual(response.error?.code, "quotaExceeded")
    }
    try await refusal("artifact.import.append", ["importId": .string(stored.importID), "generation": .string("1"),
      "offset": .string("16384"), "byteCount": .string("1"), "sha256": .string(digest), "base64": .string(one.base64EncodedString())])
    let remaining = 8 * 1024 * 1024 * 1024 - bytes.count
    let full = try ArtifactImportIntent(["schemaVersion": .string(ArtifactImportIntent.schemaVersion),
      "importRequestId": .string("rust-import-capacity"), "kind": .string("flash-bundle"), "targetId": .string(target.targetID),
      "bindingRevision": .string(String(target.bindingRevision)), "deviceProfile": .string("dayu200"),
      "name": .string("images.tar.gz"), "byteCount": .string(String(remaining)), "sha256": .string(String(repeating: "a", count: 64))])
    _ = try await artifacts.beginImport(full, binding: binding)
    try await refusal("artifact.import.begin", object(intent("rust-import-over-capacity").projection))
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  /// `TASK-XPA-017`: `artifact.import.commit` refused by the Import owner, as
  /// Swift's daemon answers each refusal through its handler — the owner's
  /// code and message, its `importOwner` zero-dispatch evidence, and nothing
  /// published. Run with `ARKDECK_CONTROL_FRAME_LOG`, these are the frames the
  /// method's contract publishes `resourceNotFound`, `resourceConflict`,
  /// `artifactIntegrityFailed` and `quotaExceeded` from, so a Runtime held to
  /// that contract answers them instead of rewriting them.
  func testCommitRefusalsCarryTheImportOwnersCodeMessageAndEvidence() async throws {
    try startServer()
    let configured = try XCTUnwrap(handler)
    func send(
      _ method: String, _ params: [String: JSONValue], through owner: RuntimeControlPlaneHandler
    ) async throws -> AgentWireProtocol.Response {
      let request = try ArkDeckAgentXPC.requestFrame(
        method: method, params: params, requestID: "import-commit-refusal")
      return try JSONDecoder().decode(
        AgentWireProtocol.Response.self, from: await owner.handleLine(request))
    }
    func begin(
      _ fields: [String: JSONValue], through owner: RuntimeControlPlaneHandler
    ) async throws -> String {
      let response = try await send("artifact.import.begin", fields, through: owner)
      return try ArtifactImportProjection(XCTUnwrap(response.result)).id
    }
    // One chunk, as the App and the CLI send an upload this small.
    func append(
      _ id: String, _ bytes: Data, through owner: RuntimeControlPlaneHandler
    ) async throws {
      let response = try await send(
        "artifact.import.append",
        [
          "importId": .string(id), "generation": .string("1"), "offset": .string("0"),
          "byteCount": .string(String(bytes.count)),
          "sha256": .string(SHA256Hex.string(of: bytes)),
          "base64": .string(bytes.base64EncodedString()),
        ], through: owner)
      XCTAssertNil(response.error)
    }
    func refused(
      _ id: String, through owner: RuntimeControlPlaneHandler, code: String, message: String,
      file: StaticString = #filePath, line: UInt = #line
    ) async throws {
      let response = try await send(
        "artifact.import.commit", ["importId": .string(id), "generation": .string("1")],
        through: owner)
      XCTAssertFalse(response.ok, file: file, line: line)
      XCTAssertNil(response.result, file: file, line: line)
      XCTAssertEqual(
        response.error,
        AgentWireProtocol.WireError(
          code: code, message: message,
          details: ["phase": .string("importOwner"), "newDispatchCount": .integer(0)]),
        file: file, line: line)
    }

    // An Import this Runtime never began.
    try await refused(
      "imp-00000000-0000-0000-0000-000000000001", through: configured,
      code: "resourceNotFound", message: "Import does not exist")

    // An upload whose bytes have not all arrived.
    let incomplete = try await begin(
      object(intent("commit-incomplete").projection), through: configured)
    try await append(incomplete, Data(hap.prefix(2048)), through: configured)
    try await refused(
      incomplete, through: configured,
      code: "resourceConflict", message: "Import is incomplete or no longer uploadable")

    // A complete upload whose Target this Runtime no longer holds.
    let unadopted = try await begin(
      object(intent("commit-unadopted").projection), through: configured)
    try await append(unadopted, hap, through: configured)
    let capabilities = try RuntimeCapabilityStore(
      directoryURL: root.appending(path: "refusal-capabilities"))
    let noTargets = try RuntimeTargetStore(directoryURL: root.appending(path: "unadopted-targets"))
    let withoutTarget = RuntimeControlPlaneHandler(
      engine: engine, capabilityStore: capabilities, providerIDs: ["hdc"],
      nowUTC: { "2026-09-01T00:00:00Z" }, targetStore: noTargets, artifactStore: artifacts)
    try await refused(
      unadopted, through: withoutTarget,
      code: "resourceConflict", message: "the exact target binding is no longer current")

    // A complete upload bound, when it began, to another identity of its Target.
    let rebound = try ArtifactImportProjection(
      await artifacts.beginImport(
        intent("commit-rebound"),
        binding: .init(
          targetID: target.targetID, bindingRevision: target.bindingRevision,
          stableIdentitySHA256: String(repeating: "a", count: 64)))
    ).id
    try await append(rebound, hap, through: configured)
    try await refused(
      rebound, through: configured,
      code: "resourceConflict", message: "target binding changed during Import")

    // A complete upload whose bytes are not the ones its metadata names.
    var mismatched = try object(intent("commit-digest").projection)
    mismatched["sha256"] = .string(SHA256Hex.string(of: Data(repeating: 0x62, count: hap.count)))
    let digest = try await begin(mismatched, through: configured)
    try await append(digest, hap, through: configured)
    try await refused(
      digest, through: configured,
      code: "artifactIntegrityFailed", message: "Import source digest does not match its metadata")

    // A complete, valid upload the Artifact store has no room to publish.
    let crowdedStore = try RuntimeArtifactStore(
      rootURL: root.appending(path: "crowded-artifacts"), quota: ArtifactQuota(totalBytes: 1024),
      nowUTC: { "2026-09-01T00:00:00Z" })
    let crowdedHandler = RuntimeControlPlaneHandler(
      engine: engine, capabilityStore: capabilities, providerIDs: ["hdc"],
      nowUTC: { "2026-09-01T00:00:00Z" }, targetStore: targets, artifactStore: crowdedStore)
    let crowded = try await begin(
      object(intent("commit-quota").projection), through: crowdedHandler)
    try await append(crowded, hap, through: crowdedHandler)
    try await refused(
      crowded, through: crowdedHandler,
      code: "quotaExceeded", message: "Artifact capacity is exhausted; the Import remains discoverable")

    // Every refused upload stays where it was, with no receipt; the one the
    // store had no room for keeps its durable commit intent.
    for id in [incomplete, unadopted, rebound, digest] {
      let record = try await artifacts.inspectImport(id: id)
      XCTAssertEqual(record.state, "inProgress", id)
      XCTAssertNil(record.receipt, id)
    }
    let pending = try await crowdedStore.inspectImport(id: crowded)
    XCTAssertEqual(pending.state, "committing")
    XCTAssertNil(pending.receipt)
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  /// `TASK-XPA-017`: `artifact.import.inspection` and `artifact.import.release`
  /// refused by the Import owner, as Swift's daemon answers each refusal
  /// through its handler: the owner's code and message and its `importOwner`
  /// zero-dispatch evidence. Run with `ARKDECK_CONTROL_FRAME_LOG`, these are
  /// the frames the two methods' contracts publish `resourceNotFound` and
  /// `inputTooLarge` from, so a Runtime held to those contracts answers them
  /// instead of rewriting them.
  func testInspectionAndReleaseRefusalsCarryTheImportOwnersCodeMessageAndEvidence() async throws {
    try startServer()
    let configured = try XCTUnwrap(handler)
    func refused(
      _ method: String, _ params: [String: JSONValue], code: String, message: String,
      file: StaticString = #filePath, line: UInt = #line
    ) async throws {
      let request = try ArkDeckAgentXPC.requestFrame(
        method: method, params: params, requestID: "import-read-refusal")
      let response = try JSONDecoder().decode(
        AgentWireProtocol.Response.self, from: await configured.handleLine(request))
      XCTAssertFalse(response.ok, file: file, line: line)
      XCTAssertNil(response.result, file: file, line: line)
      XCTAssertEqual(
        response.error,
        AgentWireProtocol.WireError(
          code: code, message: message,
          details: ["phase": .string("importOwner"), "newDispatchCount": .integer(0)]),
        file: file, line: line)
    }

    // An Import this Runtime never began, by either selector, and its release.
    let missing = "imp-00000000-0000-0000-0000-000000000001"
    try await refused(
      "artifact.import.inspection", ["importId": .string(missing)],
      code: "resourceNotFound", message: "Import does not exist")
    try await refused(
      "artifact.import.inspection", ["importRequestId": .string("never-began")],
      code: "resourceNotFound", message: "Import does not exist")
    try await refused(
      "artifact.import.release", ["importId": .string(missing), "generation": .string("2")],
      code: "resourceNotFound", message: "Import does not exist")

    // A committed HAP more active Jobs reference than the inspection reports.
    let imported = try await commit(append(begin(), data: hap))
    let lease = try XCTUnwrap(object(XCTUnwrap(object(imported.value)["receipt"]))["lease"])
    var accepted = Set<String>()
    for index in 0...1000 {
      let request = try RuntimeOperationRequest(
        requestID: "referencing-\(index)", idempotencyKey: "referencing-\(index)",
        target: .init(targetID: target.targetID, expectedBindingRevision: 1),
        operation: .init(id: "debug.hap", version: 1),
        inputs: [
          "hapArtifactLease": lease, "bundleName": .string("com.example.fixture"),
          "abilityName": .string("EntryAbility"),
        ])
      accepted.insert(try await engine.submit(RuntimeOperationCodec.encodeRequest(request)).jobID)
    }
    XCTAssertEqual(accepted.count, 1001)
    try await refused(
      "artifact.import.inspection", ["importId": .string(imported.id)],
      code: "inputTooLarge", message: "Import reference inspection exceeds its Job bound")
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testAppAndCLIUseTheSameTypedImportWithoutSharingUploadOwnership() async throws {
    try startServer()
    let endpoint = AgentXPCEndpoint(handler: try XCTUnwrap(handler), appJobs: AgentXPCAppJobGate())
    let file = root.appending(path: "shared.hap")
    try hap.write(to: file)
    let cliReply = try cli(["artifact", "import", "hap", "--import-request-id", "cli-owner",
      "--target", target.targetID, "--file", file.path])
    XCTAssertEqual(cliReply.0, 0)
    let cliImport = try ArtifactImportProjection(XCTUnwrap(cliReply.1["result"]))
    let send: RuntimeAppArtifactUpload.Send = { method, params in
      let id = UUID().uuidString
      let frame = try ArkDeckAgentXPC.requestFrame(method: method, params: params, requestID: id)
      let current = try ControlProtocolContract.requestFields(frame)
      XCTAssertEqual(current["protocolVersion"], .string("1.0.0"))
      return try await withCheckedThrowingContinuation { continuation in
        endpoint.sendRequestFrame(frame) { bytes, refusal in
          if let bytes { continuation.resume(returning: bytes) }
          else { continuation.resume(throwing: AgentExecutionControlFailure("admissionDenied", refusal ?? "no reply")) }
        }
      }
    }
    let appReceipt = try await RuntimeAppArtifactUpload.upload(
      fileURL: file, kind: "hap", targetID: target.targetID, bindingRevision: target.bindingRevision,
      name: "shared.hap", byteCount: hap.count, sha256: SHA256Hex.string(of: hap), send: send)
    guard case .object(let cliReceipt)? = try object(cliImport.value)["receipt"] else { return XCTFail("CLI receipt missing") }
    XCTAssertEqual(appReceipt["sha256"], cliReceipt["sha256"])
    XCTAssertEqual(appReceipt["byteCount"], cliReceipt["byteCount"])
    XCTAssertNotEqual(appReceipt["lease"], cliReceipt["lease"], "each caller retains its own immutable owner")
    guard case .object(let cliIntent) = cliImport.intent.projection else { return XCTFail("intent missing") }
    let foreignBytes = try await send("artifact.import.begin", cliIntent)
    let foreign = try JSONDecoder().decode([String: JSONValue].self, from: foreignBytes)
    XCTAssertEqual(foreign["ok"], .bool(false))
    if case .object(let error)? = foreign["error"] { XCTAssertEqual(error["code"], .string("admissionDenied")) }
    else { XCTFail("ownership refusal is missing") }
    var patch = cliIntent
    patch["kind"] = .string("workspace-patch"); patch["name"] = .string("change.patch")
    XCTAssertNil(AgentXPCEndpoint.admission(of: try ArkDeckAgentXPC.requestFrame(method: "artifact.import.begin", params: patch)))
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  private func appSend(_ method: String, _ params: [String: JSONValue]) async throws -> Data {
    let endpoint = AgentXPCEndpoint(handler: try XCTUnwrap(handler), appJobs: AgentXPCAppJobGate())
    let frame = try ArkDeckAgentXPC.requestFrame(method: method, params: params)
    return try await withCheckedThrowingContinuation { continuation in
      endpoint.sendRequestFrame(frame) { bytes, refusal in
        if let bytes { continuation.resume(returning: bytes) }
        else { continuation.resume(throwing: AgentExecutionControlFailure("admissionDenied", refusal ?? "no reply")) }
      }
    }
  }

  private func restartImportDaemon() throws {
    server?.stop()
    server = nil
    handler = nil
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:00Z" })
    try startServer()
  }

  func testAppUploadOwnershipSurvivesRestartForRetryAppendCommitAndAbort() async throws {
    try startServer()
    let fields = try object(intent("app-resume").projection)
    let began = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.begin", fields)))
    let abortFields = try object(intent("app-abort").projection)
    let aborting = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.begin", abortFields)))
    try restartImportDaemon()

    let same = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.begin", fields)))
    XCTAssertEqual(same.id, began.id)
    let selector: [String: JSONValue] = ["importId": .string(began.id), "generation": .string("1")]
    var append = selector
    append.merge(["offset": .string("0"), "byteCount": .string(String(hap.count)),
      "sha256": .string(SHA256Hex.string(of: hap)), "base64": .string(hap.base64EncodedString())]) { _, new in new }
    let advanced = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.append", append)))
    XCTAssertEqual(advanced.nextOffset, hap.count)
    let committed = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.commit", selector)))
    XCTAssertEqual(committed.state, "committed")
    let aborted = try ArtifactImportProjection(RuntimeAppReadResources.result(await appSend("artifact.import.abort", [
      "importRequestId": .string(aborting.intent.importRequestID), "generation": .string("1")])))
    XCTAssertEqual(aborted.state, "aborted")
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "artifacts/.imports-v1/payloads/\(aborting.id).stage").path))
    XCTAssertEqual(dispatcher.dispatchCount, 0)
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  func testRestartDoesNotGiveAppOwnershipOfCLIOrUnmarkedImports() async throws {
    try startServer()
    let cli = try await begin("cli-owned")
    let unmarked = try await begin("old-unmarked")
    let recordURL = root.appending(path: "artifacts/.imports-v1/records/\(SHA256Hex.string(of: Data("old-unmarked".utf8))).json")
    var oldRecord = try ControlFrameJSON.decodeObject(Data(contentsOf: recordURL), maximumBytes: 4 * 1024 * 1024)
    oldRecord.removeValue(forKey: "appOwned")
    try DurableFileWriter.createOrReplaceAtomically(destination: recordURL, data: CanonicalJSONEncoders.canonical().encode(oldRecord))
    try restartImportDaemon()
    for record in [cli, unmarked] {
      let attempts: [(String, [String: JSONValue])] = [
        ("artifact.import.begin", try object(record.intent.projection)),
        ("artifact.import.append", ["importId": .string(record.id), "generation": .string("1"),
          "offset": .string("0"), "byteCount": .string(String(hap.count)),
          "sha256": .string(SHA256Hex.string(of: hap)), "base64": .string(hap.base64EncodedString())]),
        ("artifact.import.commit", ["importId": .string(record.id), "generation": .string("1")]),
        ("artifact.import.abort", ["importRequestId": .string(record.intent.importRequestID), "generation": .string("1")]),
      ]
      for (method, params) in attempts {
        let reply = try JSONDecoder().decode([String: JSONValue].self, from: await appSend(method, params))
        XCTAssertEqual(reply["ok"], .bool(false), method)
        XCTAssertEqual(try object(XCTUnwrap(reply["error"]))["code"], .string("admissionDenied"), method)
      }
      let unchanged = try await artifacts.inspectImport(id: record.id)
      XCTAssertEqual(unchanged.state, "inProgress")
      XCTAssertEqual(unchanged.nextOffset, 0)
    }
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  private actor RestartingAppSender {
    let makeEndpoint: @Sendable () throws -> AgentXPCEndpoint
    let lostMethod: String
    var endpoint: AgentXPCEndpoint
    var restarted = false
    var methods: [String] = []

    init(lostMethod: String, makeEndpoint: @escaping @Sendable () throws -> AgentXPCEndpoint) throws {
      self.lostMethod = lostMethod
      self.makeEndpoint = makeEndpoint
      endpoint = try makeEndpoint()
    }

    func send(_ method: String, _ params: [String: JSONValue]) async throws -> Data {
      methods.append(method)
      let frame = try ArkDeckAgentXPC.requestFrame(method: method, params: params)
      let current = endpoint
      let response: Data = try await withCheckedThrowingContinuation { continuation in
        current.sendRequestFrame(frame) { bytes, refusal in
          if let bytes { continuation.resume(returning: bytes) }
          else { continuation.resume(throwing: AgentExecutionControlFailure("admissionDenied", refusal ?? "no reply")) }
        }
      }
      if method == lostMethod, !restarted {
        restarted = true
        endpoint = try makeEndpoint()
        throw FixtureError.injected
      }
      return response
    }
  }

  func testAppLostReplyAfterRestartCleansStagingWithoutReplayingCommit() async throws {
    try startServer()
    let file = root.appending(path: "restart.hap")
    try hap.write(to: file)
    let rootURL = root!
    let targetStore = targets!
    let recordingDispatcher = dispatcher!
    let makeEndpoint: @Sendable () throws -> AgentXPCEndpoint = {
      let artifacts = try RuntimeArtifactStore(rootURL: rootURL.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:00Z" })
      let capabilities = try RuntimeCapabilityStore(directoryURL: rootURL.appending(path: "capabilities"))
      let engine = try RuntimeJobEngine(configuration: .init(stateDirectory: rootURL.appending(path: "engine")),
        providers: DeviceProviderRegistry(providers: []), dispatcher: recordingDispatcher,
        capabilityStore: capabilities, artifactStore: artifacts, nowUTC: { "2026-09-01T00:00:00Z" })
      let handler = RuntimeControlPlaneHandler(engine: engine, capabilityStore: capabilities, providerIDs: [],
        nowUTC: { "2026-09-01T00:00:00Z" }, targetStore: targetStore, artifactStore: artifacts)
      return AgentXPCEndpoint(handler: handler, appJobs: AgentXPCAppJobGate())
    }
    for lostMethod in ["artifact.import.begin", "artifact.import.append", "artifact.import.commit"] {
      let sender = try RestartingAppSender(lostMethod: lostMethod, makeEndpoint: makeEndpoint)
      let send: RuntimeAppArtifactUpload.Send = { method, params in
        try await sender.send(method, params)
      }
      do {
        _ = try await RuntimeAppArtifactUpload.upload(fileURL: file, kind: "hap", targetID: target.targetID,
          bindingRevision: target.bindingRevision, name: "restart.hap", byteCount: hap.count,
          sha256: SHA256Hex.string(of: hap), send: send)
        XCTFail("lost reply must remain a failure")
      } catch FixtureError.injected { }
      let methods = await sender.methods
      XCTAssertEqual(methods.filter { $0 == "artifact.import.begin" }.count, 1)
      XCTAssertEqual(methods.filter { $0 == "artifact.import.abort" }.count, lostMethod == "artifact.import.commit" ? 0 : 1)
      XCTAssertEqual(methods.filter { $0 == "artifact.import.commit" }.count, lostMethod == "artifact.import.commit" ? 1 : 0)
    }
    let page = try object(await artifacts.listImports([:]))
    guard case .array(let rows)? = page["items"] else { return XCTFail("Import page missing") }
    XCTAssertEqual(rows.count, 3)
    let states = try rows.map { try ArtifactImportProjection($0).state }
    XCTAssertEqual(states.filter { $0 == "aborted" }.count, 2)
    XCTAssertEqual(states.filter { $0 == "committed" }.count, 1)
    for row in rows {
      let record = try ArtifactImportProjection(row)
      XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "artifacts/.imports-v1/payloads/\(record.id).stage").path))
    }
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testStableRequestOwnerExactRetryAndConflictingChunksAcrossRestart() async throws {
    let begun = try await begin()
    let first = Data(hap.prefix(100))
    let partial = try await append(begun, data: first)
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:01Z" })
    let same = try await begin()
    XCTAssertEqual(same.id, begun.id); XCTAssertEqual(same.nextOffset, 100)
    let duplicate = try await append(same, data: first)
    XCTAssertEqual(duplicate.value, partial.value)
    await assertCode("resourceConflict") { _ = try await self.append(same, data: Data(repeating: 0x62, count: 100)) }
    await assertCode("resourceConflict") { _ = try await self.append(same, data: Data([1]), offset: 101) }
    await assertCode("idempotencyConflict") {
      _ = try await self.artifacts.beginImport(self.intent(bytes: Data(repeating: 0x62, count: self.hap.count)), binding: self.binding)
    }
    let complete = try await append(same, data: Data(hap.dropFirst(100)), offset: 100)
    let published = try await commit(complete)
    let replayed = try await commit(complete)
    XCTAssertEqual(published.value, replayed.value)
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:02Z" })
    let rediscovered = try ArtifactImportProjection(await artifacts.inspectImport(requestID: "upload-test").projection)
    XCTAssertEqual(rediscovered.value, published.value)
    let receipt = try object(object(published.value)["receipt"]!)
    let resolved = try await artifacts.resolveLease(text(receipt["lease"]))
    XCTAssertEqual(try Data(contentsOf: resolved.fileURL), hap)
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "artifacts/.imports-v1/payloads/\(begun.id).stage").path))
  }

  func testAbortIsDurableTombstoneAndCannotAbortCommit() async throws {
    let begun = try await begin()
    _ = try await append(begun, data: Data(hap.prefix(100)))
    let aborted = try await artifacts.abortImport(requestID: "upload-test", generation: 1)
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:01Z" })
    let retried = try await artifacts.abortImport(requestID: "upload-test", generation: 1)
    XCTAssertEqual(aborted, retried)
    let repeatedBegin = try await begin()
    XCTAssertEqual(repeatedBegin.state, "aborted"); XCTAssertEqual(repeatedBegin.id, begun.id)
    await assertCode("resourceConflict") { _ = try await self.append(begun, data: self.hap) }
    let second = try await begin("committed-upload")
    let full = try await append(second, data: hap)
    _ = try await commit(full)
    await assertCode("resourceConflict") { _ = try await self.artifacts.abortImport(requestID: "committed-upload", generation: 1) }
  }

  func testCorruptCommittedPrefixIsNeverRecreatedOrOverwritten() async throws {
    let begun = try await begin()
    _ = try await append(begun, data: Data(hap.prefix(100)))
    let payload = root.appending(path: "artifacts/.imports-v1/payloads/\(begun.id).stage")
    let fd = open(payload.path, O_WRONLY | O_NOFOLLOW)
    XCTAssertGreaterThanOrEqual(fd, 0)
    var changed: UInt8 = 0xff; XCTAssertEqual(pwrite(fd, &changed, 1, 4), 1); close(fd)
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:01Z" })
    await assertCode("recordUnreadable") { _ = try await self.artifacts.inspectImport(id: begun.id) }
    await assertCode("recordUnreadable") { _ = try await self.append(begun, data: self.hap) }
    XCTAssertEqual(try Data(contentsOf: payload)[4], 0xff)
    try FileManager.default.removeItem(at: payload)
    await assertCode("recordUnreadable") { _ = try await self.artifacts.inspectImport(id: begun.id) }
    XCTAssertFalse(FileManager.default.fileExists(atPath: payload.path))
  }

  func testSymlinkRecordAndStagingAreRefusedWithoutFollowingThem() async throws {
    let begun = try await begin()
    let payload = root.appending(path: "artifacts/.imports-v1/payloads/\(begun.id).stage")
    let outside = root.appending(path: "unrelated")
    try hap.write(to: outside)
    try FileManager.default.removeItem(at: payload)
    try FileManager.default.createSymbolicLink(at: payload, withDestinationURL: outside)
    await assertCode("recordUnreadable") { _ = try await self.artifacts.inspectImport(id: begun.id) }
    XCTAssertEqual(try Data(contentsOf: outside), hap)
    let missing = root.appending(path: "does-not-exist")
    let key = SHA256Hex.string(of: Data("dangling".utf8))
    try FileManager.default.createSymbolicLink(at: root.appending(path: "artifacts/.imports-v1/records/\(key).json"), withDestinationURL: missing)
    await assertCode("recordUnreadable") { _ = try await self.artifacts.inspectImport(requestID: "dangling") }
  }

  func testSnapshotRemainsFixedAfterMutationRestartAndRejectsQueryDrift() async throws {
    _ = try await begin("first"); _ = try await begin("second")
    let first = try await artifacts.listImports(["pageSize": .integer(1)])
    try ArtifactImportProjection.validatePage(first)
    let fields = try object(first); let cursor = try text(fields["nextCursor"])
    _ = try await begin("third")
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:01Z" })
    let next = try await artifacts.listImports(["pageSize": .integer(1), "cursor": .string(cursor)])
    try ArtifactImportProjection.validatePage(next)
    XCTAssertEqual(try object(next)["snapshotRevision"], fields["snapshotRevision"])
    XCTAssertEqual(try object(next)["hasMore"], .bool(false))
    await assertCode("invalidCursor") { _ = try await self.artifacts.listImports(["pageSize": .integer(2), "cursor": .string(cursor)]) }
  }

  func testRealProcessKillRecoversPartialSyncedCommittingAndPublishedWindows() async throws {
    for window in ["import-partial", "import-synced", "import-committing", "import-published"] {
      let directory = root.appending(path: window)
      let child = Process()
      child.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: "ArkDeckEngineCrashFixture")
      child.arguments = [window, directory.path]; child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
      try child.run()
      defer { if child.isRunning { kill(child.processIdentifier, SIGKILL); child.waitUntilExit() } }
      let ready = directory.appending(path: "ready")
      let end = Date().addingTimeInterval(15)
      while child.isRunning && !FileManager.default.fileExists(atPath: ready.path) && Date() < end { usleep(10_000) }
      guard FileManager.default.fileExists(atPath: ready.path) else { XCTFail("crash fixture never reached \(window)"); continue }
      kill(child.processIdentifier, SIGKILL); child.waitUntilExit()
      XCTAssertEqual(child.terminationReason, .uncaughtSignal)
      let store = try RuntimeArtifactStore(rootURL: directory.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:02Z" })
      let recovered = try await store.inspectImport(requestID: "crash-upload")
      let interruptedAppend = ["import-partial", "import-synced"].contains(window)
      XCTAssertEqual(recovered.nextOffset, interruptedAppend ? 32 : hap.count)
      let staged = directory.appending(path: "artifacts/.imports-v1/payloads/\(recovered.importID).stage")
      XCTAssertEqual(try Data(contentsOf: staged).count, recovered.nextOffset)
      if interruptedAppend {
        let suffix = Data(hap.dropFirst(32))
        _ = try await store.appendImport(id: recovered.importID, generation: 1, offset: 32, chunk: suffix, sha256: SHA256Hex.string(of: suffix))
      }
      let result = try ArtifactImportProjection(await store.commitImport(id: recovered.importID, generation: 1) { _, _ in
        if !interruptedAppend { throw FixtureError.injected } // A durable validation decision must not be re-run.
        return ["kind": .string("hap"), "container": .string("zip")]
      })
      XCTAssertEqual(result.state, "committed")
      let inventory = try await store.list(jobID: recovered.importID)
      XCTAssertEqual(inventory.count, 1, "restart must converge on one immutable Artifact")
      let replay = try await store.commitImport(id: recovered.importID, generation: 1) { _, _ in throw FixtureError.injected }
      XCTAssertEqual(replay, result.value)
      XCTAssertFalse(FileManager.default.fileExists(atPath: staged.path))
    }
  }

  func testCLIResumesStagedHAPReturnsSameReceiptAndCreatesNoJob() async throws {
    let begun = try await begin()
    _ = try await append(begun, data: Data(hap.prefix(32)))
    try startServer()
    let file = root.appending(path: "fixture.hap"); try hap.write(to: file)
    let args = ["artifact", "import", "hap", "--import-request-id", "upload-test", "--target", target.targetID, "--file", file.path]
    let result = try cli(args)
    XCTAssertEqual(result.0, 0, "\(result.1)")
    let projection = try ArtifactImportProjection(XCTUnwrap(result.1["result"]))
    XCTAssertEqual(projection.id, begun.id); XCTAssertEqual(projection.state, "committed")
    let repeated = try cli(args)
    XCTAssertEqual(repeated.0, 0); XCTAssertEqual(repeated.1["result"], result.1["result"])
    let inspected = try cli(["artifact", "import", "inspect", "--import-request-id", "upload-test"])
    XCTAssertEqual(inspected.0, 0)
    let inspection = try ArtifactImportInspectionProjection(XCTUnwrap(inspected.1["result"]))
    XCTAssertEqual(inspection.imported.value, result.1["result"])
    XCTAssertEqual(inspection.activeJobIDs, []); XCTAssertEqual(inspection.activeMaterializationCount, 0)
    let jobs = try await engine.jobListSnapshot(RuntimeJobListQuery([:]))
    XCTAssertEqual(try object(jobs)["items"], .array([])); XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testCLIReleaseIsGenerationBoundRediscoverableAndDoesNotRepinOnUploadRetry() async throws {
    try startServer()
    let file = root.appending(path: "fixture.hap"); try hap.write(to: file)
    let upload = ["artifact", "import", "hap", "--import-request-id", "release-cli", "--target", target.targetID, "--file", file.path]
    let committed = try cli(upload)
    XCTAssertEqual(committed.0, 0)
    let record = try ArtifactImportProjection(XCTUnwrap(committed.1["result"]))
    let command = ["artifact", "import", "release", "--import", record.id, "--generation", "2"]
    let released = try cli(command)
    XCTAssertEqual(released.0, 0, "\(released.1)")
    let receipt = try ArtifactImportReleaseProjection(XCTUnwrap(released.1["result"]))
    XCTAssertEqual(receipt.importID, record.id)
    let repeated = try cli(command)
    XCTAssertEqual(repeated.0, 0); XCTAssertEqual(repeated.1["result"], released.1["result"])
    let stale = try cli(["artifact", "import", "release", "--import", record.id, "--generation", "3"])
    XCTAssertNotEqual(stale.0, 0)
    XCTAssertEqual(try object(XCTUnwrap(stale.1["error"]))["code"], .string("resourceConflict"))
    let inspected = try cli(["artifact", "import", "inspect", "--import", record.id])
    let current = try ArtifactImportInspectionProjection(XCTUnwrap(inspected.1["result"])).imported
    XCTAssertEqual(current.state, "released"); XCTAssertEqual(current.generation, 3)
    XCTAssertEqual(try object(current.value)["receipt"], try object(record.value)["receipt"])
    let listed = try cli(["artifact", "import", "list", "--state", "released"])
    XCTAssertEqual(try object(XCTUnwrap(listed.1["result"]))["items"], .array([current.value]))
    let retry = try cli(upload)
    XCTAssertEqual(retry.0, 1); XCTAssertEqual(retry.1["result"], current.value)
    let metadata = try await artifacts.inspect(jobID: record.id, artifactID: receipt.artifactID)
    XCTAssertFalse(metadata.retention.pinned)
    let bytes = try await artifacts.read(jobID: record.id, artifactID: receipt.artifactID, maximumBytes: hap.count, allowSensitive: false)
    XCTAssertEqual(bytes, hap)
    let jobs = try await engine.listJobs(); XCTAssertTrue(jobs.isEmpty); XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testCLIInspectionReportsOnlyExactImportJobReferencesAndKeepsRecoveryWireStable() async throws {
    let begun = try await begin()
    _ = try await append(begun, data: hap)
    let imported = try await commit(begun)
    let receipt = try object(XCTUnwrap(object(imported.value)["receipt"]))
    try startServer()
    let request = try RuntimeOperationRequest(requestID: "referencing-job", idempotencyKey: "referencing-job",
      target: .init(targetID: target.targetID, expectedBindingRevision: 1), operation: .init(id: "debug.hap", version: 1),
      inputs: ["hapArtifactLease": try XCTUnwrap(receipt["lease"]), "bundleName": .string("com.example.fixture"), "abilityName": .string("EntryAbility")])
    let accepted = try await engine.submit(RuntimeOperationCodec.encodeRequest(request))
    let response = try cli(["artifact", "import", "inspect", "--import", imported.id])
    XCTAssertEqual(response.0, 0, "\(response.1)")
    let inspection = try ArtifactImportInspectionProjection(XCTUnwrap(response.1["result"]))
    XCTAssertEqual(inspection.imported.id, imported.id); XCTAssertEqual(inspection.activeJobIDs, [accepted.jobID])
    XCTAssertEqual(inspection.activeMaterializationCount, 0)
    let other = try await begin("unrelated")
    let unrelated = try cli(["artifact", "import", "inspect", "--import-request-id", "unrelated"])
    let otherInspection = try ArtifactImportInspectionProjection(XCTUnwrap(unrelated.1["result"]))
    XCTAssertEqual(otherInspection.imported.id, other.id); XCTAssertEqual(otherInspection.activeJobIDs, [])
    let recovery = try AgentClient(socketPath: XCTUnwrap(server).socketURL.path)

      .request(method: "artifact.import.inspect", params: ["importId": .string(imported.id)])
    XCTAssertEqual(try ArtifactImportProjection(recovery).value, imported.value)
    try await engine.requestCancel(jobID: accepted.jobID)
    _ = try await engine.releaseImport(id: imported.id, generation: 2)
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testCLIChangedSourceFailsIntegrityWithoutAbortingStaging() async throws {
    let begun = try await begin()
    _ = try await append(begun, data: Data(hap.prefix(100)))
    try startServer()
    let file = root.appending(path: "fixture.hap"); var changed = hap; changed[100] = 0xff; try changed.write(to: file)
    let result = try cli(["artifact", "import", "hap", "--import-request-id", "upload-test", "--target", target.targetID, "--file", file.path])
    XCTAssertNotEqual(result.0, 0)
    XCTAssertEqual(try object(XCTUnwrap(result.1["error"]))["code"], .string("artifactIntegrityFailed"))
    let saved = try await artifacts.inspectImport(id: begun.id)
    XCTAssertEqual(saved.state, "inProgress"); XCTAssertEqual(saved.nextOffset, 100); XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testCLIRegisteredValidatorsKeepPatchExactSensitiveNativeSignedAndFlashPinned() async throws {
    let patch = Data("diff --git a/src/main.txt b/src/main.txt\n--- a/src/main.txt\n+++ b/src/main.txt\n@@ -1 +1 @@\n-old\n+token=private-source-input\n".utf8)
    let native = NativeLibraryTestFixture.arm64ELF()
    let archive = Data(repeating: 0xab, count: 2 * 1024 * 1024 + 10)
    let archiveDigest = SHA256Hex.string(of: archive)
    let policy = FlashBundleImportPolicy(expectedByteCount: archive.count, expectedSHA256: archiveDigest) { url in
      guard try Data(contentsOf: url) == archive else { throw FixtureError.injected }
      return FlashBundleImportValidation(byteCount: archive.count, sha256: archiveDigest)
    }
    try startServer(policy: policy)
    for (kind, name, bytes) in [("workspace-patch", "fixture.patch", patch), ("native-library", "libfixture.so", native), ("flash-bundle", "daily-images.tar.gz", archive)] {
      let file = root.appending(path: name); try bytes.write(to: file)
      let result = try cli(["artifact", "import", kind, "--import-request-id", "upload-" + kind, "--target", target.targetID, "--file", file.path])
      XCTAssertEqual(result.0, 0, "\(result.1)")
      let projection = try ArtifactImportProjection(XCTUnwrap(result.1["result"]))
      let receipt = try object(object(projection.value)["receipt"]!)
      let lease = try await artifacts.resolveLease(text(receipt["lease"]))
      XCTAssertEqual(try Data(contentsOf: lease.fileURL), bytes)
      XCTAssertEqual(receipt["privacy"], .string(kind == "workspace-patch" ? "sensitive" : "standard"))
    }
    let bad = root.appending(path: "libinvalid.so"); try hap.write(to: bad)
    let failure = try cli(["artifact", "import", "native-library", "--import-request-id", "bad-native", "--target", target.targetID, "--file", bad.path])
    XCTAssertNotEqual(failure.0, 0)
    let failed = try await artifacts.inspectImport(requestID: "bad-native")
    XCTAssertEqual(failed.state, "inProgress"); XCTAssertNil(failed.receipt)
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  /// Record the real daemon views for every locally registered publication kind.
  /// A workspace patch deliberately has a nullable binding revision; no device runs.
  func testCommittedImportViewsPreserveEveryRegisteredValidationAndNullablePatchBinding() async throws {
    try startServer()
    let client = try AgentClient(socketPath: XCTUnwrap(server).socketURL.path)
    let patch = Data("diff --git a/a b/a\n--- a/a\n+++ b/a\n+token=exact-source\n".utf8)
    for (kind, name, bytes) in [("hap", "view.hap", hap), ("workspace-patch", "view.patch", patch),
      ("native-library", "libview.so", NativeLibraryTestFixture.arm64ELF())] {
      let file = root.appending(path: name); try bytes.write(to: file)
      let response = try cli(["artifact", "import", kind, "--import-request-id", "view-" + kind,
        "--target", target.targetID, "--file", file.path])
      XCTAssertEqual(response.0, 0, "\(response.1)")
      let imported = try ArtifactImportProjection(XCTUnwrap(response.1["result"]))
      let inspected = try client.request(method: "artifact.import.inspect", params: ["importRequestId": .string("view-" + kind)])
      XCTAssertEqual(inspected, imported.value)
      _ = try client.request(method: "artifact.import.inspection", params: ["importId": .string(imported.id)])
      let owner: JSONValue = .object(["kind": .string("import"), "id": .string(imported.id)])
      let listed = try object(client.request(method: "artifact.list", params: ["owner": owner]))
      guard case .array(let items)? = listed["items"], let item = items.first else { return XCTFail("missing publication") }
      let artifact = try object(item)
      if kind == "workspace-patch" { XCTAssertEqual(try object(XCTUnwrap(artifact["binding"]))["bindingRevision"], .null) }
      _ = try client.request(method: "artifact.inspect", params: ["owner": owner, "artifactId": try XCTUnwrap(artifact["artifactId"])])
    }
    _ = try client.request(method: "artifact.import.list", params: [:])
    _ = try client.request(method: "artifact.import.list", params: ["target": .string(target.targetID), "state": .string("committed")])
    let first = try object(client.request(method: "artifact.import.list", params: ["pageSize": .integer(1)]))
    let cursor = try XCTUnwrap(first["nextCursor"])
    _ = try client.request(method: "artifact.import.list", params: ["pageSize": .integer(1), "cursor": cursor])
    let invalidLists: [[String: JSONValue]] = [["state": .string("unknown")], ["pageSize": .integer(0)], ["cursor": .string("foreign")]]
    for params in invalidLists {
      XCTAssertThrowsError(try client.request(method: "artifact.import.list", params: params))
    }
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testCLILostBeginAppendAndCommitRepliesRediscoverOneImportWithoutResendingBytes() async throws {
    try startServer()
    let handler = try XCTUnwrap(self.handler)
    let path = root.appending(path: "drop.sock").path
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listener, 0)
    defer { close(listener) }
    var address = sockaddr_un(); address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { destination in
      path.utf8CString.withUnsafeBytes { destination.copyMemory(from: $0) }
    }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    XCTAssertEqual(bound, 0); XCTAssertEqual(listen(listener, 2), 0)
    let served = expectation(description: "all lost replies recovered")
    DispatchQueue.global().async {
      defer { served.fulfill() }
      var dropped = Set<String>()
      // Each of the eight business requests verifies health on the same connection.
      for _ in 0..<8 {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&ready, 1, 5000) > 0 else { return XCTFail("missing recovery request") }
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { return XCTFail("fixture accept failed") }
        defer { close(connection) }
        var noSignal: Int32 = 1
        _ = setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout.size(ofValue: noSignal)))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        _ = setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
        for _ in 0..<2 {
        var frame = Data(); var buffer = [UInt8](repeating: 0, count: 8192)
        while !frame.contains(10) && frame.count < 4 * 1024 * 1024 {
          let count = read(connection, &buffer, buffer.count)
          guard count > 0 else { return XCTFail("fixture request incomplete") }
          frame.append(contentsOf: buffer.prefix(count))
        }
        let request = Data(frame.prefix { $0 != 10 })
        guard let object = try? JSONSerialization.jsonObject(with: request) as? [String: Any], let method = object["method"] as? String else {
          return XCTFail("fixture request malformed")
        }
        let shouldDrop = ["artifact.import.begin", "artifact.import.append", "artifact.import.commit"].contains(method) && dropped.insert(method).inserted
        let done = DispatchSemaphore(value: 0)
        Task.detached {
          defer { done.signal() }
          let response = await handler.handleLine(request)
          if !shouldDrop {
            response.withUnsafeBytes { bytes in
              var sent = 0
              while sent < bytes.count {
                let count = write(connection, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if count <= 0 { break }; sent += count
              }
            }
          }
        }
        guard done.wait(timeout: .now() + 5) == .success else { return XCTFail("fixture owner stalled") }
        }
      }
      XCTAssertEqual(dropped.count, 3)
    }
    let file = root.appending(path: "fixture.hap"); try hap.write(to: file)
    let result = try cli(["artifact", "import", "hap", "--import-request-id", "lost-replies", "--target", target.targetID, "--file", file.path], socketPath: path)
    XCTAssertEqual(result.0, 0, "\(result.1)")
    let projection = try ArtifactImportProjection(XCTUnwrap(result.1["result"]))
    let record = try await artifacts.inspectImport(requestID: "lost-replies")
    XCTAssertEqual(projection.id, record.importID); XCTAssertEqual(record.state, "committed")
    XCTAssertEqual(record.chunks.count, 1, "inspect must skip the already committed chunk")
    XCTAssertEqual(dispatcher.dispatchCount, 0)
    await fulfillment(of: [served], timeout: 6)
  }

  func testCLIExpiredBudgetKeepsExistingUploadAndNeverAborts() async throws {
    let record = try await begin()
    _ = try await append(record, data: Data(hap.prefix(100)))
    try startServer(observer: { method in
      if method == "artifact.import.inspect" { Thread.sleep(forTimeInterval: 0.05) }
    })
    let file = root.appending(path: "fixture.hap"); try hap.write(to: file)
    let result = try cli(["artifact", "import", "hap", "--import-request-id", "upload-test", "--target", target.targetID, "--file", file.path, "--timeout", "20ms"])
    XCTAssertEqual(result.0, 75, "\(result.1)")
    let saved = try await artifacts.inspectImport(id: record.id)
    XCTAssertEqual(saved.state, "inProgress"); XCTAssertEqual(saved.nextOffset, 100)
  }

  func testDeclaredStagingQuotaDoesNotDeleteAnotherOwnerOrAllocateDeclaredBytes() async throws {
    var fields = try object(intent("large").projection)
    fields["kind"] = .string("flash-bundle"); fields["name"] = .string("images.tar.gz")
    fields["deviceProfile"] = .string("dayu200"); fields["byteCount"] = .string(String(8 * 1024 * 1024 * 1024))
    let large = try ArtifactImportProjection(await artifacts.beginImport(ArtifactImportIntent(fields), binding: binding))
    await assertCode("quotaExceeded") { _ = try await self.begin("next") }
    let persisted = try await artifacts.inspectImport(id: large.id)
    XCTAssertEqual(persisted.nextOffset, 0); XCTAssertEqual(persisted.state, "inProgress")
    _ = try await artifacts.abortImport(requestID: "large", generation: 1)
    let next = try await begin("next"); XCTAssertEqual(next.nextOffset, 0)
  }

  func testPublishedButUncommittedImportCannotBeResolvedAsAnInputLease() async throws {
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), importFault: { point in
      if point == .afterPublication { throw FixtureError.injected }
    }, nowUTC: { "2026-09-01T00:00:00Z" })
    let begun = try await begin(); let full = try await append(begun, data: hap)
    do { _ = try await commit(full); XCTFail("expected publication fault") } catch FixtureError.injected { }
    let published = try await artifacts.list(jobID: begun.id)
    let item = try XCTUnwrap(published.first)
    let lease = "lease-v1:\(begun.id):\(item.artifactID)"
    do { _ = try await artifacts.resolveLease(lease); XCTFail("uncommitted lease must not be executable") }
    catch RuntimeArtifactError.artifactNotFound { }
    artifacts = try RuntimeArtifactStore(rootURL: root.appending(path: "artifacts"), nowUTC: { "2026-09-01T00:00:01Z" })
    _ = try await commit(full)
    let resolved = try await artifacts.resolveLease(lease)
    XCTAssertEqual(resolved.sha256, SHA256Hex.string(of: hap))
  }

  func testClosedMetadataAndProjectionRejectAmbiguousCountsAndOwners() async throws {
    let metadata = try object(intent().projection)
    for (key, value) in [("byteCount", JSONValue.string("04096")), ("bindingRevision", .integer(1)), ("deviceProfile", .string("unregistered")), ("name", .string("fixture.hap\n")), ("path", .string("/private/secret"))] {
      var fields = metadata; fields[key] = value
      XCTAssertThrowsError(try ArtifactImportIntent(fields))
    }
    let begin = try await begin(); let full = try await append(begin, data: hap); let committed = try await commit(full)
    var fields = try object(committed.value); var receipt = try object(fields["receipt"]!)
    receipt["owner"] = .object(["kind": .string("job"), "id": .string(begin.id)]); fields["receipt"] = .object(receipt)
    XCTAssertThrowsError(try ArtifactImportProjection(.object(fields)))
    fields = try object(begin.value); fields["state"] = .string("committing")
    XCTAssertThrowsError(try ArtifactImportProjection(.object(fields)))
  }
}
