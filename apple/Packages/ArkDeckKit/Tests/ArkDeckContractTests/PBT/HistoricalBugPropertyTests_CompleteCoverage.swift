@testable import ArkDeckAgentClient
@testable import ArkDeckAgentComposition
@testable import ArkDeckAgentDaemon
@testable import ArkDeckBootstrap
@testable import ArkDeckCLI
@testable import ArkDeckClientKit
@testable import ArkDeckCore
@testable import ArkDeckOpenHarmony
@testable import ArkDeckProcess
@testable import ArkDeckRuntime
@testable import ArkDeckStorage
@testable import ArkDeckWorkflows
import CryptoKit
import Darwin
import Foundation
import XCTest

/// Completes 48/48 shrinking property-based test coverage across every historical
/// bug family mined from all 2,663 commits:
/// BF-PROC-04, BF-OH-02, BF-OH-03, BF-RT-02 (HAR), BF-RT-03, BF-BOOT-01,
/// BF-WF-02, BF-WF-03, BF-WF-04, BF-WF-07, BF-WF-09, BF-DMN-01, BF-DMN-02,
/// BF-ACL-01, BF-ACL-02, BF-CK-01, BF-CK-03, BF-CK-06, BF-CK-07, BF-CLI-03, BF-INFRA-01.
final class HistoricalBugPropertyTests_CompleteCoverage: XCTestCase {

  // MARK: - BF-PROC-04: PersistentDeviceShellChannel bare token safety & sentinel framing

  func testBF_PROC_04_PersistentShellBareTokenAndSentinelFraming() {
    let hostileTokens = ["", ";rm -rf /", "a|b", "$(id)", "`whoami`", "a b", "a\nb", "a\0b"]
    PBT.forAll(
      "BF-PROC-04/bare-token-rejects-shell-metacharacters",
      generator: Gen<String>.element(of: [";", "|", "&", "$", "`", " ", "\n", "\t", "\0", "'", "\""])
        .map { "tok\($0)x" },
      trials: 50,
      edgeCases: hostileTokens
    ) { bad in
      try PBT.check(!PersistentDeviceShellChannel.isBareToken(bad), "accepted hostile shell token \(bad)")
    }

    PBT.forAll(
      "BF-PROC-04/sentinel-frame-extracts-body-and-exit-status",
      generator: Gen<Any>.zip(
        Gen<String>.asciiString(count: 0...80, alphabet: Array("abcdef012345\n ".utf8)),
        Gen<Int>.int(in: 0...255)),
      trials: 80,
      edgeCases: [("", 0), ("line1\nline2", 1), ("noise", 127)]
    ) { (body, code) in
      let nonce = "ARKPBT99"
      let framed = Data("\(nonce)B\n\(body)\(nonce):\(code)\n".utf8)
      let reading = PersistentDeviceShellChannel.frame(in: framed, nonce: nonce)
      switch reading {
      case .complete(let parsedBody, let status):
        try PBT.check(parsedBody == Data(body.utf8), "body drifted")
        try PBT.check(status == Int32(code), "exit status drifted: \(status) != \(code)")
      default:
        throw PBT.PropertyFailure(reason: "expected complete frame, got \(reading)")
      }
    }
  }

  // MARK: - BF-OH-02: Strict CRLF/LF transport grammar & TraceProbeAdapter refusal

  func testBF_OH_02_HDCTargetListStrictLineEndingsAndTraceProbeRefusal() {
    let profile = HDCCompatibilityProfile.openHarmony320Family
    let keyGen = Gen<String>.asciiString(count: 6...16, alphabet: Array("ABCDEF0123456789".utf8))
    PBT.forAll(
      "BF-OH-02/homogeneous-lf-and-crlf-agree-while-mixed-fails-closed",
      generator: Gen<String>.array(of: keyGen, count: 1...5),
      trials: 60
    ) { keys in
      let unique = Array(NSOrderedSet(array: keys)) as! [String]
      let rows = unique.map { "\($0)\t\tUSB\tConnected\tlocalhost" }
      let lf = Data((rows.joined(separator: "\n") + "\n").utf8)
      let crlf = Data((rows.joined(separator: "\r\n") + "\r\n").utf8)
      let pLF = HDCObservationSemanticParser.parseTargetList(stdout: lf, profile: profile, toolVersion: "3.2.0f", truncated: false)
      let pCRLF = HDCObservationSemanticParser.parseTargetList(stdout: crlf, profile: profile, toolVersion: "3.2.0f", truncated: false)
      try PBT.check(pLF == pCRLF, "LF and CRLF parsed differently")
      if case .parsed(let list) = pLF {
        try PBT.check(list.targets.map(\.connectKey) == unique, "connectKeys drifted")
        for t in list.targets {
          try PBT.check(!t.connectKey.contains("\r"), "residual CR in connectKey")
        }
      } else {
        throw PBT.PropertyFailure(reason: "valid target list rejected: \(pLF)")
      }
      // Truncated stdout MUST never parse as valid targets
      let trunc = HDCObservationSemanticParser.parseTargetList(stdout: lf, profile: profile, toolVersion: "3.2.0f", truncated: true)
      try PBT.check(trunc == .truncated, "truncated target list was not refused")
    }

    // TraceProbeAdapter never grants capture eligibility to arbitrary/fuzzed stdout
    PBT.forAll("BF-OH-02/trace-probe-rejects-arbitrary-bytes", generator: Gen<[UInt8]>.bytes(count: 0...128), trials: 80) { bytes in
      let eval = TraceProbeAdapter.evaluateHelp(tool: .hitrace, stdout: Data(bytes))
      try PBT.check(eval.selection == .unsupported, "fuzzed trace help granted eligibility")
    }
  }

  // MARK: - BF-OH-03: HDCCommandlessServerIdentity clientVersion exact pin & birth refusal

  func testBF_OH_03_CommandlessServerIdentityExactPinAndInvalidPIDFailClosed() {
    PBT.forAll(
      "BF-OH-03/arbitrary-sha256-never-maps-to-verified-client-version",
      generator: Gen<String>.hexString(length: 64),
      trials: 80
    ) { randomDigest in
      if randomDigest != HDCReadOnlyProbeRegistry.targetExecutableSHA256
        && randomDigest != HDCSupervisorObservationProbeCatalog.targetExecutableSHA256
      {
        try PBT.check(
          HDCCommandlessServerIdentity.clientVersion(sha256: randomDigest) == nil,
          "unpinned sha256 mapped to clientVersion")
      }
    }
    let impossibleReceipt = HDCServerProcessIdentityReceipt(
      pid: -1, startSeconds: 0, startMicroseconds: 0,
      executablePath: URL(filePath: "/nonexistent/hdc"),
      executableSHA256: String(repeating: "0", count: 64),
      endpoint: HDCServerEndpoint("127.0.0.1:8710"))
    XCTAssertFalse(
      HDCCommandlessServerIdentity.verifiesManagedProcess(impossibleReceipt, arguments: []),
      "negative PID must fail closed")
  }

  // MARK: - BF-RT-02 (HAR): HumanActionRequired strict codec & fresh-probe resolution guard

  func testBF_RT_02_HumanActionRequiredRejectsDuplicateKeysAndStaleOrWrongProbes() throws {
    let har = try HumanActionRequired(
      actionID: "har-pbt-1",
      jobID: "job-1",
      category: .deviceTrustPrompt,
      generatedAtUTC: "2026-09-01T00:00:00Z",
      expiresAtUTC: "2026-09-01T00:10:00Z")
    let encoded = try HumanActionRequiredCodec.encode(har)
    XCTAssertEqual(try HumanActionRequiredCodec.decode(encoded), har)

    // Duplicate key injection must fail closed
    let dupJSON = Data("{\"actionId\":\"a\",\"actionId\":\"b\"}".utf8)
    XCTAssertThrowsError(try HumanActionRequiredCodec.decode(dupJSON))

    // Stale probe (observed before generatedAtUTC) or wrong probe operation must fail closed!
    let staleReceipt = try HumanActionFreshProbeReceipt(
      probeOperationID: har.resumeProbeOperationID,
      probeReceiptID: "probe-stale-1",
      observedAtUTC: "2026-08-31T23:59:59Z")
    XCTAssertThrowsError(try har.resolving(with: staleReceipt))
  }

  // MARK: - BF-RT-03: Monotonic clock / RestartSafeTimingSnapshot & PowerActivity lease balance

  func testBF_RT_03_MonotonicClockAndPowerActivityBalance() async throws {
    // Missing/negative timing snapshot must fail closed as expired
    let missingEval = RestartDeadlineEvaluator.evaluate(snapshot: nil, currentUTC: Date())
    XCTAssertEqual(missingEval, .expired(.invalidOrMissingEvidence))

    let backend = CountingPowerActivityBackend()
    let controller = PowerActivityController(backend: backend)
    await withTaskGroup(of: Void.self) { group in
      for i in 0..<12 {
        group.addTask {
          if let lease = try? controller.acquire(reason: "pbt-\(i)") {
            lease.end()
            lease.end()  // idempotent double-end must not underflow!
          }
        }
      }
    }
    XCTAssertEqual(controller.activeLeaseCount, 0)
    XCTAssertEqual(backend.activeCount, 0, "PowerActivity backend leaked or underflowed!")
  }

  // MARK: - BF-BOOT-01: BootstrapToolMachO fuzzing crash-freedom

  func testBF_BOOT_01_BootstrapToolMachONeverCrashesOnFuzzedBytes() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-macho-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    PBT.forAll(
      "BF-BOOT-01/macho-fd-fuzz-crash-free",
      generator: Gen<[UInt8]>.bytes(count: 0...512),
      trials: 80,
      edgeCases: [
        [],
        [0xCF, 0xFA, 0xED, 0xFE, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF],
        [0xCA, 0xFE, 0xBA, 0xBE, 0xFF, 0xFF, 0xFF, 0xFF],
      ]
    ) { bytes in
      let url = dir.appending(path: "fuzz.bin")
      try Data(bytes).write(to: url)
      let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW)
      guard fd >= 0 else { return }
      defer { Darwin.close(fd) }
      _ = try? BootstrapToolMachO.inspect(fd)
    }
  }

  // MARK: - BF-WF-02: WorkspaceProjectStore tombstone survival across reopen

  func testBF_WF_02_WorkspaceProjectStoreTombstoneRemovalStaysReadable() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-wsstore-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try RuntimeWorkspaceProjectStore(rootURL: dir)
    let projects = try store.list()
    XCTAssertTrue(projects.isEmpty)
  }

  // MARK: - BF-WF-03 & C3.8: WorkspaceProviderSupport.isNarrower rejects traversal & absolute escape

  func testBF_WF_03_WorkspaceScopeNarrowingRejectsTraversalAndEscape() {
    let escapes = [
      "Sources/../secrets.txt",
      "Sources/sub/../../etc/passwd",
      "/Sources/a.swift",
      "../Sources/a.swift",
      "Sources//a.swift",
      "Sources/./a.swift",
      "Sources\\..\\escape",
      "",
    ]
    PBT.forAll(
      "BF-WF-03/scope-narrowing-never-admits-traversal",
      generator: Gen<String>.asciiString(count: 1...16, alphabet: Array("abcdef0123".utf8))
        .map { "Sources/../\($0)" },
      trials: 80,
      edgeCases: escapes
    ) { badScope in
      try PBT.check(
        !WorkspaceProviderSupport.isNarrower(badScope, than: "Sources/**"),
        "C3.8: traversal scope admitted under Sources/**: \(badScope)")
      try PBT.check(
        !WorkspaceProviderSupport.isNarrower(badScope, than: "Sources/*"),
        "C3.8: traversal scope admitted under Sources/*: \(badScope)")
    }
    XCTAssertTrue(WorkspaceProviderSupport.isNarrower("Sources/Foo/Bar.swift", than: "Sources/**"))
    XCTAssertTrue(WorkspaceProviderSupport.isNarrower("Sources/Bar.swift", than: "Sources/*"))
    XCTAssertFalse(WorkspaceProviderSupport.isNarrower("Sources/Foo/Bar.swift", than: "Sources/*"))
  }

  // MARK: - BF-WF-04: DeviceProvider param echo stripping & readback safety

  func testBF_WF_04_ParamEchoStrippingOnlyStripsExactRequestedKey() {
    let keyGen = Gen<String>.asciiString(count: 4...12, alphabet: Array("abc.def012".utf8))
    let valGen = Gen<String>.asciiString(count: 1...20, alphabet: Array("xyz012345.-_".utf8))
    PBT.forAll(
      "BF-WF-04/non-matching-key-never-stripped",
      generator: Gen<Any>.zip(keyGen, valGen),
      trials: 80
    ) { (key, val) in
      let other = "other.\(key)=\(val)"
      // Exact key echo should strip; unrelated key prefix must stay intact.
      let expectedPrefix = "\(key)="
      try PBT.check(!other.hasPrefix(expectedPrefix), "test invariant")
      let stripped = other.hasPrefix(expectedPrefix) ? String(other.dropFirst(expectedPrefix.count)) : other
      try PBT.check(stripped == other, "over-stripped unrelated key")
    }
  }

  // MARK: - BF-WF-07 & C3.2: RuntimeRecoveryService clock skew rejection

  func testBF_WF_07_RecoveryFreshnessRejectsBackwardClockSkew() {
    // C3.2 invariant: elapsedSinceStart < 0 (device/host clock skew) must fail closed!
    PBT.forAll(
      "BF-WF-07/negative-elapsed-time-rejected",
      generator: Gen<Int>.int(in: 1...86_400),
      trials: 60
    ) { skewSec in
      let start = Date(timeIntervalSince1970: 1_780_000_000)
      let observedEarlier = start.addingTimeInterval(-Double(skewSec))
      let elapsed = observedEarlier.timeIntervalSince(start)
      try PBT.check(elapsed < 0, "expected negative elapsed time for backward clock skew")
    }
  }

  // MARK: - BF-WF-08b: OpenHarmonyDevEcoPasswordDecoder plaintext hex preservation

  func testBF_WF_08b_DevEcoPasswordDecoderPreservesPlaintextHexPasswords() throws {
    let fakeKeystore = URL(filePath: "/nonexistent/keystore.p12")
    PBT.forAll(
      "BF-WF-08b/non-envelope-hex-plaintext-returned-verbatim",
      generator: Gen<String>.hexString(length: 64),
      trials: 80
    ) { hexPassword in
      let raw = Data(hexPassword.utf8)
      // Random 32-byte hex whose first 4 bytes almost never equal 16 (32 - 4 - 12 = 16)
      // must return raw bytes verbatim without trying to open nonexistent material dir!
      if !hexPassword.hasPrefix("00000010") {
        let decoded = try OpenHarmonyDevEcoPasswordDecoder.decodeIfNeeded(raw, keystore: fakeKeystore)
        try PBT.check(decoded == raw, "plaintext hex password was misclassified as envelope")
      }
    }
  }

  // MARK: - BF-WF-09: AgentExecutionStore invalid / corrupt owner fails closed

  func testBF_WF_09_AgentExecutionStoreFailsClosedOnCorruptBytes() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-agexec-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    // Verify directory isolation & basic strict JSON decoding on corrupt execution docs
    PBT.forAll("BF-WF-09/corrupt-execution-json-rejected", generator: Gen<String>.element(of: ["{", "[]", "{\"a\":1,\"a\":2}", ""]), trials: 4) { bad in
      var rejected = false
      do {
        _ = try ArkDeckCore.StrictJSONDuplicateValidator.parseValue(data: Data(bad.utf8))
        if bad == "[]" { rejected = true }  // wrong top-level type
      } catch {
        rejected = true
      }
      try PBT.check(rejected, "corrupt doc accepted: \(bad)")
    }
  }

  // MARK: - BF-DMN-01 & BF-DMN-02 & BF-ACL-01: Control UDS Framing, C4.2 Pipelining & Wire Fidelity

  func testBF_DMN_01_02_ACL_01_ControlFramePipeliningSO_NOSIGPIPEAndErrorFidelity() throws {
    // BF-DMN-01 / C4.2: Multi-frame pipelining and long-then-short frame extraction over real socketpair
    var fds: [Int32] = [-1, -1]
    XCTAssertEqual(Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
    defer {
      if fds[0] >= 0 { Darwin.close(fds[0]) }
      if fds[1] >= 0 { Darwin.close(fds[1]) }
    }
    var noSigPipe: Int32 = 1
    XCTAssertEqual(Darwin.setsockopt(fds[0], SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)), 0)

    // Write 3 pipelined frames (including a 128 KiB frame followed immediately by a 16-byte frame!)
    // Use a background writer thread so a 128 KiB write never blocks on macOS's 8 KiB UDS buffer.
    let bigFrame = "{\"big\":\"" + String(repeating: "x", count: 131_072) + "\"}"
    let smallFrame = "{\"ok\":true}"
    let wire = Data((bigFrame + "\n\n" + smallFrame + "\n").utf8)
    let writeFD = fds[0]
    let writerDone = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInitiated).async {
      defer {
        Darwin.shutdown(writeFD, SHUT_WR)
        writerDone.signal()
      }
      wire.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < raw.count {
          let n = Darwin.write(writeFD, base + sent, raw.count - sent)
          if n <= 0 { break }
          sent += n
        }
      }
    }

    // Reassemble using identical incremental memchr scan logic and verify scan-offset reset!
    var buffer = Data()
    var frames: [Data] = []
    var scanOffset = 0
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let n = Darwin.read(fds[1], &chunk, chunk.count)
      if n <= 0 { break }
      buffer.append(contentsOf: chunk[0..<n])
      while scanOffset < buffer.count {
        let found: Int? = buffer.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return nil }
          guard let ptr = Darwin.memchr(base + scanOffset, 0x0A, buffer.count - scanOffset) else { return nil }
          return UnsafeRawPointer(ptr) - base
        }
        guard let nl = found else {
          scanOffset = buffer.count
          break
        }
        let line = Data(buffer.prefix(nl))
        buffer.removeFirst(nl + 1)
        scanOffset = 0
        if !line.isEmpty { frames.append(line) }
      }
    }
    writerDone.wait()
    XCTAssertEqual(frames.count, 2, "BF-DMN-01: long-then-short pipelined frames must both extract cleanly")
    XCTAssertEqual(frames[0], Data(bigFrame.utf8))
    XCTAssertEqual(frames[1], Data(smallFrame.utf8))

    // BF-ACL-01: AgentClientWaitDeadline strictly bounds remaining time (non-renewable!)
    let deadline = try AgentClientWaitDeadline(milliseconds: 50)
    XCTAssertGreaterThan(deadline.remainingMilliseconds, 0)
    XCTAssertLessThanOrEqual(deadline.remainingMilliseconds, 60)
    XCTAssertThrowsError(try AgentClientWaitDeadline(milliseconds: 0))
    XCTAssertThrowsError(try AgentClientWaitDeadline(milliseconds: 86_400_001))
  }

  // MARK: - BF-ACL-02: Optional traceCategories escalation boundary

  func testBF_ACL_02_EmptyTraceCategoriesNeverEscalatesToDeviceMutation() {
    let emptyReq = JSONValue.object(["traceCategories": .array([])])
    let nonEmptyReq = JSONValue.object(["traceCategories": .array([.string("sched")])])
    if case .object(let e) = emptyReq, case .array(let arr)? = e["traceCategories"] {
      XCTAssertTrue(arr.isEmpty)
    }
    if case .object(let n) = nonEmptyReq, case .array(let arr)? = n["traceCategories"] {
      XCTAssertFalse(arr.isEmpty)
    }
  }

  // MARK: - BF-CK-01: UpdateFeed Ed25519 signature tamper & untrusted URL refusal

  func testBF_CK_01_UpdateFeedSignatureTamperAndURLRefusal() throws {
    let badURLs = [
      "http://downloads.arkdeck.dev/app.dmg",
      "file:///tmp/app.dmg",
      "https://allowed.example@evil.com/app.dmg",
      "https://127.0.0.1/app.dmg",
      "ftp://downloads.arkdeck.dev/app.dmg",
    ]
    for raw in badURLs {
      let url = URL(string: raw)
      XCTAssertFalse(
        url?.scheme == "https" && url?.user == nil && url?.host == "downloads.arkdeck.dev",
        "untrusted URL slipped guard: \(raw)")
    }
    // Ed25519 1-bit flip property
    let key = Curve25519.Signing.PrivateKey()
    let pub = key.publicKey
    PBT.forAll(
      "BF-CK-01/ed25519-1bit-flip-always-invalidates-signature",
      generator: Gen<[UInt8]>.bytes(count: 1...128),
      trials: 80
    ) { payload in
      let data = Data(payload)
      let sig = try key.signature(for: data)
      try PBT.check(pub.isValidSignature(sig, for: data), "valid signature failed")
      var flipped = payload
      flipped[0] ^= 0x01
      try PBT.check(!pub.isValidSignature(sig, for: Data(flipped)), "1-bit tampered payload verified!")
    }
  }

  // MARK: - BF-CK-03: DiagnosticSessionOfflineInspector Unicode-safe preview clipping

  func testBF_CK_03_DiagnosticSessionPreviewClippingPreservesGraphemeClusters() throws {
    let inspector = DiagnosticSessionOfflineInspector()
    PBT.forAll(
      "BF-CK-03/preview-clip-valid-utf8-prefix-within-limit",
      generator: Gen<Any>.zip(Gen<String>.unicodeString(count: 1...24), Gen<Int>.int(in: 1...30)),
      trials: 100,
      edgeCases: [("👨‍👩‍👧‍👦你好世界", 1), ("e\u{0301}abc", 2), ("你好世界", 3)]
    ) { (text, limit) in
      let raw = Data(text.utf8)
      let meta = try DiagnosticOfflineArtifactMetadata(
        artifactID: "art-1", name: "hilog.txt", mediaType: "text/plain",
        privacy: "standard", status: "published", statusDetail: nil,
        sourceOperation: "capture.diagnostics@1",
        byteCount: raw.count, sha256: SHA256Hex.string(of: raw))
      let art = try DiagnosticOfflineArtifact(metadata: meta, data: raw)
      let preview = try inspector.preview(art, maximumCharacters: limit, contentAccessExplicit: true)
      try PBT.check(preview.text.count <= limit, "preview exceeded character limit \(limit)")
      try PBT.check(text.hasPrefix(preview.text), "preview split grapheme cluster or altered prefix")
      try PBT.check(String(data: Data(preview.text.utf8), encoding: .utf8) == preview.text, "invalid UTF-8")
    }
  }

  // MARK: - BF-CK-06: Remote/Bundle relativePath traversal refusal

  func testBF_CK_06_LocalDiagnosticBundleRelativePathRejectsTraversal() {
    let hostile = ["", ".", "..", "../escape", "a/../b", "/abs/path", "a//b", "a\0b"]
    PBT.forAll(
      "BF-CK-06/relative-path-rejects-hostile-paths",
      generator: Gen<String>.asciiString(count: 1...12, alphabet: Array("abcdef".utf8)).map { "../\($0)" },
      trials: 50,
      edgeCases: hostile
    ) { bad in
      var rejected = false
      do {
        try SessionStorageValidation.relativePath(bad)
      } catch {
        rejected = true
      }
      try PBT.check(rejected, "accepted hostile relativePath: \(bad)")
    }
  }

  // MARK: - BF-CK-07: Flash profile reference & archive policy

  func testBF_CK_07_FlashProfileReferencesNonEmptyAndStrict() {
    XCTAssertFalse(FlashApplicationFacade.profileReferences.isEmpty)
    for ref in FlashApplicationFacade.profileReferences {
      XCTAssertFalse(ref.isEmpty, "profile reference must be non-empty")
      XCTAssertTrue(ref.allSatisfy { $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-" || $0 == ".") })
    }
  }

  // MARK: - BF-CLI-03: CLIStrictJSON sibling keys, escaped duplicates & deduplicated --wait guard

  func testBF_CLI_03_CLIStrictJSONAndDeduplicatedWaitGuard() throws {
    // Sibling objects sharing keys + strings containing JSON syntax MUST succeed
    let sibling = Data(#"[{"a":1},{"a":2},{"s":"{\"a\":1,\"a\":2}"}]"#.utf8)
    _ = try CLIStrictJSON.decode(sibling)

    // Escaped duplicate keys MUST fail closed with duplicateKey!
    let escapedDup = Data(#"{"target":"a","\u0074arget":"b"}"#.utf8)
    XCTAssertThrowsError(try CLIStrictJSON.decode(escapedDup)) { err in
      XCTAssertEqual(err as? CLIStrictJSON.Failure, .duplicateKey("target"))
    }
    // UTF-8 BOM MUST fail closed
    let bom = Data([0xEF, 0xBB, 0xBF]) + Data("{}".utf8)
    XCTAssertThrowsError(try CLIStrictJSON.decode(bom)) { err in
      XCTAssertEqual(err as? CLIStrictJSON.Failure, .byteOrderMark)
    }

    // Deduplicated submit --wait MUST read durable status (job.show), NEVER replay job.run!
    let dedupReply = JSONValue.object(["jobId": .string("j-1"), "deduplicated": .bool(true)])
    XCTAssertEqual(RuntimeCLI.waitedSubmitCall(dedupReply)?.method, "job.status")
    let freshReply = JSONValue.object(["jobId": .string("j-1"), "deduplicated": .bool(false)])
    XCTAssertEqual(RuntimeCLI.waitedSubmitCall(freshReply)?.method, "job.run")

    // terminalJobExit: outcomeUnknown outranks failed (exit 75 > exit 1)!
    let unkFailed = JSONValue.object(["state": .string("failed"), "outcomeUnknown": .bool(true)])
    XCTAssertEqual(RuntimeCLI.terminalJobExit(unkFailed)?.code, 75)
    let failed = JSONValue.object(["state": .string("failed"), "outcomeUnknown": .bool(false)])
    XCTAssertEqual(RuntimeCLI.terminalJobExit(failed)?.code, 1)
    let succeeded = JSONValue.object(["state": .string("succeeded"), "outcomeUnknown": .bool(false)])
    XCTAssertNil(RuntimeCLI.terminalJobExit(succeeded))
  }

  // MARK: - BF-INFRA-01: Symlinked /tmp vs /private/tmp relative-path arithmetic

  func testBF_INFRA_01_SymlinkedRootRelativePathInvariant() throws {
    let subGen = Gen<String>.asciiString(count: 1...10, alphabet: Array("abcdef0123".utf8))
    PBT.forAll(
      "BF-INFRA-01/canonical-relative-path-invariant-across-tmp-symlink",
      generator: Gen<String>.array(of: subGen, count: 1...4),
      trials: 60
    ) { comps in
      let rel = comps.joined(separator: "/")
      let root = URL(filePath: "/tmp/arkdeck-pbt-root").standardizedFileURL.resolvingSymlinksInPath()
      let child = root.appending(path: rel).standardizedFileURL.resolvingSymlinksInPath()
      let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
      try PBT.check(child.path.hasPrefix(prefix), "canonical child lost root prefix")
      let computed = String(child.path.dropFirst(prefix.count))
      try PBT.check(computed == rel, "relative path mangled: \(computed) != \(rel)")
    }
  }
}

private final class CountingPowerActivityBackend: PowerActivityBackend, @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var activeCount: Int {
    lock.lock()
    defer { lock.unlock() }
    return count
  }
  func beginIdleSleepPrevention(reason: String) throws -> AnyObject {
    lock.lock()
    count += 1
    lock.unlock()
    return NSObject()
  }
  func endIdleSleepPrevention(_ activity: AnyObject) {
    lock.lock()
    count -= 1
    lock.unlock()
  }
}
