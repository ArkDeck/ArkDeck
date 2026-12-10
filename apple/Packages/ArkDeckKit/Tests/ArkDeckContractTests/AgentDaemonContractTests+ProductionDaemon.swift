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

extension AgentDaemonContractTests {
  /// The two blockers the production Rockchip composition can publish with no
  /// HDC configured. Which one answers depends on whether the native ArkForge
  /// lane environment is complete: the resolver refuses first when it is not;
  /// otherwise the per-action host names its missing descriptor-bound HDC.
  /// Both prove the route is installed and fails closed.
  static let unconfiguredRockchipBlockers = [
    "ArkForge native RockUSB identity is unavailable",
    "the per-action RockUSB host requires descriptor-bound HDC and a product state directory",
  ]

  struct DaemonOperation {
    let availability: String
    let reasons: [String]
    let reasonCodes: [String]
    let reasonOrigins: [String]
  }

  func listOperations(socketPath: String) throws -> [String: DaemonOperation] {
    let client = AgentClient(socketPath: socketPath)
    guard case .array(let operations) = try client.request(method: "operation.list") else {
      return [:]
    }
    return operations.reduce(into: [:]) { table, item in
      guard case .object(let fields) = item,
        case .string(let reference)? = fields["reference"],
        case .string(let availability)? = fields["availability"],
        case .array(let reasons)? = fields["reasons"],
        case .array(let reasonCodes)? = fields["reasonCodes"],
        case .array(let reasonOrigins)? = fields["reasonOrigins"]
      else { return }
      table[reference] = DaemonOperation(
        availability: availability,
        reasons: reasons.compactMap { reason in
          guard case .string(let text) = reason else { return nil }
          return text
        },
        reasonCodes: reasonCodes.compactMap { code in
          guard case .string(let text) = code else { return nil }
          return text
        },
        reasonOrigins: reasonOrigins.compactMap { origin in
          guard case .string(let text) = origin else { return nil }
          return text
        })
    }
  }

  /// The daemon refuses to start unless its state directory is private:
  /// `RuntimeSessionStorageStore.validateOwnedDirectory` requires
  /// `st_mode & 0o077 == 0` of its owner root, and that refusal reaches a test
  /// as a bare `connect failed: errno 2`, because the control socket is never
  /// bound. Every daemon store creates its own directories with an explicit
  /// 0o700, so a test that lets the daemon materialize the state directory is
  /// safe; a test that materializes it first must ask for 0o700 itself. An
  /// implicit `withIntermediateDirectories` create takes the ambient umask
  /// instead, which under the default 022 lands at 0755, and the daemon's own
  /// 0o700 creates do not repair a directory that already exists.
  func makePrivateDaemonStateDirectory(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
  }

  /// Spawns the real daemon with a *declared* environment. `Process` inherits
  /// the caller's environment, and the composition root branches on
  /// ARKDECK_* keys to decide which dispatcher, host and provider it builds -
  /// so a daemon spawned bare answers according to whatever the developer
  /// happened to export, and the test states none of it. Every ARKDECK_ key
  /// is stripped; a case that needs one puts it back by name. The child also
  /// receives a private Foundation home under its explicit test state root:
  /// real daemon tests run in parallel, and their Application Support or
  /// UserDefaults state must not share the ambient runner account.
  func launchProductionDaemon(
    binary: URL, stateDirectory: URL, hdcPath: String? = nil,
    extraEnvironment: [String: String] = [:]
  ) throws -> Process {
    let process = Process()
    process.executableURL = binary
    process.arguments = ["--state-dir", stateDirectory.path]
    var environment = ProcessInfo.processInfo.environment.filter {
      !$0.key.hasPrefix("ARKDECK_")
    }
    let processHome =
      stateDirectory
      .appending(path: "process-home", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: processHome, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    environment["HOME"] = processHome.path
    environment["CFFIXED_USER_HOME"] = processHome.path
    if let hdcPath { environment["ARKDECK_HDC_PATH"] = hdcPath }
    environment.merge(extraEnvironment) { _, configured in configured }
    process.environment = environment
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()

    let socketURL = stateDirectory.appending(path: "agentd.sock")
    let deadline = Date().addingTimeInterval(20)
    while !FileManager.default.fileExists(atPath: socketURL.path) {
      guard Date() < deadline, process.isRunning else { break }
      usleep(50_000)
    }
    return process
  }

  func stopProductionDaemon(_ process: Process) {
    if process.isRunning { process.terminate() }
    let deadline = Date().addingTimeInterval(10)
    while process.isRunning && Date() < deadline { usleep(50_000) }
  }

  var productsDirectory: URL {
    #if os(macOS)
      for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
        return bundle.bundleURL.deletingLastPathComponent()
      }
    #endif
    return Bundle.main.bundleURL
  }

  func testJobSubmitPinsAnOptionalPlanOnlyDigestBeforeAdmission() async throws {
    let (handler, _) = try makeStack()
    let requestJSON = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-plan-pin-rpc","idempotencyKey":"idem-plan-pin-rpc-01",\
      "target":{"targetId":"TGT-PLAN-PIN-01","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """
    let planned = try await request(
      handler, method: "job.plan", params: ["requestJson": .string(requestJSON)])
    guard case .object(let planFields)? = planned.result,
      case .string(let digest)? = planFields["materializedPlanDigest"]
    else { return XCTFail("plan-only must return the reviewed digest") }

    func requestPinned(to reviewedDigest: String) throws -> String {
      var envelope = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(requestJSON.utf8)) as? [String: Any])
      envelope["reviewedPlanDigest"] = reviewedDigest
      return try XCTUnwrap(
        String(
          data: JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]),
          encoding: .utf8))
    }

    let drifted = try await request(
      handler, method: "job.submit",
      params: [
        "requestJson": .string(
          try requestPinned(to: String(repeating: "0", count: 64)))
      ])
    XCTAssertFalse(drifted.ok)
    XCTAssertEqual(drifted.error?.code, "reviewedPlanMismatch")
    XCTAssertEqual(drifted.error?.details?["phase"], .string("preAdmission"))
    XCTAssertEqual(drifted.error?.details?["newDispatchCount"], .integer(0))

    let submitted = try await request(
      handler, method: "job.submit",
      params: ["requestJson": .string(try requestPinned(to: digest))])
    XCTAssertTrue(submitted.ok)
    guard case .object(let fields)? = submitted.result,
      case .string(let jobID)? = fields["jobId"],
      !jobID.isEmpty
    else { return XCTFail("the matching reviewed digest must admit one job") }
  }

  func testAppXPCAdmitsTypedPlanAndCarriesPinnedSubmitInRequestEnvelope() throws {
    let requestJSON = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-xpc-plan-pin","idempotencyKey":"idem-xpc-plan-pin-01",\
      "target":{"targetId":"TGT-XPC-PLAN-PIN","expectedBindingRevision":7},\
      "operation":{"id":"flash.full-restore","version":1},"inputs":{},\
      "clientContext":{"clientName":"ArkDeckApp.FlashWorkspace"}}
      """
    let plan = try ArkDeckAgentXPC.requestFrame(
      method: "job.plan", params: ["requestJson": .string(requestJSON)])
    XCTAssertEqual(
      AgentXPCEndpoint.admission(of: plan), .direct(method: "job.plan"))

    func requestPinned(to digest: String) throws -> String {
      var envelope = try XCTUnwrap(
        JSONSerialization.jsonObject(with: Data(requestJSON.utf8)) as? [String: Any])
      envelope["reviewedPlanDigest"] = digest
      return try XCTUnwrap(
        String(
          data: JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]),
          encoding: .utf8))
    }

    let digest = String(repeating: "a", count: 64)
    let submit = try ArkDeckAgentXPC.requestFrame(
      method: "job.submit",
      params: ["requestJson": .string(try requestPinned(to: digest))])
    guard case .appSubmit(_, .flash)? = AgentXPCEndpoint.admission(of: submit) else {
      return XCTFail("the typed Flash submit must carry its reviewed digest through XPC")
    }
    for invalid in ["", String(repeating: "A", count: 64), String(repeating: "0", count: 63)] {
      let frame = try ArkDeckAgentXPC.requestFrame(
        method: "job.submit",
        params: ["requestJson": .string(try requestPinned(to: invalid))])
      XCTAssertNil(AgentXPCEndpoint.admission(of: frame), "malformed request fields are rejected before forwarding")
    }
  }

  /// `job.cancel` used to answer every failure with `notFound: unknown job`.
  /// Cancelling persists a decision, so it can fail long after the job was
  /// found — and claiming the job does not exist, while its steps may still be
  /// running, is the worst available answer: the caller cannot tell which gate
  /// refused and has no reason to retry. `job.reconcile` was corrected for
  /// exactly this; `job.cancel` was not.
  func testCancelReportsARefusalRatherThanClaimingTheJobIsMissing() async throws {
    let (handler, _) = try makeStack()
    let submitJSON = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-cancel-map","idempotencyKey":"idem-cancel-map-01",\
      "target":{"targetId":"TGT-CANCEL-01","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """
    let submitted = try await request(
      handler, method: "job.submit", params: ["requestJson": .string(submitJSON)])
    guard case .object(let submitFields)? = submitted.result,
      case .string(let jobID)? = submitFields["jobId"]
    else {
      return XCTFail("submit must return a job id")
    }

    // The correct half must not regress: a genuinely absent job is notFound.
    let absent = try await request(
      handler, method: "job.cancel", params: ["jobId": .string("JOB-DOES-NOT-EXIST")])
    XCTAssertFalse(absent.ok)
    XCTAssertEqual(absent.error?.code, "notFound")

    // The job exists, but its durable record can no longer be written: the
    // atomic record write needs to create a temporary file in the job's own
    // directory. This is a real failure of the persistence `requestCancel`
    // performs, not a stubbed error.
    let jobDirectory =
      stateDirectory
      .appending(path: "engine", directoryHint: .isDirectory)
      .appending(path: "jobs", directoryHint: .isDirectory)
      .appending(path: jobID, directoryHint: .isDirectory)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: jobDirectory.path)
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: jobDirectory.path)
    }

    let refused = try await request(
      handler, method: "job.cancel", params: ["jobId": .string(jobID)])
    XCTAssertFalse(refused.ok)
    // The property under test is that the job is not reported as missing. The
    // exact code follows the failure kind, matching `job.reconcile`: an engine
    // gate refusal is `rejected`, and a persistence failure like this one —
    // which surfaces as a Foundation file error, not a `RuntimeJobEngineError`
    // — is `internalError`. Either is actionable; `notFound` is not.
    XCTAssertNotEqual(
      refused.error?.code, "notFound",
      "a cancel that failed after the job was found must not be reported as a missing job")
    XCTAssertEqual(refused.error?.code, "internalError")
    XCTAssertTrue(
      (refused.error?.message ?? "").isEmpty == false,
      "the refusal must name the failure so the caller can see which gate refused")
  }

  /// The other half of the same property. A job whose outcome is known and
  /// terminal is released from the engine's in-memory table and served from
  /// SQLite afterwards, so `requestCancel` reading residency as existence made
  /// the answer depend on how long ago the job finished: cancelling it was a
  /// silent no-op while still resident, then `notFound: unknown job` once
  /// released. Two RPCs on one daemon then disagreed about whether the job
  /// existed, and the caller was told its effects never happened.
  func testCancellingAFinishedJobDoesNotClaimItNeverExisted() async throws {
    let (handler, _) = try makeStack()
    let submitJSON = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-cancel-terminal","idempotencyKey":"idem-cancel-terminal-01",\
      "target":{"targetId":"TGT-CANCEL-02","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """
    let submitted = try await request(
      handler, method: "job.submit", params: ["requestJson": .string(submitJSON)])
    guard case .object(let submitFields)? = submitted.result,
      case .string(let jobID)? = submitFields["jobId"]
    else {
      return XCTFail("submit must return a job id")
    }
    let ran = try await request(handler, method: "job.run", params: ["jobId": .string(jobID)])
    guard case .object(let runFields)? = ran.result,
      case .string("succeeded")? = runFields["state"]
    else {
      return XCTFail("the job must reach a terminal state before it can be released")
    }

    // Reading the status is what releases a known-outcome terminal runtime,
    // and the released state is the one this test is about. `jobs` is private,
    // so the release is not asserted directly; the coverage evidence is that
    // this test fails with `notFound` against the engine before the fix.
    _ = try await request(handler, method: "job.status", params: ["jobId": .string(jobID)])

    let cancelled = try await request(
      handler, method: "job.cancel", params: ["jobId": .string(jobID)])
    XCTAssertTrue(
      cancelled.ok,
      "cancelling a finished job is a no-op, and must stay one after it leaves memory")
    XCTAssertNotEqual(
      cancelled.error?.code, "notFound",
      "the job is still in SQLite; reporting it as missing contradicts job.status")

    // And the record still agrees it succeeded: the no-op cancel rewrote
    // nothing.
    let after = try await request(handler, method: "job.status", params: ["jobId": .string(jobID)])
    guard case .object(let afterFields)? = after.result else {
      return XCTFail("status must still answer after the no-op cancel")
    }
    XCTAssertEqual(afterFields["state"], .string("succeeded"))
  }

  /// `job.list-page` answered every unexpected failure with `invalidParams`.
  /// That was right for one case and wrong for the rest: a malformed cursor is
  /// the caller's mistake, but a daemon that cannot read its own history is
  /// not, and telling that caller to fix its parameters sends it to correct a
  /// request that was already correct. The cursor is now checked with the
  /// other parameters, so it stays the caller's error by name rather than by
  /// arriving as a storage failure.
  func testAMalformedCursorIsTheCallersErrorAndSaysSo() async throws {
    let (handler, _) = try makeStack()
    for bad in ["abc", "-1", "", "12x", "9999999999999999999999"] {
      let response = try await request(
        handler, method: "job.list",
        params: ["cursor": .string(bad), "pageSize": .integer(10)])
      XCTAssertFalse(response.ok, "cursor \(bad) must not be accepted")
      XCTAssertEqual(
        response.error?.code, "invalidCursor",
        "a bad cursor is the request's fault, not the store's: \(bad)")
    }

    // A fresh page reaches the store and supplies Runtime-owned cursors.
    let good = try await request(
      handler, method: "job.list",
      params: ["pageSize": .integer(10)])
    XCTAssertTrue(good.ok, "a valid cursor must still be served")
  }

  /// An operator reading `operation.list` could not tell "install something
  /// and this works" from "no installation will ever make this work". Both
  /// arrive as `unavailable` with a short reason, so both get investigated the
  /// same way and the second search is wasted. Every code now states which
  /// side it falls on.
  func testEveryReasonCodeSaysWhoCanChangeTheAnswer() {
    // Installing, registering or repinning something on this host reaches all
    // of these.
    for code: RuntimeAvailabilityReasonCode in [
      .providerToolUnavailable, .toolIdentityDrift, .workspacePresetUnavailable,
      .artifactStoreUnavailable,
    ] {
      XCTAssertEqual(code.origin, .hostConfiguration, code.rawValue)
    }
    // Nothing local reaches these: the shipped build has no implementation, or
    // declines to offer one.
    for code: RuntimeAvailabilityReasonCode in [
      .providerNotRegistered, .operationNotSupported, .workspacePresetNotOffered,
    ] {
      XCTAssertEqual(code.origin, .productBuild, code.rawValue)
    }
    // Stated over the whole vocabulary so a new code cannot default into
    // either side by being forgotten here.
    XCTAssertEqual(
      RuntimeAvailabilityReasonCode.allCases.count, 7,
      "a new reason code must be classified in this test as well as in `origin`")
  }

  /// The two workspace situations that used to share one code. Registering a
  /// project or installing the signing preset is an operator's job; a profile
  /// that ships no symbolizer is not, and no amount of local setup reaches it.
  func testAWorkspacePresetTheBuildDoesNotOfferIsNotAnOperatorsToInstall() {
    XCTAssertEqual(
      RuntimeAvailabilityReasonCode.workspacePresetUnavailable.origin, .hostConfiguration)
    XCTAssertEqual(
      RuntimeAvailabilityReasonCode.workspacePresetNotOffered.origin, .productBuild)
    XCTAssertNotEqual(
      RuntimeAvailabilityReasonCode.workspacePresetUnavailable,
      RuntimeAvailabilityReasonCode.workspacePresetNotOffered,
      "the whole point is that these two are no longer the same answer")
  }

  // MARK: damage is not absence

  /// `notFound` is the one reply a caller cannot act on except by concluding
  /// the thing was never produced. For an Artifact that conclusion is
  /// expensive: the recovery is to re-run the operation that produced it,
  /// which for a device operation is a repeated real effect — in response to
  /// what may be a local disk problem. So only a genuinely missing Artifact
  /// may be `notFound`.
  func testOnlyAMissingArtifactIsReportedAsAbsent() {
    XCTAssertEqual(
      RuntimeControlPlaneHandler.artifactErrorCode(.artifactNotFound("ART-1")), .notFound)

    // A damaged store is unreadable, not empty.
    XCTAssertEqual(
      RuntimeControlPlaneHandler.artifactErrorCode(.indexCorrupted("bad json")),
      .recordUnreadable)
    XCTAssertEqual(
      RuntimeControlPlaneHandler.artifactErrorCode(.ioFailure("EIO")), .internalError)

    // Gates that refused a request about an Artifact that exists.
    for refusal: RuntimeArtifactError in [
      .sensitiveAccessRequiresOptIn("trace"), .exportDestinationRejected("/etc"),
      .quotaExceeded(requestedBytes: 2, remainingBytes: 1),
      .evidenceVerificationFailed("digest"),
    ] {
      XCTAssertEqual(
        RuntimeControlPlaneHandler.artifactErrorCode(refusal), .rejected, "\(refusal)")
    }
    XCTAssertEqual(
      RuntimeControlPlaneHandler.artifactErrorCode(.artifactConflict("ART-1")), .conflict)
  }

  /// The same rule for a debug invocation. `load` throws
  /// `persistenceFailure("invalid invocation document")` for a document it
  /// cannot decode, and reporting that as a missing invocation hides the
  /// damage behind a routine-looking answer.
  func testOnlyAMissingInvocationIsReportedAsAbsent() {
    XCTAssertEqual(
      RuntimeControlPlaneHandler.debugInvocationErrorCode(.invocationNotFound("INV-1")),
      .notFound)
    XCTAssertEqual(
      RuntimeControlPlaneHandler.debugInvocationErrorCode(.persistenceFailure("invalid")),
      .recordUnreadable)
    for refusal: RuntimeDebugInvocationError in [
      .invalidSeedRequest("x"), .invalidCandidate("x"), .invalidProvenance("x"),
      .invocationNotActive("expired"), .invocationExpired, .epochBudgetExhausted,
      .evaluationAlreadyRunning, .predecessorBlocksContinuation("INV-0"),
    ] {
      XCTAssertEqual(
        RuntimeControlPlaneHandler.debugInvocationErrorCode(refusal), .rejected, "\(refusal)")
    }
  }

  func testJobHistorySurvivesDaemonRestart() async throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let client = AgentClient(socketPath: server.socketURL.path)
    let request = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-restart","idempotencyKey":"idem-restart-01",\
      "target":{"targetId":"TGT-RESTART-01","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """
    guard
      case .object(let submitFields) = try client.request(
        method: "job.submit", params: ["requestJson": .string(request)]),
      case .string(let jobID)? = submitFields["jobId"]
    else {
      return XCTFail("submit must return a job id")
    }
    guard
      case .object(let runFields) = try client.request(
        method: "job.run", params: ["jobId": .string(jobID)]),
      case .string(let state)? = runFields["state"]
    else {
      return XCTFail("run must return a status")
    }
    XCTAssertEqual(state, "succeeded")
    server.stop()
    self.server = nil

    // A fresh daemon over the same state directory recovers the history.
    let (freshHandler, freshEngine) = try makeStack()
    let recovered = try await freshEngine.recoverPersistedJobs()
    XCTAssertEqual(recovered.map(\.jobID), [jobID])
    XCTAssertEqual(recovered[0].state, "succeeded")
    let freshServer = try startServer(freshHandler)
    let freshClient = AgentClient(socketPath: freshServer.socketURL.path)
    guard
      case .object(let statusFields) = try freshClient.request(
        method: "job.status", params: ["jobId": .string(jobID)]),
      case .string(let recoveredState)? = statusFields["state"]
    else {
      return XCTFail("status must survive restart")
    }
    XCTAssertEqual(recoveredState, "succeeded")
    XCTAssertEqual(statusFields["executionMode"], .string("execute"))
    XCTAssertEqual(statusFields["sessionId"], .string("session-\(jobID)"))
    XCTAssertEqual(statusFields["actualEffect"], .string("readOnly"))
    XCTAssertNotEqual(statusFields["createdAtUtc"], .null)
    XCTAssertNotEqual(statusFields["startedAtUtc"], .null)
    XCTAssertNotEqual(statusFields["finishedAtUtc"], .null)
  }

  func testUnreadableJobRecordHasDistinctWireErrorFromMissingJob() async throws {
    let jobID: String
    do {
      let (handler, _) = try makeStack()
      let activeServer = try startServer(handler)
      let client = AgentClient(socketPath: activeServer.socketURL.path)
      let request = """
        {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
        "requestId":"req-unreadable-wire","idempotencyKey":"idem-unreadable-wire-01",\
        "target":{"targetId":"TGT-UNREADABLE-01","expectedBindingRevision":7},\
        "operation":{"id":"observe.device","version":1}}
        """
      guard
        case .object(let submitFields) = try client.request(
          method: "job.submit", params: ["requestJson": .string(request)]),
        case .string(let acceptedJobID)? = submitFields["jobId"]
      else {
        return XCTFail("submit must return a job id")
      }
      jobID = acceptedJobID
      _ = try client.request(method: "job.run", params: ["jobId": .string(jobID)])
      activeServer.stop()
      self.server = nil
    }
    try RuntimeJobSQLiteTestSupport.replaceInitialRecord(
      stateDirectory: stateDirectory.appending(path: "engine", directoryHint: .isDirectory),
      jobID: jobID, data: Data("not-json".utf8))

    let (freshHandler, _) = try makeStack()
    let freshServer = try startServer(freshHandler)
    let client = AgentClient(socketPath: freshServer.socketURL.path)
    for (method, params) in [
      ("job.status", ["jobId": JSONValue.string(jobID)]),
      ("job.list", nil),
      ("job.list", ["pageSize": JSONValue.integer(100)]),
    ] as [(String, [String: JSONValue]?)] {
      do {
        _ = try client.request(method: method, params: params)
        XCTFail("\(method) must fail loudly on a corrupt Runtime job record")
      } catch AgentClientError.daemonError(let code, let message) {
        XCTAssertEqual(code, AgentDaemonErrorCode.recordUnreadable.rawValue)
        XCTAssertFalse(message.isEmpty)
      }
    }

    do {
      _ = try client.request(
        method: "job.status", params: ["jobId": .string("job-that-never-existed")])
      XCTFail("a genuinely missing job must remain notFound")
    } catch AgentClientError.daemonError(let code, _) {
      XCTAssertEqual(code, AgentDaemonErrorCode.notFound.rawValue)
    }
  }

  func testGracefulDrainCompletesInFlightJobBeforeReleasingTheDaemonLock() async throws {
    let dispatcher = GatedDispatcher()
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-07-29T00:00:00Z" })
    let (handler, _) = try makeStack(
      artifactStore: artifactStore, dispatcher: dispatcher)
    let server = try startServer(handler)
    let client = AgentClient(socketPath: server.socketURL.path)
    let request = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-drain","idempotencyKey":"idem-drain-01",\
      "target":{"targetId":"TGT-DRAIN-01","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """
    guard
      case .object(let submitFields) = try client.request(
        method: "job.submit", params: ["requestJson": .string(request)]),
      case .string(let jobID)? = submitFields["jobId"]
    else {
      return XCTFail("submit must return a job id")
    }

    let waitingClient = Task.detached { () -> JSONValue? in
      try? client.request(method: "job.run", params: ["jobId": .string(jobID)])
    }
    // Anti-hang bound, not a contract bound. What this buys is not elapsed
    // time but a known position: the request is now in flight and parked
    // inside the dispatcher, and it stays parked until this test releases it,
    // so the drain below cannot race the job to completion.
    let arrived = await waitForSemaphore(
      dispatcher.dispatchArrived, timeout: daemonRendezvousTimeout)
    XCTAssertEqual(
      arrived, .success,
      "the daemon must observe the in-flight Runtime request before draining")

    // Drain from another thread so the fixture can observe that it blocks.
    let drainReturned = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      server.drainAndStop(deadline: daemonRendezvousTimeout)
      drainReturned.signal()
    }
    // Deliberately short, and deliberately not the anti-hang bound: this is
    // the invariant. The job cannot reach its terminal state while it is
    // parked, so a drain that has already returned here released the daemon
    // lock with an accepted request still in flight. Host load only delays
    // the drain further, so it can only reinforce this assertion — which is
    // why the load that broke the old wall-clock budget cannot break this one.
    let drainedEarly = await waitForSemaphore(drainReturned, timeout: 0.1)
    XCTAssertEqual(
      drainedEarly, .timedOut,
      "the daemon released its lock while the accepted request was still in flight")

    // Release the parked work: from here the drain must return on its own,
    // and it returns because the request drained, not because a clock expired.
    dispatcher.release()
    let drained = await waitForSemaphore(drainReturned, timeout: daemonRendezvousTimeout)
    XCTAssertEqual(
      drained, .success,
      "the drain must return once the in-flight request has crossed its durable boundaries")
    self.server = nil
    guard case .object(let result)? = await waitingClient.value,
      case .string(let state)? = result["state"]
    else {
      return XCTFail("the waiting client must receive the completed Runtime status")
    }
    XCTAssertEqual(state, "succeeded")
    XCTAssertFalse(FileManager.default.fileExists(atPath: server.socketURL.path))

    // The accepted request must drain through the durable state layers before
    // the daemon releases its lock: its journal is replayable and its
    // published evidence remains addressable after the client socket closes.
    let journalURL =
      stateDirectory
      .appending(path: "engine/jobs/\(jobID)/journal.jsonl")
    let journal = try DurableJournalRecovery.inspect(url: journalURL)
    XCTAssertFalse(journal.hasTornTail)
    XCTAssertTrue(journal.outstandingIntents.isEmpty)
    let artifacts = try await artifactStore.list(jobID: jobID)
    XCTAssertFalse(artifacts.isEmpty)

    let (_, reopened) = try makeStack()
    let recovered = try await reopened.recoverPersistedJobs()
    XCTAssertEqual(recovered.map(\.jobID), [jobID])
    XCTAssertEqual(recovered.map(\.state), ["succeeded"])
  }

  /// Artifact identity is ID-only by construction. Export accepts only a
  /// destination directory; no caller path can substitute the stored source.
  /// A store-less composition
  /// refuses rather than answering with an empty list (which would read as
  /// "this job produced nothing").
  /// What the workspace reads must be what the runtime writes (TASK-IDC-002).
  ///
  /// Measured on hardware: every Device capture succeeded as a Runtime Job,
  /// published `screenshot.png`, and still showed "capture failed" in the
  /// workspace. Two independent mistakes on the same never-exercised path -
  /// `artifact.list` answers with a bare array and was read as an object, and
  /// every `artifact.read` chunk is scoped to its job and was sent without
  /// one. Either alone is fatal, and no test noticed because both sides were
  /// only ever tested against themselves.
  ///
  /// So this drives the workspace's own reader with the daemon's own reply.
  func testTheWorkspaceReadsTheArtifactIndexTheRuntimeActuallyWrites() async throws {
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-08-26T00:00:00Z" })
    let (handler, engine) = try makeStack(artifactStore: artifactStore)
    let accepted = try await engine.submit(Data("""
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",
       "requestId":"req-device-index","idempotencyKey":"idem-device-index",
       "target":{"targetId":"TGT-001","expectedBindingRevision":7},
       "operation":{"id":"observe.device","version":1}}
      """.utf8))
    let jobID = accepted.jobID
    let png =
      Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data(repeating: 7, count: 24)
    let published = try await artifactStore.publish(
      RuntimeArtifactPublicationRequest(
        jobID: jobID, sessionID: "session-device-index-001",
        stepID: "receive-screenshot", name: "screenshot.png",
        mediaType: "image/png",
        privacy: .standard, retentionClass: .pinnedUntilVerified,
        sourceOperation: "capture.diagnostics", providerID: "host",
        bindingSnapshot: ArtifactBindingSnapshot(
          targetID: "TGT-001", bindingRevision: 7,
          stableIdentitySHA256: String(repeating: "a", count: 64)),
        contents: png))

    // `handleLine` returns the bytes that go on the wire, so the reader is
    // driven by the daemon's actual reply rather than by a fixture written to
    // match whatever the reader already expected.
    let listed = await handler.handleLine(
      Data(
        """
        {"protocolVersion":"1.0.0","contractIdentity":"\(ArkDeckControlProtocol.contractIdentity)","id":"a","method":"artifact.list",\
        "params":{"owner":{"kind":"job","id":"\(jobID)"}}}
        """.utf8))

    let entries = try DeviceArtifactIndex.entries(
      inEnvelope: listed, label: "Device artifacts")
    let screenshot = try XCTUnwrap(
      DeviceArtifactIndex.screenshot(in: entries),
      "the workspace must find the screenshot the runtime published")
    XCTAssertEqual(screenshot.artifactID, published.artifactID)
    XCTAssertEqual(screenshot.byteCount, png.count)

    // The read is scoped to the job that published it. Asking without one is
    // refused, which is the second half of what made every capture fail.
    let withoutJob = await handler.handleFrame(
      Data(
        """
        {"protocolVersion":"1.0.0","contractIdentity":"\(ArkDeckControlProtocol.contractIdentity)","id":"b","method":"artifact.read",\
        "params":{"artifactId":"\(screenshot.artifactID)","offset":0,"maxBytes":1048576,\
        "allowSensitive":true}}
        """.utf8))
    XCTAssertFalse(
      withoutJob.ok,
      "an artifact read without its tagged owner is refused, so the workspace must send one")

    let read = await handler.handleFrame(
      Data(
        """
        {"protocolVersion":"1.0.0","contractIdentity":"\(ArkDeckControlProtocol.contractIdentity)","id":"c","method":"artifact.read",\
        "params":{"owner":{"kind":"job","id":"\(jobID)"},\
        "artifactId":"\(screenshot.artifactID)","offset":0,"maxBytes":1048576,\
        "allowSensitive":true}}
        """.utf8))
    XCTAssertTrue(read.ok, read.error?.message ?? "-")
  }

  func testArtifactMethodsAreIDOnlyAndFailClosedWithoutAStore() async throws {
    let (handler, _) = try makeStack(includeDefaultArtifactStore: false)
    for method in ["artifact.import.begin", "artifact.import.append", "artifact.import.commit",
                   "artifact.list", "artifact.inspect", "artifact.read", "artifact.export"] {
      let response = try await request(handler, method: method, params: [
        "owner": .object(["kind": .string("job"), "id": .string("job-1")]),
        "artifactId": .string("ART-1"),
      ])
      XCTAssertFalse(response.ok, method)
      XCTAssertEqual(response.error?.code, "operationUnavailable", method)
      XCTAssertEqual(response.error?.details?["newDispatchCount"], .integer(0))
    }
    let noOwner = try await request(handler, method: "artifact.list")
    XCTAssertFalse(noOwner.ok)
  }

  func testWorkspacePatchImportPublishesBoundedTargetCorrelatedLease() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(path: "targets", directoryHint: .isDirectory))
    let target = try targetStore.adopt(
      stableIdentitySHA256: String(repeating: "a", count: 64),
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-08-15T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-08-15T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)
    let patch = Data(
      """
      diff --git a/entry/src/main/ets/pages/Index.ets b/entry/src/main/ets/pages/Index.ets
      --- a/entry/src/main/ets/pages/Index.ets
      +++ b/entry/src/main/ets/pages/Index.ets
      @@ -1,2 +1 @@
      -console.info('diagnostic')
       keep()
      """.utf8)
    let digest = SHA256.hash(data: patch)
      .map { String(format: "%02x", $0) }.joined()

    let begin = try await request(
      handler,
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("workspace-patch"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string(target.targetID),
        "name": .string("remove-diagnostic.patch"),
        "byteCount": .string(String(patch.count)),
        "sha256": .string(digest),
      ])
    XCTAssertTrue(begin.ok, begin.error?.message ?? "-")
    guard case .object(let beginFields)? = begin.result,
      case .string(let uploadID)? = beginFields["importId"]
    else {
      return XCTFail("begin must return an upload identity")
    }
    let append = try await request(
      handler,
      method: "artifact.import.append",
      params: importAppendParams(id: uploadID, offset: 0, bytes: patch))
    XCTAssertTrue(append.ok, append.error?.message ?? "-")

    let commit = try await request(
      handler,
      method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    XCTAssertTrue(commit.ok, commit.error?.message ?? "-")
    guard case .object(let projection)? = commit.result,
      case .object(let fields)? = projection["receipt"],
      case .string(let jobID)? = fields["importId"],
      case .string(let artifactID)? = fields["artifactId"],
      case .string(let lease)? = fields["lease"],
      case .object(let validation)? = fields["validation"],
      case .array(let touchedFiles)? = validation["touchedFiles"]
    else {
      return XCTFail("commit must return the immutable patch identity")
    }
    XCTAssertEqual(fields["artifactDigest"], .string(digest))
    XCTAssertEqual(fields["targetId"], .string(target.targetID))
    XCTAssertEqual(touchedFiles, [.string("entry/src/main/ets/pages/Index.ets")])
    XCTAssertEqual(lease, "lease-v1:\(jobID):\(artifactID)")
    XCTAssertFalse(lease.contains(stateDirectory.path))

    let metadata = try await artifactStore.inspect(jobID: jobID, artifactID: artifactID)
    XCTAssertEqual(metadata.mediaType, "text/x-diff")
    XCTAssertEqual(metadata.sourceOperation, "artifact.import-workspace-patch")
    XCTAssertEqual(metadata.bindingSnapshot.targetID, target.targetID)
    XCTAssertNil(metadata.bindingSnapshot.bindingRevision)
    XCTAssertNil(metadata.bindingSnapshot.stableIdentitySHA256)
    let resolution = try await artifactStore.resolveLease(lease)
    XCTAssertEqual(resolution.sha256, digest)
    XCTAssertEqual(try Data(contentsOf: resolution.fileURL), patch)
  }

  func testWorkspacePatchImportRejectsUnknownTargetAndUnsafeDiffWithoutPublication() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(path: "targets", directoryHint: .isDirectory))
    let target = try targetStore.adopt(
      stableIdentitySHA256: String(repeating: "b", count: 64),
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-08-15T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-08-15T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)
    let unsafe = Data(
      """
      diff --git a/entry.bin b/entry.bin
      GIT binary patch
      literal 1
      A
      """.utf8)
    let digest = SHA256.hash(data: unsafe)
      .map { String(format: "%02x", $0) }.joined()

    let unknown = try await request(
      handler,
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("workspace-patch"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string("TGT-unknown"),
        "name": .string("unsafe.patch"),
        "byteCount": .string(String(unsafe.count)),
        "sha256": .string(digest),
      ])
    XCTAssertFalse(unknown.ok)
    XCTAssertEqual(unknown.error?.code, "resourceConflict")

    let begin = try await request(
      handler,
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("workspace-patch"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string(target.targetID),
        "name": .string("unsafe.patch"),
        "byteCount": .string(String(unsafe.count)),
        "sha256": .string(digest),
      ])
    guard case .object(let beginFields)? = begin.result,
      case .string(let uploadID)? = beginFields["importId"]
    else {
      return XCTFail("begin must return an upload identity")
    }
    let append = try await request(
      handler,
      method: "artifact.import.append",
      params: importAppendParams(id: uploadID, offset: 0, bytes: unsafe))
    XCTAssertTrue(append.ok)
    let commit = try await request(
      handler,
      method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    XCTAssertFalse(commit.ok)
    XCTAssertEqual(commit.error?.code, "invalidInput")
    XCTAssertEqual(commit.error?.details?["newDispatchCount"], .integer(0))

    let artifacts = try await artifactStore.list(jobID: uploadID)
    XCTAssertTrue(artifacts.isEmpty)
  }

  func testChunkedHAPImportPublishesATargetBoundIDOnlyLease() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(path: "targets", directoryHint: .isDirectory))
    let stableIdentity = String(repeating: "a", count: 64)
    let target = try targetStore.adopt(
      stableIdentitySHA256: stableIdentity,
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-29T00:00:00Z"
    ).record
    let aliasConnectKey = "150100424a544e4600-post-flash"
    let aliasIdentity = HDCObservationProviderAdapter.stableIdentitySHA256(
      connectKey: aliasConnectKey)
    let alias = try targetStore.adopt(
      stableIdentitySHA256: aliasIdentity,
      connectKey: aliasConnectKey,
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-29T00:01:00Z"
    ).record
    _ = try targetStore.appendAliasResolution(
      RuntimeTargetAliasResolutionDraft(
        aliasTargetID: alias.targetID,
        aliasStableIdentitySHA256: alias.stablePhysicalIdentitySHA256,
        aliasBindingRevision: alias.bindingRevision,
        canonicalTargetID: target.targetID,
        canonicalStableIdentitySHA256: target.stablePhysicalIdentitySHA256,
        canonicalBindingRevision: target.bindingRevision,
        routedHDCIdentitySHA256: aliasIdentity,
        routedUSBTopology: "42",
        establishingFlashJobID: "job-hap-alias-0123456789abcdef",
        establishingFlashPlanDigestSHA256: String(repeating: "f", count: 64),
        confirmedStepIDs: [
          "enter-loader-mode", "flash-partitions", "verify-flash-readback",
          "reboot-device", "wait-for-hdc", "rebind-and-verify-build",
        ],
        coveredUnknownIntents: [],
        establishedAtUTC: "2026-07-29T00:02:00Z"))
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-07-29T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)
    for (name, fill) in [("entry-default-signed.hap", UInt8(0x41)), ("shared.hsp", UInt8(0x42))] {
      let hap = Data([0x50, 0x4b, 0x03, 0x04]) + Data(repeating: fill, count: 700_000)
      let digest = SHA256.hash(data: hap)
        .map { String(format: "%02x", $0) }.joined()

      let begin = try await request(
        handler,
        method: "artifact.import.begin",
        params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("hap"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
          "targetId": .string(target.targetID),
          "name": .string(name),
          "byteCount": .string(String(hap.count)),
          "sha256": .string(digest),
        ])
      XCTAssertTrue(begin.ok, begin.error?.message ?? "-")
      guard case .object(let beginFields)? = begin.result,
        case .string(let uploadID)? = beginFields["importId"]
      else {
        return XCTFail("begin must return an upload identity")
      }

      let boundary = 400_000
      for (offset, bytes) in [
        (0, hap.subdata(in: 0..<boundary)),
        (boundary, hap.subdata(in: boundary..<hap.count)),
      ] {
        let append = try await request(
          handler,
          method: "artifact.import.append",
          params: importAppendParams(id: uploadID, offset: Int64(offset), bytes: bytes))
        XCTAssertTrue(append.ok, append.error?.message ?? "-")
      }

      let commit = try await request(
        handler,
        method: "artifact.import.commit",
        params: ["importId": .string(uploadID), "generation": .string("1")])
      XCTAssertTrue(commit.ok, commit.error?.message ?? "-")
      guard case .object(let projection)? = commit.result,
      case .object(let fields)? = projection["receipt"],
        case .string(let jobID)? = fields["importId"],
        case .string(let artifactID)? = fields["artifactId"],
        case .string(let lease)? = fields["lease"],
        case .string(let returnedDigest)? = fields["artifactDigest"],
        case .string(let returnedTarget)? = fields["targetId"],
        case .string(let returnedRevision)? = fields["bindingRevision"]
      else {
        return XCTFail("commit must return the Artifact identity and lease")
      }
      XCTAssertEqual(returnedDigest, digest)
      XCTAssertEqual(returnedTarget, target.targetID)
      XCTAssertEqual(returnedRevision, String(target.bindingRevision))
      XCTAssertEqual(lease, "lease-v1:\(jobID):\(artifactID)")
      XCTAssertFalse(lease.contains(stateDirectory.path))

      let metadata = try await artifactStore.inspect(
        jobID: jobID, artifactID: artifactID)
      XCTAssertEqual(metadata.bindingSnapshot.targetID, target.targetID)
      XCTAssertEqual(metadata.bindingSnapshot.bindingRevision, target.bindingRevision)
      // The lease binds the HDC provider's proven post-Flash route, not the
      // canonical target's historical connect key or store identity.
      XCTAssertEqual(
        metadata.bindingSnapshot.stableIdentitySHA256,
        aliasIdentity)
      XCTAssertNotEqual(
        metadata.bindingSnapshot.stableIdentitySHA256, stableIdentity,
        "the store identity must not leak into an HDC-consumed lease")
      XCTAssertNotEqual(
        metadata.bindingSnapshot.stableIdentitySHA256,
        HDCObservationProviderAdapter.stableIdentitySHA256(connectKey: target.connectKey),
        "the canonical target's historical address must not override a proven alias route")
      XCTAssertEqual(metadata.name, name)
      XCTAssertEqual(
        metadata.mediaType,
        name.hasSuffix(".hsp")
          ? "application/vnd.openharmony.hsp" : "application/vnd.openharmony.hap")
      let resolution = try await artifactStore.resolveLease(lease)
      XCTAssertEqual(resolution.sha256, digest)
      XCTAssertEqual(resolution.byteCount, hap.count)
      XCTAssertEqual(try Data(contentsOf: resolution.fileURL), hap)

      let inspect = try await request(
        handler,
        method: "artifact.inspect",
        params: ["owner": .object(["kind": .string("import"), "id": .string(jobID)]), "artifactId": .string(artifactID)])
      guard case .object(let inspectFields)? = inspect.result else {
        return XCTFail("Artifact inspection must return durable binding metadata")
      }
      XCTAssertEqual(inspectFields["owner"], .object(["kind": .string("import"), "id": .string(jobID)]))
      guard case .object(let binding)? = inspectFields["binding"] else { return XCTFail("missing binding") }
      XCTAssertEqual(binding["targetId"], .string(target.targetID))
      XCTAssertEqual(
        binding["bindingRevision"], .integer(Int64(target.bindingRevision)))
      XCTAssertEqual(
        binding["stableIdentitySha256"],
        .string(aliasIdentity))

      // The import reply has always carried the lease; discovery did not, so an
      // Artifact found through `artifact.list`/`inspect` rather than imported in
      // this session could not be passed to any `artifactLease` input without
      // the caller reconstructing the grammar itself. Both projections now
      // answer the same way, and the answer is the one `resolveLease` accepts.
      XCTAssertEqual(inspectFields["lease"], .string(lease))

      let listed = try await request(
        handler, method: "artifact.list", params: ["owner": .object(["kind": .string("import"), "id": .string(jobID)])])
      guard case .object(let page)? = listed.result,
        case .array(let rows)? = page["items"],
        case .object(let row)? = rows.first(where: { value in
          guard case .object(let fields) = value else { return false }
          return fields["artifactId"] == .string(artifactID)
        })
      else {
        return XCTFail("artifact.list must project the imported Artifact")
      }
      XCTAssertEqual(row["lease"], .string(lease))
      // Discovery must not hand out a reference the store would refuse; a lease
      // taken straight from the listing has to resolve to the same bytes.
      let listedResolution = try await artifactStore.resolveLease(
        { if case .string(let value)? = row["lease"] { return value } else { return "" } }())
      XCTAssertEqual(listedResolution.sha256, digest)
    }
  }

  func testHAPImportRejectsUnknownTargetAndInvalidContainerWithoutPublication() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(path: "targets", directoryHint: .isDirectory))
    let target = try targetStore.adopt(
      stableIdentitySHA256: String(repeating: "b", count: 64),
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-29T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-07-29T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)
    let bytes = Data("not-a-hap".utf8)
    let digest = SHA256.hash(data: bytes)
      .map { String(format: "%02x", $0) }.joined()

    let unknown = try await request(
      handler,
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("hap"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string("TGT-unknown"),
        "name": .string("bad.hap"),
        "byteCount": .string(String(bytes.count)),
        "sha256": .string(digest),
      ])
    XCTAssertFalse(unknown.ok)
    XCTAssertEqual(unknown.error?.code, "resourceConflict")

    let begin = try await request(
      handler,
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("hap"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string(target.targetID),
        "name": .string("bad.hap"),
        "byteCount": .string(String(bytes.count)),
        "sha256": .string(digest),
      ])
    guard case .object(let beginFields)? = begin.result,
      case .string(let uploadID)? = beginFields["importId"]
    else {
      return XCTFail("begin must return an upload identity")
    }
    let append = try await request(
      handler,
      method: "artifact.import.append",
      params: importAppendParams(id: uploadID, offset: 0, bytes: bytes))
    XCTAssertTrue(append.ok)
    let commit = try await request(
      handler,
      method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    XCTAssertFalse(commit.ok)
    XCTAssertEqual(commit.error?.code, "invalidInput")
    XCTAssertTrue((commit.error?.message ?? "").contains("ZIP-based"))

    let artifacts = try await artifactStore.list(jobID: uploadID)
    XCTAssertTrue(artifacts.isEmpty)
  }

  /// The production policy recognises no build in advance.
  ///
  /// It used to hold one candidate per published archive, matched by digest
  /// *before the file was read*. A firmware daily published after the last
  /// release therefore could not be imported at all — measured on 2026-08-05
  /// with `7.0.0.37`, which fitted the board with no structural violation and
  /// was refused by nineteen hash mismatches against a build eight days older.
  ///
  /// What replaced it is not "no checking": the archive is decompressed,
  /// hashed, its partition table parsed and its runtime version read, and it
  /// must fit the board. That work happens on commit, against the bytes, which
  /// is why nothing is pinned here.
  func testProductionFlashImportPolicyRecognisesNoBuildInAdvance() throws {
    let candidates = FlashBundleImportPolicy.production.candidates
    XCTAssertEqual(candidates.count, 1)
    XCTAssertNil(candidates[0].expectedByteCount)
    XCTAssertNil(candidates[0].expectedSHA256)

    // Any well-formed declaration is admissible, including the two builds that
    // used to be the only ones, and including one nobody has seen.
    for profile in [RockchipFlashProfile.dayu200] {
      XCTAssertNotNil(
        FlashBundleImportPolicy.production.candidate(
          byteCount: Int(profile.archiveSizeBytes), sha256: profile.archiveSHA256))
    }
    XCTAssertNotNil(
      FlashBundleImportPolicy.production.candidate(
        byteCount: 730_766_386,
        sha256: "8aad39a0c35c4513b28cbbf21e0c863f9670ed93c7602a59d1b44fdd0bf1da7a"))

    // And the judgement really is deferred to reading: a file that is not an
    // images archive is refused by the candidate's own validation.
    try FileManager.default.createDirectory(
      at: stateDirectory, withIntermediateDirectories: true)
    let notAnArchive = stateDirectory.appending(path: "not-an-archive.tar.gz")
    try Data(repeating: 0x41, count: 4_096).write(to: notAnArchive)
    XCTAssertThrowsError(try candidates[0].validate(notAnArchive))
  }

  func testChunkedFlashBundleImportPublishesCanonicalLease() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path:
          "targets-flash", directoryHint: .isDirectory))
    let stableIdentity = String(repeating: "e", count: 64)
    let target = try targetStore.adopt(
      stableIdentitySHA256: stableIdentity,
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-30T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(
        path:
          "artifacts-flash", directoryHint: .isDirectory),
      nowUTC: { "2026-07-30T00:00:00Z" })
    let bytes = Data("fixture-flash-bundle".utf8)
    let digest =
      SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let policy = FlashBundleImportPolicy(
      expectedByteCount: bytes.count,
      expectedSHA256: digest
    ) { url in
      guard try Data(contentsOf: url) == bytes else {
        throw FlashBundleArtifactImportError.invalidBundle("fixture bytes")
      }
      return FlashBundleImportValidation(
        byteCount: bytes.count, sha256: digest)
    }
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore,
      flashBundleImportPolicy: policy)

    let begin = try await request(
      handler, method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("flash-bundle"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .string("dayu200"),
        "targetId": .string(target.targetID),
        "name": .string(
          "images.tar.gz"),
        "byteCount": .string(String(bytes.count)),
        "sha256": .string(digest),
      ])
    XCTAssertTrue(begin.ok, begin.error?.message ?? "-")
    guard case .object(let beginFields)? = begin.result,
      case .string(let uploadID)? = beginFields["importId"],
      case .string(let maximumChunk)? = beginFields["maximumChunkBytes"]
    else {
      return XCTFail("flash begin must return a bounded upload identity")
    }
    XCTAssertEqual(
      maximumChunk,
      String(ArtifactImportIntent.maximumChunkBytes))

    let wrongOffset = try await request(
      handler, method: "artifact.import.append",
      params: importAppendParams(id: uploadID, offset: 1, bytes: bytes.prefix(4)))
    XCTAssertFalse(wrongOffset.ok)
    XCTAssertEqual(wrongOffset.error?.code, "resourceConflict")

    let split = 7
    for (offset, chunk) in [
      (0, bytes.subdata(in: 0..<split)),
      (split, bytes.subdata(in: split..<bytes.count)),
    ] {
      let appended = try await request(
        handler, method: "artifact.import.append",
        params: importAppendParams(id: uploadID, offset: Int64(offset), bytes: chunk))
      XCTAssertTrue(appended.ok, appended.error?.message ?? "-")
    }
    let commit = try await request(
      handler, method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    XCTAssertTrue(commit.ok, commit.error?.message ?? "-")
    guard case .object(let projection)? = commit.result,
      case .object(let fields)? = projection["receipt"],
      case .string(let jobID)? = fields["importId"],
      case .string(let artifactID)? = fields["artifactId"],
      case .string(let lease)? = fields["lease"]
    else {
      return XCTFail("flash commit must return an ID-only Artifact lease")
    }
    XCTAssertEqual(fields["artifactDigest"], .string(digest))
    XCTAssertEqual(fields["byteCount"], .string(String(bytes.count)))
    XCTAssertEqual(fields["targetId"], .string(target.targetID))
    XCTAssertEqual(
      fields["bindingRevision"], .string(String(target.bindingRevision)))
    XCTAssertFalse(lease.contains(stateDirectory.path))
    let metadata = try await artifactStore.inspect(
      jobID: jobID, artifactID: artifactID)
    XCTAssertEqual(
      metadata.name, "images.tar.gz",
      "caller filenames must neither gate import nor control the artifact namespace")
    XCTAssertEqual(metadata.mediaType, "application/gzip")
    XCTAssertEqual(metadata.bindingSnapshot.targetID, target.targetID)
    XCTAssertEqual(metadata.bindingSnapshot.bindingRevision, target.bindingRevision)
    XCTAssertEqual(metadata.bindingSnapshot.stableIdentitySHA256, stableIdentity)
    let resolved = try await artifactStore.resolveLease(lease)
    XCTAssertEqual(try Data(contentsOf: resolved.fileURL), bytes)
  }

  /// Where the judgement moved to.
  ///
  /// A declaration used to be matched against the archives the product
  /// enumerated, so an unrecognised build was refused before a byte was
  /// uploaded. Now a *malformed* declaration is still refused there — it can
  /// be judged without reading anything — while a well-formed one for a build
  /// nobody has seen is accepted and judged on commit, against its bytes.
  func testProductionFlashBundleImportRejectsMalformedFactsButNotUnknownBuilds()
    async throws
  {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path:
          "targets-flash-negative", directoryHint: .isDirectory))
    let target = try targetStore.adopt(
      stableIdentitySHA256: String(repeating: "f", count: 64),
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-30T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(
        path:
          "artifacts-flash-negative", directoryHint: .isDirectory),
      nowUTC: { "2026-07-30T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)

    func begin(byteCount: Int64, sha256: String, name: String = "images.tar.gz") async throws
      -> AgentWireProtocol.Response
    {
      try await request(
        handler, method: "artifact.import.begin",
        params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("flash-bundle"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .string("dayu200"),
          "targetId": .string(target.targetID),
          "name": .string(name),
          "byteCount": .string(String(byteCount)),
          "sha256": .string(sha256),
        ])
    }
    let digest = String(repeating: "0", count: 64)

    // Refused before the upload, on facts alone.
    for malformed in [Int64(0), Int64(-1)] {
      let response = try await begin(byteCount: malformed, sha256: digest)
      XCTAssertFalse(response.ok, "byteCount \(malformed)")
      XCTAssertEqual(response.error?.code, "invalidInput")
    }
    let oversized = try await begin(byteCount: 64 * 1_024 * 1_024 * 1_024, sha256: digest)
    XCTAssertFalse(oversized.ok)
    XCTAssertEqual(oversized.error?.code, "invalidInput")

    let malformedDigest = try await begin(byteCount: 730_766_386, sha256: "not-a-digest")
    XCTAssertFalse(malformedDigest.ok)
    XCTAssertEqual(malformedDigest.error?.code, "invalidInput")

    // A build the product has never seen is not malformed. It is admitted to
    // upload and judged when its bytes arrive — the 7.0.0.37 daily's own
    // declared facts, which no published profile enumerates.
    let unknownBuild = try await begin(
      byteCount: 730_766_386,
      sha256: "8aad39a0c35c4513b28cbbf21e0c863f9670ed93c7602a59d1b44fdd0bf1da7a")
    XCTAssertTrue(unknownBuild.ok, unknownBuild.error?.message ?? "-")

    let nameless = try await request(
      handler, method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("flash-bundle"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .string("dayu200"),
        "targetId": .string(target.targetID),
        "byteCount": .string("730766386"),
        "sha256": .string(
          "8aad39a0c35c4513b28cbbf21e0c863f9670ed93c7602a59d1b44fdd0bf1da7a"),
      ])
    XCTAssertTrue(
      !nameless.ok,
      "the current Import intent requires its canonical name")
  }

  func testNativeLibraryImportValidatesELFAndPublishesBoundLease() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path:
          "targets-native", directoryHint: .isDirectory))
    let stableIdentity = String(repeating: "d", count: 64)
    let target = try targetStore.adopt(
      stableIdentitySHA256: stableIdentity,
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-30T00:00:00Z"
    ).record
    let aliasConnectKey = "150100424a544e4600-post-flash-native"
    let aliasIdentity = HDCObservationProviderAdapter.stableIdentitySHA256(
      connectKey: aliasConnectKey)
    let alias = try targetStore.adopt(
      stableIdentitySHA256: aliasIdentity,
      connectKey: aliasConnectKey,
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-30T00:01:00Z"
    ).record
    _ = try targetStore.appendAliasResolution(
      RuntimeTargetAliasResolutionDraft(
        aliasTargetID: alias.targetID,
        aliasStableIdentitySHA256: alias.stablePhysicalIdentitySHA256,
        aliasBindingRevision: alias.bindingRevision,
        canonicalTargetID: target.targetID,
        canonicalStableIdentitySHA256: target.stablePhysicalIdentitySHA256,
        canonicalBindingRevision: target.bindingRevision,
        routedHDCIdentitySHA256: aliasIdentity,
        routedUSBTopology: "43",
        establishingFlashJobID: "job-native-alias-0123456789abcdef",
        establishingFlashPlanDigestSHA256: String(repeating: "e", count: 64),
        confirmedStepIDs: [
          "enter-loader-mode", "flash-partitions", "verify-flash-readback",
          "reboot-device", "wait-for-hdc", "rebind-and-verify-build",
        ],
        coveredUnknownIntents: [],
        establishedAtUTC: "2026-07-30T00:02:00Z"))
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(
        path:
          "artifacts-native", directoryHint: .isDirectory),
      nowUTC: { "2026-07-30T00:00:00Z" })
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore)
    let library = NativeLibraryTestFixture.arm64ELF()
    let digest = NativeLibraryTestFixture.sha256(library)

    let begin = try await request(
      handler, method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("native-library"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string(target.targetID),
        "name": .string("libarkdeck_gj.so"),
        "byteCount": .string(String(library.count)),
        "sha256": .string(digest),
      ])
    XCTAssertTrue(begin.ok, begin.error?.message ?? "-")
    guard case .object(let beginFields)? = begin.result,
      case .string(let uploadID)? = beginFields["importId"]
    else {
      return XCTFail("native begin must return an upload identity")
    }
    let append = try await request(
      handler, method: "artifact.import.append",
      params: importAppendParams(id: uploadID, offset: 0, bytes: library))
    XCTAssertTrue(append.ok, append.error?.message ?? "-")
    let commit = try await request(
      handler, method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    XCTAssertTrue(commit.ok, commit.error?.message ?? "-")
    guard case .object(let projection)? = commit.result,
      case .object(let fields)? = projection["receipt"],
      case .string(let jobID)? = fields["importId"],
      case .string(let artifactID)? = fields["artifactId"],
      case .string(let lease)? = fields["lease"]
    else {
      return XCTFail("native commit must return an ID-only lease")
    }
    guard case .object(let validation)? = fields["validation"] else { return XCTFail("missing validation") }
    XCTAssertEqual(validation["abi"], .string("arm64-v8a"))
    XCTAssertEqual(validation["buildId"], .string(NativeLibraryTestFixture.buildID))
    XCTAssertEqual(fields["artifactDigest"], .string(digest))
    XCTAssertEqual(lease, "lease-v1:\(jobID):\(artifactID)")
    XCTAssertFalse(lease.contains(stateDirectory.path))
    let metadata = try await artifactStore.inspect(
      jobID: jobID, artifactID: artifactID)
    XCTAssertEqual(metadata.mediaType, "application/x-elf")
    XCTAssertEqual(metadata.bindingSnapshot.targetID, target.targetID)
    XCTAssertEqual(metadata.bindingSnapshot.bindingRevision, target.bindingRevision)
    // Consumed by the HDC provider: the lease binds the same proven route as
    // plan materialization, like the HAP import above.
    XCTAssertEqual(
      metadata.bindingSnapshot.stableIdentitySHA256,
      aliasIdentity)

    let invalid = Data(repeating: 0x41, count: 128)
    let invalidDigest = NativeLibraryTestFixture.sha256(invalid)
    let invalidBegin = try await request(
      handler, method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("fixture-" + UUID().uuidString.lowercased()),
        "kind": .string("native-library"),
        "bindingRevision": .string(String(target.bindingRevision)),
        "deviceProfile": .null,
        "targetId": .string(target.targetID),
        "name": .string("libinvalid.so"),
        "byteCount": .string(String(invalid.count)),
        "sha256": .string(invalidDigest),
      ])
    guard case .object(let invalidFields)? = invalidBegin.result,
      case .string(let invalidUploadID)? = invalidFields["importId"]
    else {
      return XCTFail("bounded invalid bytes should reach commit validation")
    }
    _ = try await request(
      handler, method: "artifact.import.append",
      params: importAppendParams(id: invalidUploadID, offset: 0, bytes: invalid))
    let invalidCommit = try await request(
      handler, method: "artifact.import.commit",
      params: ["importId": .string(invalidUploadID), "generation": .string("1")])
    XCTAssertFalse(invalidCommit.ok)
    XCTAssertEqual(invalidCommit.error?.code, "invalidInput")
    XCTAssertEqual(invalidCommit.error?.details?["newDispatchCount"], .integer(0))
  }

  func testWireProtocolCarriesNoArgvSurface() async throws {
    // The strongest injection defense is structural: the entire protocol
    // vocabulary is JSON strings routed to closed methods; assert the
    // daemon rejects a hypothetical raw-command method rather than
    // executing anything.
    let (handler, _) = try makeStack()
    for method in ["shell", "exec", "runHDC", "process.spawn"] {
      let response = await handler.handleFrame(
        Data("{\"protocolVersion\":\"1.0.0\",\"contractIdentity\":\"\(ArkDeckControlProtocol.contractIdentity)\",\"id\":\"x\",\"method\":\"\(method)\"}".utf8))
      XCTAssertFalse(response.ok, method)
      XCTAssertEqual(response.error?.code, "unknownMethod", method)
    }
  }

  func testPrivateSocketRejectsMissingPairingAndOriginDigestMismatch() throws {
    let (handler, _) = try makeStack()
    let directory = URL(filePath: "/private/tmp/xpa-private-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let secret = String(repeating: "a", count: 64)
    let configuration = try AgentFacadeConfiguration(socketURL: directory.appending(path: "s.sock"), secret: secret)
    let privateServer = AgentDaemonServer(stateDirectory: stateDirectory, handler: handler,
      nowUTC: { "2026-09-09T00:00:00Z" }, facade: configuration)
    XCTAssertEqual(try privateServer.start(), .started)
    defer { privateServer.stop() }
    let request = try ArkDeckAgentXPC.requestFrame(method: "health", requestID: "private-health")
    let pairing: JSONValue = .object(["arkdeckPairing": .integer(1), "secret": .string(secret)])
    let origin: JSONValue = .object([
      "arkdeckOrigin": .integer(1), "transport": .string("unixSocket"),
      "foregroundConsole": .bool(false), "peerEUID": .integer(Int64(geteuid())),
      "peerPID": .integer(Int64(getpid())), "frameSHA256": .string(SHA256Hex.string(of: request))])
    let encoder = CanonicalJSONEncoders.canonical()
    let preamble = try encoder.encode(pairing) + Data([10]) + encoder.encode(origin) + Data([10])
    XCTAssertThrowsError(try exchangeRawFrames(socketPath: privateServer.socketURL.path,
      payload: request + Data([10]), pieceBytes: 4096, expectedResponses: 1))
    XCTAssertThrowsError(try exchangeRawFrames(socketPath: privateServer.socketURL.path,
      payload: preamble + request + Data(" \n".utf8), pieceBytes: 4096, expectedResponses: 1))
    let response = try exchangeRawFrames(socketPath: privateServer.socketURL.path,
      payload: preamble + request + Data([10]), pieceBytes: 4096, expectedResponses: 1)
    XCTAssertEqual(response.count, 1)
    let fields = try JSONDecoder().decode([String: JSONValue].self, from: Data(response[0].utf8))
    XCTAssertEqual(fields["ok"], .bool(true))
  }
}
