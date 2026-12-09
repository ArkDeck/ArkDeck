import ArkDeckCore
import ArkDeckOpenHarmony
import ArkDeckRuntime
import ArkDeckStorage
@testable import ArkDeckWorkflows
import Foundation
import XCTest

@testable import ArkDeckCLI

/// Focused verification for macOS backend capabilities ported in Layer 3
/// (`CHG-2026-089` / `TASK-MPS-003`):
/// - private keyboard input validation & redaction (`input.keyboard@1`)
/// - bounded diagnostic session clock observations & live control (`capture.diagnostic-session@1`)
/// - quiescent and retained-risk Job archiving (`job.archive.preview` / `job.archive`)
/// - Normal hardware identity & vendor SN proofs, closed partition readback verification,
///   recommission 1800s budget allocation ledger, and ArkForge handshake refusal mapping.
final class Layer3ConvergenceParityTests: XCTestCase {

  // MARK: - Private keyboard input (TASK-KBI-001)

  func testKeyboardPayloadValidatesRedactsAndLowersClosedActions() throws {
    let secret = "SuperSecretPass123"
    let textJSON = #"{"kind":"text","text":"\#(secret)","allowDeviceClipboard":true}"#
    let payload = try HDCKeyboardInputPayload.decode(Data(textJSON.utf8))
    XCTAssertEqual(payload, .text(secret, allowDeviceClipboard: true))
    XCTAssertFalse(String(describing: payload).contains(secret))
    XCTAssertFalse(String(reflecting: payload).contains(secret))
    XCTAssertEqual(payload.description, "<redacted-keyboard-input>")

    // Text input without explicit device clipboard opt-in fails closed.
    XCTAssertThrowsError(
      try HDCKeyboardInputPayload.decode(
        Data(#"{"kind":"text","text":"abc","allowDeviceClipboard":false}"#.utf8)))

    let keyJSON = #"{"kind":"key","key":"enter"}"#
    let keyPayload = try HDCKeyboardInputPayload.decode(Data(keyJSON.utf8))
    XCTAssertEqual(keyPayload, .key(.enter))

    // Reject control characters, unknown keys, and extra keys.
    XCTAssertThrowsError(
      try HDCKeyboardInputPayload.decode(
        Data(#"{"kind":"text","text":"bad\nline","allowDeviceClipboard":true}"#.utf8)))
    XCTAssertThrowsError(
      try HDCKeyboardInputPayload.decode(Data(#"{"kind":"key","key":"power"}"#.utf8)))
    XCTAssertThrowsError(
      try HDCKeyboardInputPayload.decode(
        Data(#"{"kind":"text","text":"ok","allowDeviceClipboard":true,"extra":1}"#.utf8)))
  }

  // MARK: - Bounded diagnostic sessions (TASK-DSC-001)

  func testDiagnosticClockObservationDetectsDiscontinuityAndUpperBound() throws {
    let aligned = try XCTUnwrap(
      RuntimeDiagnosticClockObservation(
        jobID: "job-diag-1",
        startedAtHostUTC: "2026-10-04T00:00:00.000Z",
        finishedAtHostUTC: "2026-10-04T00:00:00.010Z",
        elapsedNanoseconds: 10_000_000))
    XCTAssertEqual(aligned.status, "unvalidated")
    XCTAssertTrue(aligned.isValid(for: "job-diag-1"))
    XCTAssertFalse(aligned.isValid(for: "job-other"))

    let discontinuity = try XCTUnwrap(
      RuntimeDiagnosticClockObservation(
        jobID: "job-diag-1",
        startedAtHostUTC: "2026-10-04T00:00:00.000Z",
        finishedAtHostUTC: "2026-10-04T00:00:00.010Z",
        elapsedNanoseconds: 15_000_000))
    XCTAssertEqual(discontinuity.status, "hostClockDiscontinuity")
    XCTAssertTrue(discontinuity.isValid(for: "job-diag-1"))

    // Above 120s bound is rejected.
    XCTAssertNil(
      RuntimeDiagnosticClockObservation(
        jobID: "job-diag-1",
        startedAtHostUTC: "2026-10-04T00:00:00.000Z",
        finishedAtHostUTC: "2026-10-04T00:02:00.001Z",
        elapsedNanoseconds: 120_000_000_001))
  }

  func testDiagnosticSessionLiveLifecycleIsIdempotentAndMonotonic() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "arkdeck-l3-diag-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let request = try RuntimeOperationRequest(
      requestID: "req-diag-1",
      idempotencyKey: "idem-diag-1",
      target: DurableTargetReference(targetID: "TGT-DIAG-1", expectedBindingRevision: 2),
      operation: RuntimeOperationReference(id: "capture.diagnostic-session", version: 1),
      inputs: ["durationSeconds": .integer(30), "maximumMarkers": .integer(10)],
      requestedOutputs: [.rawArtifacts])
    var record = RuntimeJobRecord(
      jobID: "job-diag-live-1",
      request: request,
      operationReference: "capture.diagnostic-session@1",
      catalogDigest: RuntimeOperationCatalog.catalogDigest,
      providerID: "openharmony.hdc",
      createdAtUTC: "2026-10-04T00:00:00Z",
      actualEffect: "readOnly",
      materializedPlanDigest: nil,
      materializedStableTargetIdentitySHA256: nil,
      materializedBindingRevision: nil)
    record.state = JobState.running.rawValue

    let registry = RuntimeDiagnosticSessionRegistry()
    let live = try registry.begin(
      record: record,
      jobDirectory: root,
      nowPreciseUTC: { "2026-10-04T00:00:01.000Z" })
    try live.beforeAnchor()
    try live.afterAnchor()

    // Start bounded wait on a background thread so phase transitions to "recording".
    let waitFinished = expectation(description: "waitUntilStop returns after stop()")
    DispatchQueue.global(qos: .userInitiated).async {
      try? live.waitUntilStop(maximumSeconds: 30)
      waitFinished.fulfill()
    }
    var enteredRecording = false
    for _ in 0..<100 {
      if (try? live.statusDocument().phase) == "recording" {
        enteredRecording = true
        break
      }
      Thread.sleep(forTimeInterval: 0.01)
    }
    XCTAssertTrue(enteredRecording)

    // Idempotent mark with identical label succeeds once; conflicting label fails closed.
    try live.mark(id: "m-1", label: "frame drop")
    try live.mark(id: "m-1", label: "frame drop")
    XCTAssertThrowsError(try live.mark(id: "m-1", label: "different"))
    XCTAssertEqual(try live.statusDocument().markers.count, 1)

    try live.stop()
    wait(for: [waitFinished], timeout: 5.0)
    XCTAssertTrue(try live.statusDocument().stopRequested)
    live.closeOwner()
    registry.end(jobID: record.jobID)
    XCTAssertNil(registry.liveSession(for: record.jobID))
  }

  // MARK: - Flash Normal hardware identity & vendor SN (TASK-NLP-001, TASK-VSA-001)

  func testRockchipNormalHardwareIdentityParsesCPUInfoAndDetectsUSBDrift() throws {
    let cpuinfo = Data("processor\t: 0\nHardware\t: Rockchip RK3568\nSerial\t\t: 0123456789abcdef\n".utf8)
    let serialDigest = try RockchipNormalHardwareIdentityObserver.parseHardwareSerial(
      (exitStatus: 0, stdout: cpuinfo, stderr: Data(), truncated: false))
    XCTAssertEqual(serialDigest, SHA256Hex.string(of: Data("0123456789abcdef".utf8)))

    struct StubHDC: RockchipNormalHardwareCommandDispatching {
      let stdout: Data
      func dispatch(arguments: [String], timeoutSeconds: TimeInterval, captureBytes: Int) throws
        -> (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
      {
        (0, stdout, Data(), false)
      }
    }
    final class SequenceUSB: RockchipNormalHardwareUSBProbing, @unchecked Sendable {
      var calls = 0
      let attachments: [RockchipNormalHardwareUSBAttachment]
      init(_ attachments: [RockchipNormalHardwareUSBAttachment]) { self.attachments = attachments }
      func singleHDCNormal(expectedIdentitySHA256: String) throws -> RockchipNormalHardwareUSBAttachment {
        let item = attachments[min(calls, attachments.count - 1)]
        calls += 1
        return item
      }
    }

    let key = "0123456789abcdef"
    let keyDigest = SHA256Hex.string(of: Data(key.utf8))
    let connA = String(repeating: "a", count: 64)
    let connB = String(repeating: "b", count: 64)
    let stableUSB = SequenceUSB([
      RockchipNormalHardwareUSBAttachment(
        serialDigestSHA256: keyDigest, topology: "101", connectorIdentitySHA256: connA),
      RockchipNormalHardwareUSBAttachment(
        serialDigestSHA256: keyDigest, topology: "101", connectorIdentitySHA256: connA),
    ])
    let observed = try RockchipNormalHardwareIdentityObserver.observeNormalHardwareIdentity(
      hdc: StubHDC(stdout: cpuinfo), usb: stableUSB, connectKey: key)
    XCTAssertEqual(observed.normalIdentitySHA256, keyDigest)
    XCTAssertEqual(observed.hardwareSerialSHA256, SHA256Hex.string(of: Data("0123456789abcdef".utf8)))

    let driftedUSB = SequenceUSB([
      RockchipNormalHardwareUSBAttachment(
        serialDigestSHA256: keyDigest, topology: "101", connectorIdentitySHA256: connA),
      RockchipNormalHardwareUSBAttachment(
        serialDigestSHA256: keyDigest, topology: "102", connectorIdentitySHA256: connB),
    ])
    XCTAssertThrowsError(
      try RockchipNormalHardwareIdentityObserver.observeNormalHardwareIdentity(
        hdc: StubHDC(stdout: cpuinfo), usb: driftedUSB, connectKey: key))
  }

  // MARK: - Flash partition verification & recommission ledger (TASK-AFM-002, TASK-EUR-001)

  func testRockchipPartitionVerifierReadsClosedHashAndDetectsMountedWritable() throws {
    let expectedHash = String(repeating: "a", count: 64)
    let roMeta = Data("""
      ARKFORGE_BLOCK_V1
      mmcblk0p5
      179:5
      2048
      4096
      b3:5
      MOUNTS
      1 1 179:5 / /system ro,relatime - ext4 /dev/block/mmcblk0p5 ro
      ARKFORGE_BLOCK_OK
      """.utf8)
    let rwMeta = Data("""
      ARKFORGE_BLOCK_V1
      mmcblk0p5
      179:5
      2048
      4096
      b3:5
      MOUNTS
      1 1 179:5 / /data rw,relatime - ext4 /dev/block/mmcblk0p5 rw
      ARKFORGE_BLOCK_OK
      """.utf8)
    let hashOut = Data("\(expectedHash)  -\nARKFORGE_HASH_OK\n".utf8)

    final class ScriptedHDC: RockchipNormalHardwareCommandDispatching, @unchecked Sendable {
      var outputs: [Data]
      var index = 0
      init(_ outputs: [Data]) { self.outputs = outputs }
      func dispatch(arguments: [String], timeoutSeconds: TimeInterval, captureBytes: Int) throws
        -> (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
      {
        let out = outputs[min(index, outputs.count - 1)]
        index += 1
        return (0, out, Data(), false)
      }
    }

    let range = RockchipPartitionRange(target: "system", rangeStart: 2048 * 512, rangeLength: 1024 * 512)
    let roResult = try RockchipFlashPartitionVerifier.readPartition(
      hdc: ScriptedHDC([roMeta, hashOut, roMeta]),
      connectKey: "board-1",
      effect: range,
      deadline: ContinuousClock.now + .seconds(10))
    XCTAssertEqual(roResult, .full(expectedHash))

    let rwResult = try RockchipFlashPartitionVerifier.readPartition(
      hdc: ScriptedHDC([rwMeta]),
      connectKey: "board-1",
      effect: range,
      deadline: ContinuousClock.now + .seconds(10))
    XCTAssertEqual(rwResult, .mountedWritable)
  }

  func testRockchipRecommissionLedgerEnforces1800sBudgetAndSingleControlledRetry() throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "arkdeck-l3-recommission-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

    let store = RockchipRecommissionAllocationStore(stateDirectory: root)
    let chain = RockchipRecommissionIdentityChain(
      targetId: "TGT-DAYU-1",
      bindingRevision: 1,
      normalIdentitySha256: String(repeating: "1", count: 64),
      hardwareSerialSha256: String(repeating: "2", count: 64),
      loaderSerialSha256: String(repeating: "3", count: 64),
      connectorSha256: String(repeating: "4", count: 64),
      usbTopology: "101",
      providerSha256: String(repeating: "5", count: 64),
      bindingSnapshotSha256: String(repeating: "6", count: 64))

    let t0: UInt64 = 1_760_000_000_000
    let first = RockchipRecommissionAllocation(
      sourceJobId: "job-expired-src",
      sourceSha256: String(repeating: "a", count: 64),
      recoveryJobId: "job-rec-1",
      requestFingerprintSha256: String(repeating: "b", count: 64),
      materializedPlanSha256: String(repeating: "c", count: 64),
      artifactSha256: String(repeating: "d", count: 64),
      uncertainEffectSetSha256: String(repeating: "e", count: 64),
      identityChain: chain,
      reservedAtEpochMs: t0,
      expiresAtEpochMs: t0 + RockchipRecommissionAllocation.independentBudgetMs,
      controlledRetry: nil)
    try store.reserve(first, nowEpochMs: t0)
    let firstSHA = try first.sha256()

    // Duplicate non-retry allocation for the same source job is refused.
    XCTAssertThrowsError(try store.reserve(first, nowEpochMs: t0 + 1_000))

    // Consume within budget succeeds once; second consume fails closed.
    _ = try store.consume(
      recoveryJobID: "job-rec-1", expectedAllocationSHA256: firstSHA, nowEpochMs: t0 + 5_000)
    XCTAssertThrowsError(
      try store.consume(
        recoveryJobID: "job-rec-1", expectedAllocationSHA256: firstSHA, nowEpochMs: t0 + 6_000))

    // One controlled retry is allowed after consumed first attempt with no postflight.
    let retry = RockchipRecommissionAllocation(
      sourceJobId: "job-expired-src",
      sourceSha256: String(repeating: "a", count: 64),
      recoveryJobId: "job-rec-2",
      requestFingerprintSha256: String(repeating: "b", count: 64),
      materializedPlanSha256: String(repeating: "c", count: 64),
      artifactSha256: String(repeating: "d", count: 64),
      uncertainEffectSetSha256: String(repeating: "e", count: 64),
      identityChain: chain,
      reservedAtEpochMs: t0 + 10_000,
      expiresAtEpochMs: t0 + 10_000 + RockchipRecommissionAllocation.independentBudgetMs,
      controlledRetry: RockchipRecommissionControlledRetry(
        failedJobId: "job-rec-1",
        failedSourceSha256: String(repeating: "f", count: 64),
        firstAllocationSha256: firstSHA,
        programSha256: String(repeating: "9", count: 64)))
    try store.reserve(retry, nowEpochMs: t0 + 10_000)

    // Consuming after independent 1800s expiry fails closed.
    let retrySHA = try retry.sha256()
    XCTAssertThrowsError(
      try store.consume(
        recoveryJobID: "job-rec-2",
        expectedAllocationSHA256: retrySHA,
        nowEpochMs: retry.expiresAtEpochMs + 1))
  }

  // MARK: - Restart archive classification (TASK-RAM-001)

  func testRestartClassificationHonorsCompleteRetainedRiskArchiveProof() throws {
    let reviewDigest = String(repeating: "c", count: 64)
    let job: JSONValue = .object([
      "jobId": .string("job-archived-flash-1"),
      "operation": .string("flash.full-restore@1"),
      "targetId": .string("TGT-DAYU-1"),
      "sessionId": .string("session-job-archived-flash-1"),
      "actualEffect": .string("destructive"),
      "state": .string("interrupted"),
      "outcomeUnknown": .bool(true),
      "waitingForHuman": .bool(false),
      "outstandingResidueCount": .integer(0),
      "processProgress": .null,
      "finishedAtUtc": .string("2026-10-05T04:30:00Z"),
      "sessionPublication": .object([
        "state": .string("published"),
        "manifestSha256": .string(String(repeating: "d", count: 64)),
      ]),
    ])
    let preview: JSONValue = .object([
      "jobId": .string("job-archived-flash-1"),
      "operation": .string("flash.full-restore@1"),
      "targetId": .string("TGT-DAYU-1"),
      "sessionId": .string("session-job-archived-flash-1"),
      "state": .string("interrupted"),
      "outcomeUnknown": .bool(true),
      "mode": .string("finishPublication"),
      "canArchive": .bool(true),
      "resourceReleaseAuthorized": .bool(false),
      "userConfirmationId": .string("confirm-archive-1"),
      "reviewSha256": .string(reviewDigest),
      "lastConfirmedStepId": .null,
      "retainedHazards": .array([
        .string("managedHostProcessStateUnknown"),
        .string("runtimeCapabilityLineageRetained"),
        .string("unresolved-destructive-intent:flash-partitions:intent-1"),
      ]),
      "blockers": .array([]),
    ])
    let summary = try RuntimeCLI.classifyAgentdRestartCurrentJobs(
      [job],
      archivePreviews: ["job-archived-flash-1": preview])
    XCTAssertTrue(summary.blockingJobIDs.isEmpty)
    XCTAssertEqual(summary.preservedUnknownJobIDs, ["job-archived-flash-1"])
    XCTAssertEqual(summary.preservedArchiveReviewSHA256s, ["job-archived-flash-1": reviewDigest])
  }
}
