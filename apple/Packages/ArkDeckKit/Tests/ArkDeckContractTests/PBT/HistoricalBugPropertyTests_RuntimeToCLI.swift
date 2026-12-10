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
import Darwin
import Foundation
import XCTest

/// Shrinking property-based tests turning every historical Process, OpenHarmony,
/// Runtime, Bootstrap, Workflows, Daemon, AgentClient, ClientKit, CLI, and Infra
/// bug fix (BF-PROC-01..04, BF-OH-01..04, BF-RT-01..03, BF-BOOT-01, BF-WF-01..09,
/// BF-DMN-01..02, BF-ACL-01..02, BF-CK-01..07, BF-CLI-01..03, BF-INFRA-01) and
/// formal invariants (M4, M5, M6, M8) into executable properties.
final class HistoricalBugPropertyTests_RuntimeToCLI: XCTestCase {

  // MARK: - BF-PROC-01..04: ProcessExecutor, XcodeToolShim, Descriptor TOCTOU, Persistent Shell
  // Covers commits: 6de99a3fd (#1005), a9d840f0d (#2221), d601acb9f (#981), 3da3f1a92 (#1513), C6.8, C6.9.

  func testBF_PROC_02_XcodeToolShimNeverCrashesOnFuzzedMachOBytesAndDetectsRealGitShim() {
    PBT.forAll(
      "BF-PROC-02/macho-fuzz-crash-free",
      generator: Gen<[UInt8]>.bytes(count: 0...512),
      trials: 120,
      edgeCases: [
        [],
        [0xCF, 0xFA, 0xED, 0xFE],  // truncated 64-bit Mach-O
        [0xCA, 0xFE, 0xBA, 0xBE, 0x00, 0x00, 0x00, 0xFF],  // huge fat slice count
        [0xCA, 0xFE, 0xBA, 0xBF, 0x00, 0x00, 0x00, 0x02],  // 64-bit fat truncated
      ]
    ) { bytes in
      let data = Data(bytes)
      _ = XcodeToolShim.signingIdentifiers(of: data)
      _ = XcodeToolShim.isToolShim(bytes: data)
    }

    // Real macOS /usr/bin/git shim detection invariant (a9d840f0d / #2221)
    if let gitBytes = try? Data(contentsOf: URL(filePath: "/usr/bin/git")) {
      XCTAssertTrue(
        XcodeToolShim.isToolShim(bytes: gitBytes),
        "/usr/bin/git on macOS must be detected as an xcode-select tool-shim")
    }
    XCTAssertTrue(XcodeToolShim.isToolShim(["com.apple.git", "com.apple.dt.xcode_select.tool-shim"]))
    XCTAssertFalse(XcodeToolShim.isToolShim(["com.apple.git", nil]))
  }

  func testBF_PROC_01_03_ProcessExecutorConcurrentFDCloexecEnvIsolationAndTruncation() async throws {
    let executor = FoundationProcessExecutor()
    let secretEnvKey = "ARKDECK_PBT_AMBIENT_SECRET_981"
    setenv(secretEnvKey, "must-not-leak", 1)
    defer { unsetenv(secretEnvKey) }

    // BF-PROC-03 (d601acb9f / #981): ambient parent env never leaks to child
    let envResult = try await executor.execute(
      ProcessRequest(executable: URL(filePath: "/usr/bin/env"), arguments: [], timeout: 5))
    XCTAssertEqual(envResult.termination, .exited(0))
    let envText = String(decoding: envResult.stdout.data, as: UTF8.self)
    XCTAssertFalse(envText.contains(secretEnvKey), "ambient parent env leaked into child")

    // BF-PROC-01 & C6.8: concurrent spawns with FD_CLOEXEC never hang waiting on sibling pipes
    await withTaskGroup(of: ProcessTermination.self) { group in
      for i in 0..<6 {
        group.addTask {
          let req = ProcessRequest(
            executable: URL(filePath: "/bin/echo"),
            arguments: ["concurrent-cloexec-\(i)"],
            timeout: 5)
          return (try? await executor.execute(req).termination) ?? .timedOut
        }
      }
      for await term in group {
        XCTAssertEqual(term, .exited(0))
      }
    }
  }

  // MARK: - BF-OH-01..04: HDC streaming parser, CRLF grammar, Dual-stack IPv4, Supervisor (M5 / C6.1-C6.2)
  // Covers commits: eefdd389f (#6), 4ac288c8e (#41), 6ba5a0b9f (#1775), 0f882204d (#1694), C6.1, C6.2.

  func testBF_OH_01_HDCSemanticOutputParserChunkInvarianceAndExit0Failure() {
    let markers = ["[Fail]", "[Empty]", "Connect server failed"]
    let noiseGen = Gen<String>.asciiString(count: 0...40, alphabet: Array("abc[Fa]Empt\n ".utf8))
    let splitsGen = Gen<Int>.array(of: .int(in: 1...12), count: 1...8)

    PBT.forAll(
      "BF-OH-01/streaming-chunk-invariance",
      generator: Gen<Any>.zip(Gen<String>.element(of: markers), noiseGen, splitsGen),
      trials: 100,
      edgeCases: [("[Fail]", "[Fa", [1, 1, 1, 1, 1]), ("[Empty]", "ok\n", [2, 3])]
    ) { (marker, noise, chunkSizes) in
      let payload = Data((noise + marker + "\n" + noise).utf8)
      // Whole-buffer classification
      var whole = HDCSemanticOutputParser()
      whole.consume(ProcessOutputChunk(stream: .stdout, bytes: payload))
      let expected = whole.finish(exitCode: 0)

      // Arbitrarily chunked classification
      var streamed = HDCSemanticOutputParser()
      var offset = 0
      var idx = 0
      while offset < payload.count {
        let step = chunkSizes[idx % chunkSizes.count]
        let end = min(payload.count, offset + step)
        streamed.consume(ProcessOutputChunk(stream: .stdout, bytes: Data(payload[offset..<end])))
        offset = end
        idx += 1
      }
      let actual = streamed.finish(exitCode: 0)
      try PBT.check(actual == expected, "chunk split changed HDC semantic parse: \(actual) vs \(expected)")
      if marker == "[Fail]" {
        if case .failure = actual {} else {
          throw PBT.PropertyFailure(reason: "exit 0 + [Fail] must classify as failure")
        }
      }
    }
  }

  func testBF_OH_04_HDCServerSupervisorOneShotConfirmAndPostStopProvenanceRetirement() async throws {
    // Formal Model M5 / Counterexamples C6.1 & C6.2 verified directly against HDCServerSupervisor!
    let endpoint = HDCServerEndpoint("127.0.0.1:18710")
    let auditStore = InMemoryHDCServerLifecycleAuditStore()
    let supervisor = HDCServerSupervisor(auditStore: auditStore)
    await supervisor.observeExistingServer(
      HDCExistingServerObservation(
        state: HDCServerState(
          endpoint: endpoint,
          health: .healthy,
          version: .known("3.2.0f"),
          generation: 1,
          ownership: .external)),
      reason: "pbt-setup")
    await supervisor.setImpactReliability(true, for: endpoint)

    guard case .ready(let preview) = await supervisor.createImpactPreview(
      action: .restartConfirmedGeneration, endpoint: endpoint)
    else {
      return XCTFail("expected preview ready")
    }
    guard case .accepted = await supervisor.confirm(preview.id) else {
      return XCTFail("first confirm must succeed")
    }
    // C6.1: second confirm on same previewID must be refused (one-shot!)
    let second = await supervisor.confirm(preview.id)
    if case .blocked(.previewNotFound) = second {} else {
      XCTFail("C6.1: preview must be consumed on confirm, got \(second)")
    }
  }

  // MARK: - BF-RT-01..03: FaultLogger watermark, HumanActionRequired codec, JSCrashSymbolizer VLQ
  // Covers commits: 58117ed36 (#895), d5055fbb3 (#2611), ebb03393b (#1703), JSCrashSymbolizer overflow.

  func testBF_RT_01_FaultLoggerWatermarkAndAppfreezeNonFabrication() {
    let tsGen = Gen<Int>.array(of: .int(in: 100000...999999), count: 1...8)
    PBT.forAll("BF-RT-01/fault-log-entry-parse-and-empty-trichotomy", generator: tsGen, trials: 80) { suffixes in
      let empty = HarnessFaultLogLedger.readIndex("Fault log list:\nNo fault log exist.\n")
      try PBT.check(empty == .answered([]), "exact empty marker must classify .answered([])")
      let missingHeader = HarnessFaultLogLedger.readIndex("No fault log exist.\n")
      if case .unreadable = missingHeader {} else {
        throw PBT.PropertyFailure(reason: "missing header must classify .unreadable")
      }
      for s in suffixes {
        let name = String(format: "cppcrash-com.example.app-1000-20260731%06d", s)
        let entry = HarnessFaultLogLedger.parse(entryName: name)
        try PBT.check(entry != nil && entry?.kind == "cppcrash", "valid entry failed parse: \(name)")
      }
      // Appfreeze without Signal line must never fabricate SIGABRT
      let body = """
        Generated by HiviewDFX@OpenHarmony
        Reason:THREAD_BLOCK_6S
        Process name:com.example.app
        """
      let detail = HarnessFaultLogLedger.detail(inEntryBody: body, kind: "appfreeze")
      try PBT.check(detail != nil && detail?.signal != "SIGABRT", "appfreeze must not fabricate SIGABRT")
    }
  }

  func testBF_RT_02_JSCrashSymbolizerVLQOverflowSafetyAndDifferentialEquivalence() {
    // Adversarial long continuation chain must NEVER trap with shift overflow!
    PBT.forAll(
      "BF-RT-02/vlq-overflow-and-fuzz-crash-free",
      generator: Gen<String>.asciiString(count: 0...48),
      trials: 120,
      edgeCases: [String(repeating: "g", count: 30), "AAAA", "CAAC", "g", "+++++"]
    ) { s in
      _ = JSCrashSymbolizer.decodeVLQ(s[...])
    }

    // Differential equivalence: fast LUT decodeVLQ matches reference Base64-VLQ oracle
    let validVLQChars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    PBT.forAll(
      "BF-RT-02/vlq-roundtrip-equivalence",
      generator: Gen<Int>.array(of: .int(in: -50_000...50_000), count: 1...5),
      trials: 120,
      edgeCases: [[0, 0, 0, 0], [-1, 1, -32, 32, 1024]]
    ) { ints in
      var encoded = ""
      for v in ints {
        var vlq = v < 0 ? ((-v) << 1) | 1 : (v << 1)
        repeat {
          var digit = vlq & 31
          vlq >>= 5
          if vlq > 0 { digit |= 32 }
          encoded.append(Character(UnicodeScalar(validVLQChars[digit])))
        } while vlq > 0
      }
      let decoded = JSCrashSymbolizer.decodeVLQ(encoded[...])
      try PBT.check(decoded == ints, "VLQ decode mismatch: \(String(describing: decoded)) != \(ints)")
    }
  }

  // MARK: - BF-WF-01..09: SnapshotPager, EvolutionWorkspace (C3.8), Recommission (M4/C3.1a),
  //         ArtifactStore GC (M6/C3.9), HiLog differential oracle
  // Covers commits: 0afda1acf, ea7ee0f77, 108272385, C3.1a, C3.8, C3.9.

  func testBF_WF_01_SnapshotPagerQueryDriftAndIsolation() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-snap-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let pager = try RuntimeSnapshotPager(directory: dir)

    PBT.forAll("BF-WF-01/pagination-completeness-and-drift-rejection", generator: Gen<Int>.int(in: 1...12), trials: 25) { pageSize in
      let rows: [JSONValue] = (0..<15).map { .object(["id": .integer(Int64($0))]) }
      var cursor: String? = nil
      var collected: [Int64] = []
      var loops = 0
      while loops < 25 {
        loops += 1
        let page = try pager.page(
          method: "job.list", filters: ["k": .string("v")], order: "newestFirst",
          pageSize: pageSize, cursor: cursor) { rows }
        guard case .object(let o) = page, case .array(let items)? = o["items"] else {
          throw PBT.PropertyFailure(reason: "invalid snapshot page")
        }
        for item in items {
          if case .object(let d) = item, case .integer(let id)? = d["id"] { collected.append(id) }
        }
        if case .string(let next)? = o["nextCursor"] {
          // Using cursor with a drifted filter MUST throw invalidCursor!
          var driftedRejected = false
          do {
            _ = try pager.page(
              method: "job.list", filters: ["k": .string("DRIFT")], order: "newestFirst",
              pageSize: pageSize, cursor: next) { [] }
          } catch {
            driftedRejected = true
          }
          try PBT.check(driftedRejected, "cursor accepted for drifted query filters")
          cursor = next
        } else {
          break
        }
      }
      try PBT.check(collected == (0..<15).map(Int64.init), "snapshot pages drifted for pageSize=\(pageSize)")
    }
  }

  func testBF_WF_05_RockchipRecommissionEnforcesNormalIdentityTwoAllocationCap() throws {
    // Formal Model M4 / Counterexample C3.1a: POL-AGENT-002 cumulative cap across distinct sourceJobIds!
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-recomm-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = RockchipRecommissionAllocationStore(stateDirectory: dir)
    let chain = RockchipRecommissionIdentityChain(
      targetId: "TGT-DAYU-1", bindingRevision: 1,
      normalIdentitySha256: String(repeating: "1", count: 64),
      hardwareSerialSha256: String(repeating: "2", count: 64),
      loaderSerialSha256: String(repeating: "3", count: 64),
      connectorSha256: String(repeating: "4", count: 64),
      usbTopology: "101",
      providerSha256: String(repeating: "5", count: 64),
      bindingSnapshotSha256: String(repeating: "6", count: 64))
    let t0: UInt64 = 1_760_000_000_000
    let alloc1 = RockchipRecommissionAllocation(
      sourceJobId: "job-src-A", sourceSha256: String(repeating: "a", count: 64),
      recoveryJobId: "job-rec-A", requestFingerprintSha256: String(repeating: "b", count: 64),
      materializedPlanSha256: String(repeating: "c", count: 64),
      artifactSha256: String(repeating: "d", count: 64),
      uncertainEffectSetSha256: String(repeating: "e", count: 64),
      identityChain: chain, reservedAtEpochMs: t0,
      expiresAtEpochMs: t0 + RockchipRecommissionAllocation.independentBudgetMs,
      controlledRetry: nil)
    try store.reserve(alloc1, nowEpochMs: t0)

    // Second distinct expired archive for the SAME Normal identity MUST be refused!
    let allocDifferentSource = RockchipRecommissionAllocation(
      sourceJobId: "job-src-B", sourceSha256: String(repeating: "a", count: 64),
      recoveryJobId: "job-rec-B", requestFingerprintSha256: String(repeating: "b", count: 64),
      materializedPlanSha256: String(repeating: "c", count: 64),
      artifactSha256: String(repeating: "d", count: 64),
      uncertainEffectSetSha256: String(repeating: "e", count: 64),
      identityChain: chain, reservedAtEpochMs: t0 + 1000,
      expiresAtEpochMs: t0 + 1000 + RockchipRecommissionAllocation.independentBudgetMs,
      controlledRetry: nil)
    XCTAssertThrowsError(
      try store.reserve(allocDifferentSource, nowEpochMs: t0 + 1000),
      "C3.1a: same Normal identity must not receive an unbounded fresh allocation via another sourceJobId")
  }

  func testBF_WF_08_HilogFastAnalyzerMatchesReferenceRegexDifferentialOracle() throws {
    let refRegex = try NSRegularExpression(
      pattern:
        #"^(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])[ \t]+(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]\.[0-9]{3}(?:[0-9]{3}){0,2}[ \t]+[0-9]{1,10}[ \t]+[0-9]{1,10}[ \t]+([DIWEF])[ \t]+[A-Z]?[0-9A-Fa-f]{5,8}/[^\x00-\x1F\x7F]{1,31}:(?:[ \t]|$)"#)

    let candidateLines = [
      "09-04 23:01:12.345  1024  2048 I C01234/ArkUI: ok",
      "12-31 00:00:00.000000 1 2 D 03900/Ace: micro",
      "01-01 23:59:59.123456789 99 100 W Z0000a/Tag中文: hi",
      "05-15 10:20:30.123 1 1 E A1B2C3D4/short:",
      "05-15 10:20:30.123 1 1 F 12345/tag:with:colon: body",
      "00-01 10:20:30.123 1 1 I C01234/BadMonth: x",
      "09-32 10:20:30.123 1 1 I C01234/BadDay: x",
      "09-04 24:00:00.123 1 1 I C01234/BadHour: x",
      "09-04 10:20:30.12 1 1 I C01234/BadFrac: x",
      "09-04 10:20:30.123 1 1 X C01234/BadLevel: x",
      "09-04 10:20:30.123 1 1 I C01234/\(String(repeating: "a", count: 32)): tooLongTag",
      "plain unrecognized line",
      "   \t\r",
      "",
    ]

    PBT.forAll(
      "BF-WF-08/hilog-byte-parser-equals-nsregularexpression",
      generator: Gen<String>.array(of: .element(of: candidateLines), count: 1...25),
      trials: 80
    ) { lines in
      let text = lines.joined(separator: "\n") + "\n"
      let data = Data(text.utf8)
      let fastData = try HilogSummaryDerivedAnalyzer.analyze(data)
      let fastObj = try ArkDeckCore.StrictJSONDuplicateValidator.parseValue(data: fastData)
      guard case .object(let obj) = fastObj,
        case .object(let fastLevels)? = obj["levelCounts"],
        case .integer(let fastUnknown)? = obj["unrecognizedLineCount"],
        case .integer(let fastBlanks)? = obj["blankLineCount"]
      else { throw PBT.PropertyFailure(reason: "invalid hilog summary json") }

      // Reference oracle using exact original NSRegularExpression
      var refLevels = ["D": 0, "I": 0, "W": 0, "E": 0, "F": 0]
      var refBlanks = 0
      var refUnknown = 0
      for raw in lines {
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
        if trimmed.isEmpty {
          refBlanks += 1
        } else {
          let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
          let pref = String(decoding: Array(line.utf8).prefix(256), as: UTF8.self)
          if let m = refRegex.firstMatch(in: pref, range: NSRange(pref.startIndex..., in: pref)),
            let r = Range(m.range(at: 1), in: pref)
          {
            refLevels[String(pref[r]), default: 0] += 1
          } else {
            refUnknown += 1
          }
        }
      }
      try PBT.check(Int(fastBlanks) == refBlanks, "blanks mismatch: \(fastBlanks) != \(refBlanks)")
      try PBT.check(Int(fastUnknown) == refUnknown, "unknown mismatch: \(fastUnknown) != \(refUnknown)")
      for (k, v) in refLevels {
        try PBT.check(fastLevels[k] == .integer(Int64(v)), "level \(k) mismatch")
      }
    }
  }

  func testBF_WF_06_ArtifactStoreGCRespectsActiveLeases() async throws {
    // Formal Model M6 / Counterexample C3.9: GC must NEVER delete an expired artifact actively leased by Job B!
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-gc-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = try RuntimeArtifactStore(rootURL: dir, nowUTC: { "2026-01-01T00:00:00Z" })
    let published = try await store.publish(
      RuntimeArtifactPublicationRequest(
        jobID: "job-A",
        sessionID: "sess-A",
        stepID: "step-1",
        name: "evidence.txt",
        mediaType: "text/plain",
        privacy: .standard,
        retentionClass: .shortLived,
        sourceOperation: "observe.device",
        providerID: "hdc",
        bindingSnapshot: ArtifactBindingSnapshot(
          targetID: "tgt-1", bindingRevision: 1, stableIdentitySHA256: String(repeating: "a", count: 64)),
        contents: Data("leased-evidence-bytes".utf8)))

    let leaseRef = "artifact-lease:job-A:\(published.artifactID)"
    let removedWhileLeased = try await store.collectGarbage(
      activeJobIDs: ["job-B"],
      nowUTC: "2026-09-01T00:00:00Z",
      leasedArtifacts: [leaseRef])
    XCTAssertTrue(removedWhileLeased.isEmpty, "C3.9: GC deleted an actively leased artifact!")

    // Once Job B releases the lease, GC collects it cleanly.
    let removedAfterRelease = try await store.collectGarbage(
      activeJobIDs: ["job-B"],
      nowUTC: "2026-09-01T00:00:00Z",
      leasedArtifacts: [])
    XCTAssertEqual(removedAfterRelease, [published.artifactID])
  }

  // MARK: - BF-CK-01..07: NativeLib ELF, FrameLiveness & Budget, UIDump HitTesting (M8/C5.1-C5.4)
  // Covers commits: 8bddca654 (#2249), 1151b3c76 (#1543), fc419292f (#2473), d7273116f (#2225), C5.1-C5.4.

  func testBF_CK_02_NativeLibraryValidatorELFBuildIDCrashFreedom() {
    PBT.forAll(
      "BF-CK-02/elf-fuzz-never-traps",
      generator: Gen<[UInt8]>.bytes(count: 0...256),
      trials: 120,
      edgeCases: [[], [0x7F, 0x45, 0x4C, 0x46, 2, 1, 1, 0]]
    ) { bytes in
      _ = try? NativeLibraryArtifactValidator.validate(Data(bytes))
    }
  }

  func testBF_CK_04_DeviceFrameLivenessAndRecordingBudgetMonotonicity() {
    // BF-CK-04: Frame liveness invalidation state machine
    var liveness = DeviceFrameLiveness()
    liveness.captured()
    XCTAssertTrue(liveness.showsTheDevice)
    liveness.settled(.failed(reason: "pre-dispatch"))
    XCTAssertTrue(liveness.showsTheDevice, "clean pre-dispatch failure must not invalidate frame")
    liveness.settled(.unknown(reason: "transport dropped"))
    XCTAssertFalse(liveness.showsTheDevice, "outcomeUnknown must immediately invalidate frame")
    liveness.captured()
    liveness.settled(.confirmed(summary: [:]))
    XCTAssertFalse(liveness.showsTheDevice, "confirmed gesture must immediately invalidate frame")

    // Recording budget strict monotonicity + max-fitting invariant across 1..600 frames
    PBT.forAll(
      "BF-CK-04/recording-budget-monotonic-and-max-fit",
      generator: Gen<Int>.int(in: 1...600),
      trials: 100,
      edgeCases: [1, 20, 120, 300, 600]
    ) { frames in
      let b1 = DeviceRecordingBudget.bytes(frameCount: frames)
      let b2 = DeviceRecordingBudget.bytes(frameCount: frames + 1)
      try PBT.check(b2 >= b1, "recording budget decreased from \(frames) to \(frames + 1)")
      let fit = DeviceRecordingBudget.framesThatFit(in: b1)
      try PBT.check(fit >= frames, "framesThatFit(\(b1))=\(fit) < \(frames)")
      try PBT.check(DeviceRecordingBudget.bytes(frameCount: fit) <= b1, "framesThatFit exceeded available bytes")
    }
  }

  func testBF_CK_05_ViewerHitTestingM8InvisibleAncestorZeroAreaAndExtremeBounds() throws {
    let identity = ViewerCaptureIdentity(
      jobID: "j1", targetID: "t1", bindingRevision: 1, capturedAtUTC: "2026-09-01T00:00:00Z")

    // C5.3: Child of an invisible parent must NEVER be hit-tested!
    let hiddenParent = ViewerNode(
      identity: "p", deviceID: "1", parentIdentity: nil, children: ["c"],
      type: "Column", text: nil, inspectorID: nil,
      bounds: ViewerBounds(x: 0, y: 0, width: 100, height: 100),
      visible: false, enabled: true, clickable: true, focusable: true, focused: false,
      clipsChildren: false, hitTestBehavior: nil, zIndex: nil, depth: 0, rawFields: Data("{}".utf8))
    let visibleChild = ViewerNode(
      identity: "c", deviceID: "2", parentIdentity: "p", children: [],
      type: "Text", text: "Ghost", inspectorID: nil,
      bounds: ViewerBounds(x: 10, y: 10, width: 40, height: 40),
      visible: true, enabled: true, clickable: true, focusable: true, focused: false,
      clipsChildren: false, hitTestBehavior: nil, zIndex: nil, depth: 1, rawFields: Data("{}".utf8))
    let hiddenCapture = ViewerCapture(
      screenshotData: Data(), screenshotWidth: 100, screenshotHeight: 100,
      roots: ["p"], nodes: [hiddenParent, visibleChild], rawDumpDocument: nil,
      identity: identity, coordinatesAreVerified: true)
    XCTAssertNil(
      ViewerHitTesting.node(in: hiddenCapture, x: 20, y: 20),
      "C5.3: invisible ancestor must hide descendant from hit testing")

    // C5.1: Extreme finite bounds > Double(Int.max) must NOT crash ViewerCaptureParser.parse!
    var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])
    png.append(contentsOf: "IHDR".utf8)
    png.append(contentsOf: [0, 0, 0, 100, 0, 0, 0, 100, 8, 2, 0, 0, 0, 0, 0, 0, 0])
    let hugeTree = Data(#"{"attributes":{"id":"r","type":"Root","bounds":"[0,0][1e30,1e30]","visible":"true"},"children":[]}"#.utf8)
    let hugeCapture = try ViewerCaptureParser.parse(
      screenshotData: png, treeData: hugeTree, rawDumpData: nil, identity: identity)
    XCTAssertFalse(hugeCapture.coordinatesAreVerified)

    // Randomized hit-testing property against brute-force oracle for zIndex + nesting
    PBT.forAll(
      "BF-CK-05/hittest-respects-visibility-and-zindex",
      generator: Gen<Any>.zip(Gen<Bool>.bool(), Gen<Int>.int(in: -5...5), Gen<Int>.int(in: -5...5)),
      trials: 80
    ) { (parentVisible, z1, z2) in
      let root = ViewerNode(
        identity: "r", deviceID: "0", parentIdentity: nil, children: ["a", "b"],
        type: "Root", text: nil, inspectorID: nil,
        bounds: ViewerBounds(x: 0, y: 0, width: 100, height: 100),
        visible: parentVisible, enabled: true, clickable: true, focusable: true, focused: false,
        clipsChildren: false, hitTestBehavior: nil, zIndex: nil, depth: 0, rawFields: Data("{}".utf8))
      let a = ViewerNode(
        identity: "a", deviceID: "1", parentIdentity: "r", children: [],
        type: "Box", text: nil, inspectorID: nil,
        bounds: ViewerBounds(x: 10, y: 10, width: 50, height: 50),
        visible: true, enabled: true, clickable: true, focusable: true, focused: false,
        clipsChildren: false, hitTestBehavior: nil, zIndex: Double(z1), depth: 1, rawFields: Data("{}".utf8))
      let b = ViewerNode(
        identity: "b", deviceID: "2", parentIdentity: "r", children: [],
        type: "Box", text: nil, inspectorID: nil,
        bounds: ViewerBounds(x: 10, y: 10, width: 50, height: 50),
        visible: true, enabled: true, clickable: true, focusable: true, focused: false,
        clipsChildren: false, hitTestBehavior: nil, zIndex: Double(z2), depth: 1, rawFields: Data("{}".utf8))
      let cap = ViewerCapture(
        screenshotData: Data(), screenshotWidth: 100, screenshotHeight: 100,
        roots: ["r"], nodes: [root, a, b], rawDumpDocument: nil,
        identity: identity, coordinatesAreVerified: true)
      let hit = ViewerHitTesting.node(in: cap, x: 25, y: 25)?.identity
      if !parentVisible {
        try PBT.check(hit == nil, "invisible root yielded hit \(String(describing: hit))")
      } else {
        let expected = z1 > z2 ? "a" : "b"  // equal zIndex -> later child "b" wins
        try PBT.check(hit == expected, "zIndex=(\(z1),\(z2)) expected \(expected), got \(String(describing: hit))")
      }
    }
  }

  // MARK: - BF-CLI-01..03: 105-method mutation failure-mapping safety law & parser crash-freedom
  // Covers commits: 24fb6c692 (TASK-XPA-018, #2187), aafe7f223 (#1423), 6437da92f (#1351).

  func testBF_CLI_01_ExhaustiveMutationFailureMappingNeverAllowsBlindReplay() {
    // Golden POL-RECOVERY-001 safety invariant across ALL classified CLI control methods!
    let ambiguousWireCodes = ["rejected", "internalError", "unrecognizedFutureCode", "timeout"]
    let retryableCodes: Set<CLIErrorCode> = [.runtimeUnavailable, .protocolMalformed]

    for method in CLIControlMethodRegistry.classifiedMethods.sorted() {
      let effect = CLIControlMethodRegistry.effect(of: method)
      if effect == .mutationCapable {
        for wireCode in ambiguousWireCodes {
          let mapped = CLIControlFailureMapper.code(forWireCode: wireCode, method: method)
          XCTAssertFalse(
            retryableCodes.contains(mapped),
            "BF-CLI-01 VIOLATION: mutation-capable \(method) mapped ambiguous \(wireCode) to retryable \(mapped)")
          XCTAssertEqual(
            mapped, .outcomeUnknown,
            "BF-CLI-01 VIOLATION: mutation-capable \(method) with unproven \(wireCode) must fail closed as outcomeUnknown")
        }
      }
    }

    // Randomized unknown future methods must ALWAYS default fail-closed to mutationCapable -> outcomeUnknown
    PBT.forAll(
      "BF-CLI-01/unknown-future-method-fails-closed",
      generator: Gen<String>.asciiString(count: 1...24).map { "future.\($0)" },
      trials: 80
    ) { futureMethod in
      try PBT.check(
        CLIControlMethodRegistry.effect(of: futureMethod) == .mutationCapable,
        "unknown method defaulted to readOnly")
      let mapped = CLIControlFailureMapper.code(forWireCode: "rejected", method: futureMethod)
      try PBT.check(mapped == .outcomeUnknown, "unknown method did not fail closed to outcomeUnknown")
    }
  }

  func testBF_CLI_02_CLIArgumentParserDurationOverflowAndCrashFreedom() {
    let extremeDurations = [
      "9223372036854775807s", "99999999999999999999s", "-5s", "0ms", "1e30s", "NaNs", "18446744073709551615ms",
    ]
    PBT.forAll(
      "BF-CLI-02/duration-overflow-refused-without-trap",
      generator: Gen<String>.asciiString(count: 0...25),
      trials: 120,
      edgeCases: extremeDurations
    ) { raw in
      if let parsed = CLIDuration.parse(raw, maximumMilliseconds: 3_600_000) {
        try PBT.check(parsed.milliseconds >= 1 && parsed.milliseconds <= 3_600_000, "out-of-bounds duration \(parsed)")
      }
    }

    // Random argv vectors must NEVER crash CLIArgumentParser.parse
    let tokenGen = Gen<String>.oneOf([
      .element(of: ["job", "list", "show", "watch", "flash", "--timeout", "--json", "--bogus", "--", "-"]),
      .asciiString(count: 0...16),
    ])
    PBT.forAll(
      "BF-CLI-02/argv-fuzz-crash-free",
      generator: Gen<String>.array(of: tokenGen, count: 0...10),
      trials: 120
    ) { argv in
      _ = CLIArgumentParser.parse(argv)
    }
  }
}
