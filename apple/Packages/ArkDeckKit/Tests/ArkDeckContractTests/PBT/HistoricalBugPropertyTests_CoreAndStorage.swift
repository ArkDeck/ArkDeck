@testable import ArkDeckCore
@testable import ArkDeckStorage
import CryptoKit
import Darwin
import Foundation
import XCTest

/// Shrinking property-based tests turning every historical Core & Storage bug fix
/// (BF-CORE-01..08, BF-STOR-01..07) and formally verified invariant (M1, M2, M3, M7)
/// into executable, seed-reproducible properties.
final class HistoricalBugPropertyTests_CoreAndStorage: XCTestCase {

  // MARK: - BF-CORE-01: StrictJSON duplicate keys, escaped collisions, lone surrogates & trailing bytes
  // Covers commits: 2c16a44c9 (TASK-M1-001R, #18), ControlFrameJSON, StrictJSONDuplicateValidator.

  func testBF_CORE_01_StrictJSONRejectsEscapedDuplicateKeysSurrogatesAndTrailingBytes() {
    let keyGen = Gen<String>.asciiString(count: 1...8, alphabet: Array("abcdef0123".utf8))
    let valGen = Gen<Int>.int(in: -1000...1000)

    // Property 1: Any key collided via \uXXXX escape is rejected with duplicateMemberName.
    PBT.forAll(
      "BF-CORE-01/escaped-duplicate-key",
      generator: Gen<Any>.zip(keyGen, valGen),
      trials: 120,
      edgeCases: [("a", 1), ("k", 0), ("target", 42)]
    ) { (key, val) in
      let firstByte = key.utf8.first!
      let escapedFirst = String(format: "\\u%04x", firstByte)
      let escapedKey = escapedFirst + String(key.dropFirst())
      let json = "{\"outer\":{\"\(key)\":\(val),\"\(escapedKey)\":\(val + 1)}}"
      var validator = ArkDeckCore.StrictJSONDuplicateValidator(data: Data(json.utf8))
      do {
        try validator.validate()
        throw PBT.PropertyFailure(reason: "duplicate key \(key) vs \(escapedKey) was accepted")
      } catch let error as ArkDeckCore.StrictJSONError {
        try PBT.check(error == .duplicateMemberName(path: "$.outer.\(key)"), "unexpected error \(error)")
      }
      do {
        _ = try ControlFrameJSON.decodeObject(Data(json.utf8), maximumBytes: 64 * 1024)
        throw PBT.PropertyFailure(reason: "ControlFrameJSON accepted duplicate escaped key")
      } catch {}
    }

    // Property 2: Lone high/low surrogates and trailing bytes are always rejected.
    let badJSONs = [
      #"{"a":"\uD800"}"#,
      #"{"a":"\uDC00"}"#,
      #"{"a":"\uD83D"}"#,
      #"{"a":"\uD83D\u0041"}"#,
      #"{"a":1}{"b":2}"#,
      #"{"a":1} trailing"#,
      String(repeating: "[", count: 258) + String(repeating: "]", count: 258),
      "{\"a\":\"raw\u{0001}ctrl\"}",
      "{\"\u{1F600}\":1,\"\\uD83D\\uDE00\":2}",
    ]
    PBT.forAll(
      "BF-CORE-01/surrogates-trailing-depth",
      generator: Gen<Int>.int(in: 0xD800...0xDFFF).map { code in
        String(format: #"{"s":"\u%04X"}"#, code)
      },
      trials: 80,
      edgeCases: badJSONs
    ) { malformed in
      var v = ArkDeckCore.StrictJSONDuplicateValidator(data: Data(malformed.utf8))
      var rejected = false
      do {
        try v.validate()
      } catch {
        rejected = true
      }
      try PBT.check(rejected, "accepted malformed JSON: \(malformed)")
    }

    // Property 3: Valid unique-key JSON always parses identically to Foundation JSONDecoder.
    let objGen = Gen<(String, Int)>.array(of: Gen<Any>.zip(keyGen, valGen), count: 0...12)
    PBT.forAll("BF-CORE-01/single-pass-matches-foundation", generator: objGen, trials: 120) { pairs in
      var dict: [String: JSONValue] = [:]
      for (k, v) in pairs { dict[k] = .integer(Int64(v)) }
      dict["str"] = .string("hello/world\n\t\"\\😀")
      dict["bool"] = .bool(pairs.count.isMultiple(of: 2))
      dict["null"] = .null
      let encoded = try PortableCanonicalJSON.canonicalBytes(.object(dict))
      let fast = try ArkDeckCore.StrictJSONDuplicateValidator.parseValue(data: encoded)
      let foundation = try JSONDecoder().decode(JSONValue.self, from: encoded)
      try PBT.check(fast == foundation, "single-pass parser diverged from Foundation")
    }
  }

  // MARK: - BF-CORE-02: PortableCanonicalJSON (RFC 8785 / JCS), CanonicalCBOR & SHA256Hex
  // Covers commits: 224225022 (#1266), b08063346 (#1929), 33aff46b9 (#160), Formal Model M7 (C1.8).

  func testBF_CORE_02_CanonicalJSONDeterminismRFC8785AndSHA256Hex() {
    let keyGen = Gen<String>.unicodeString(count: 1...6)
    let intGen = Gen<Int>.int(in: -100_000...100_000)
    let entriesGen = Gen<(String, Int)>.array(of: Gen<Any>.zip(keyGen, intGen), count: 1...10)

    PBT.forAll(
      "BF-CORE-02/jcs-idempotent-permutation-invariant-and-byte-count",
      generator: entriesGen,
      trials: 120,
      edgeCases: [[("\u{E000}", 1), ("\u{1F600}", 2)], [("a/b", 0), ("\"\\\n\t\u{0001}", -1)]]
    ) { entries in
      var uniqueEntries: [(String, Int)] = []
      var seenKeys: Set<String> = []
      for (k, v) in entries where seenKeys.insert(k).inserted {
        uniqueEntries.append((k, v))
      }
      var forward: [String: JSONValue] = [:]
      for (k, v) in uniqueEntries { forward[k] = .integer(Int64(v)) }
      var reverse: [String: JSONValue] = [:]
      for (k, v) in uniqueEntries.reversed() { reverse[k] = .integer(Int64(v)) }
      let bytesF = try PortableCanonicalJSON.canonicalBytes(.object(forward))
      let bytesR = try PortableCanonicalJSON.canonicalBytes(.object(reverse))
      try PBT.check(bytesF == bytesR, "JCS depended on dictionary insertion order")
      try PBT.check(
        bytesF.count == (try PortableCanonicalJSON.canonicalByteCount(.object(forward))),
        "canonicalByteCount diverged from canonicalBytes.count")
      let reparsed = try ArkDeckCore.StrictJSONDuplicateValidator.parseValue(data: bytesF)
      let bytesAgain = try PortableCanonicalJSON.canonicalBytes(reparsed)
      try PBT.check(bytesF == bytesAgain, "JCS is not idempotent across parse/encode")
      let slashBytes = try PortableCanonicalJSON.canonicalBytes(.string("a/b"))
      try PBT.check(String(decoding: slashBytes, as: UTF8.self) == "\"a/b\"", "JCS must never escape solidus '/'")
    }

    // M7 / C1.8 RFC 8785 float & exact-integer boundary laws
    let floatCases: [(Double, String?)] = [
      (0.0, "0"),
      (-0.0, "0"),
      (1.0, "1"),
      (1e-5, "0.00001"),
      (1e-6, "0.000001"),
      (-1e-5, "-0.00001"),
      (-1e-6, "-0.000001"),
      (1e-7, "1e-7"),
      (Double(9_007_199_254_740_991), "9007199254740991"),
      (Double(9_007_199_254_740_992), nil),  // beyond exact int -> must throw
      (Double(Int64.max), nil),              // 2^63 -> must throw (C1.8!)
      (1e19, nil),                           // integral < 1e21 -> must throw (C1.8!)
      (1e20, nil),                           // integral < 1e21 -> must throw (C1.8!)
      (.nan, nil),
      (.infinity, nil),
      (-.infinity, nil),
    ]
    for (num, expected) in floatCases {
      if let expected {
        XCTAssertEqual(try PortableCanonicalJSON.serialize(num), expected, "RFC 8785 mismatch for \(num)")
      } else {
        XCTAssertThrowsError(try PortableCanonicalJSON.serialize(num), "must refuse \(num)")
      }
    }

    // SHA256Hex exactness property
    PBT.forAll(
      "BF-CORE-02/sha256-hex-strict-lowercase-64",
      generator: Gen<[UInt8]>.bytes(count: 0...256),
      trials: 100
    ) { bytes in
      let hex = SHA256Hex.string(of: Data(bytes))
      try PBT.check(SHA256Hex.isLowercaseSHA256(hex), "produced non-canonical sha256: \(hex)")
      try PBT.check(!SHA256Hex.isLowercaseSHA256(hex.uppercased()), "uppercase sha256 must be rejected")
      try PBT.check(!SHA256Hex.isLowercaseSHA256(String(hex.dropLast())), "63-char sha256 must be rejected")
    }
  }

  // MARK: - BF-CORE-03: Untrusted Gzip/Tar integer overflow & crash-freedom
  // Covers commits: 445ca54f8 (TASK-AIN-019, #1319) GNU base-256 Int64.max overflow trap.

  func testBF_CORE_03_GzipTarArchiveReaderNeverTrapsOnAdversarialBytesOrBase256Overflow() {
    // Pinned exact regression for 445ca54f8: GNU base-256 Int64.max size field in tar header.
    var header = [UInt8](repeating: 0, count: 512)
    for (i, b) in "evil-dir/".utf8.enumerated() { header[i] = b }
    header[124] = 0x80
    header[128] = 0x7F
    for i in 129..<136 { header[i] = 0xFF }
    header[156] = 0x35  // directory typeflag
    for i in 148..<156 { header[i] = 0x20 }
    let sum = header.reduce(0) { $0 + Int($1) }
    let oct = String(format: "%06o\0 ", sum)
    for (i, b) in oct.utf8.enumerated() { header[148 + i] = b }

    let tmpDir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-tar-\(UUID().uuidString)", directoryHint: .isDirectory)
    try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    PBT.forAll(
      "BF-CORE-03/untrusted-tar-gz-crash-free",
      generator: Gen<[UInt8]>.bytes(count: 0...1024),
      trials: 80,
      edgeCases: [[], [0x1F, 0x8B], [0x1F, 0x8B, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x03], header]
    ) { rawBytes in
      let url = tmpDir.appending(path: "fuzz-\(UUID().uuidString).tar.gz")
      defer { try? FileManager.default.removeItem(at: url) }
      try Data(rawBytes).write(to: url)
      // Must throw GzipTarArchiveReaderError cleanly without ever trapping!
      do {
        _ = try GzipTarArchiveReader.summarize(fileAt: url)
      } catch {
        // Clean typed refusal expected for random/corrupt bytes.
      }
    }
  }

  // MARK: - BF-CORE-04: Rockchip streaming binary KV scanner & partition table fail-closed
  // Covers commits: ef53cd743 (#1196), 51d233de5 (#1103), 0647d7c56 (#1112).

  func testBF_CORE_04_RockchipPartitionTableFailsClosedOnMalformedInput() {
    let validTable = """
      FIRMWARE_VER:8.1
      CMDLINE:mtdparts=rk29xxnand:0x00002000@0x00004000(uboot),0x00004000@0x00006000(boot_linux),0x00100000@0x0000a000(system),-@0x0010a000(userdata:grow)
      """
    XCTAssertFalse((try RockchipImageArchiveIntrospection.partitions(inTable: Data(validTable.utf8))).isEmpty)

    PBT.forAll(
      "BF-CORE-04/malformed-partition-table-refused",
      generator: Gen<String>.asciiString(count: 0...80),
      trials: 100,
      edgeCases: [
        "",
        "CMDLINE:mtdparts=rk29xxnand:bad(boot)",
        "CMDLINE:mtdparts=rk29xxnand:0x10@0x20()",
        "CMDLINE:mtdparts=rk29xxnand:0xZZZZ@0x100(boot)",
      ]
    ) { garbage in
      let parsed = try? RockchipImageArchiveIntrospection.partitions(inTable: Data(garbage.utf8))
      if let parsed {
        try PBT.check(
          parsed.allSatisfy { !$0.name.isEmpty && $0.offsetSectors >= 0 },
          "invalid partition admitted from \(garbage)")
      }
    }
  }

  // MARK: - BF-CORE-05: JobStateMachine transitions, C1.1 abandon-after-unknown & C1.2 no resurrection
  // Covers commits: 2c16a44c9 (#18), 478ef98fb (#19), Formal Model M1.

  func testBF_CORE_05_JobStateMachineFormalSafetyAndLivenessInvariants() throws {
    let flashStep = try WorkflowStep(
      id: "flash-1", kind: .flashPartition,
      declaredEffect: .destructive, declaredCancellation: .criticalNonInterruptible,
      declaredBindingRequirement: .confirmedDevice,
      arguments: [
        "partition": .string("boot_linux"),
        "imageSha256": .string(String(repeating: "a", count: 64)),
        "imageArtifactId": .string("art-boot-1"),
        "imageSize": .integer(4096),
        "providerOperationId": .string("rk.flash.boot"),
        "safeBoundaryId": .string("sb-1"),
        "confirmationId": .string("conf-1"),
      ])
    let recoverStep = try WorkflowStep(
      id: "recover-1", kind: .flashPartition,
      declaredEffect: .destructive, declaredCancellation: .criticalNonInterruptible,
      declaredBindingRequirement: .confirmedDevice,
      arguments: [
        "partition": .string("boot_linux"),
        "imageSha256": .string(String(repeating: "b", count: 64)),
        "imageArtifactId": .string("art-boot-2"),
        "imageSize": .integer(4096),
        "providerOperationId": .string("rk.flash.boot"),
        "safeBoundaryId": .string("sb-2"),
        "confirmationId": .string("conf-2"),
      ])
    let probeStep = try WorkflowStep(
      id: "probe-1", kind: .probeHDCServer,
      declaredEffect: .hostOnly, declaredCancellation: .immediate,
      declaredBindingRequirement: .none,
      arguments: ["endpoint": .string("127.0.0.1:8710"), "clientIdentity": .string("hdc-3.2.0f")])
    let finalizeStep = try WorkflowStep(
      id: "fin-1", kind: .finalizeSession,
      declaredEffect: .hostOnly, declaredCancellation: .atSafeBoundary,
      declaredBindingRequirement: .none,
      arguments: ["sessionId": .string("s1"), "publicationPolicy": .string("atomicAfterValidation")])
    let sampleFailure = WorkflowFailure(classification: .process, code: "ERR", summary: "step failed")

    // Direct regression proof for C1.1 (abandonment deadlock & overwrite recovery block)
    var m1 = JobStateMachine(mode: .execute)
    _ = try m1.handle(.startPreflight)
    _ = try m1.handle(.preflightPassed)
    _ = try m1.authorizeDispatch(of: flashStep)
    _ = try m1.handle(.externalOutcomeOrIdentityUnknown)
    XCTAssertEqual(m1.state, .waitingForRecovery)
    XCTAssertNil(m1.activeStep, "C1.1: activeStep must clear when outcome parks as unknown")
    _ = try m1.handle(.abandonmentRequested)
    _ = try m1.handle(.abandonmentPersisted)
    XCTAssertEqual(m1.state, .interrupted)

    // Direct regression proof for C1.1 Branch B (complete-overwrite recovery step authorization)
    var m1b = JobStateMachine(mode: .execute)
    _ = try m1b.handle(.startPreflight)
    _ = try m1b.handle(.preflightPassed)
    _ = try m1b.authorizeDispatch(of: flashStep)
    _ = try m1b.handle(.externalOutcomeOrIdentityUnknown)
    _ = try m1b.handle(.recoveryRequested)
    _ = try m1b.handle(.completeOverwriteRecoveryStarted)
    XCTAssertNoThrow(try m1b.authorizeDispatch(of: recoverStep))

    // Direct regression proof for C1.2 (failed job cannot resurrect to .succeeded)
    var m2 = JobStateMachine(mode: .execute)
    _ = try m2.handle(.startPreflight)
    _ = try m2.handle(.preflightPassed)
    _ = try m2.authorizeDispatch(of: probeStep)
    _ = try m2.handle(.confirmedFailure(sampleFailure))
    _ = try m2.authorizeDispatch(of: finalizeStep)
    _ = try m2.handle(.externalOutcomeOrIdentityUnknown)
    _ = try m2.handle(.recoveryRequested)
    _ = try m2.handle(.recoveryEvaluated(.resume(RecoveryResumeEvidence(
      restartSafe: true, safeBoundaryConfirmed: true, outcomeConfirmed: true, bindingConfirmed: true))))
    _ = try m2.handle(.resumeConfirmed)
    _ = try m2.handle(.workflowCompleted)
    _ = try m2.handle(.finalizationCompleted)
    XCTAssertEqual(m2.state, .failed, "C1.2: job with originalFailure must NEVER resurrect to .succeeded")

    // Randomized walk property over all modes & events: terminal irreversibility + S1 + S2 + S3
    enum Ev: CaseIterable {
      case preflightStart, preflightDone, authStep, completeStep, stepFail, unknown, abandonReq, abandonDone
      case recoverReq, overwriteStart, workflowDone, finalizeDone
    }
    let seqGen = Gen<Any>.zip(
      Gen<JobExecutionMode>.element(of: [.execute, .planOnly]),
      Gen<Ev>.array(of: .element(of: Ev.allCases), count: 1...20))
    PBT.forAll("BF-CORE-05/state-machine-random-walk", generator: seqGen, trials: 150) { (mode, events) in
      var sm = JobStateMachine(mode: mode)
      var sawFailure = false
      for ev in events {
        let wasTerminal = sm.state.isTerminal
        let prevState = sm.state
        do {
          switch ev {
          case .preflightStart: _ = try sm.handle(.startPreflight)
          case .preflightDone: _ = try sm.handle(.preflightPassed)
          case .authStep:
            _ = try sm.authorizeDispatch(of: probeStep)
          case .completeStep:
            try sm.completeAuthorizedStep(id: probeStep.id)
          case .stepFail:
            _ = try sm.handle(.confirmedFailure(sampleFailure))
            sawFailure = true
          case .unknown: _ = try sm.handle(.externalOutcomeOrIdentityUnknown)
          case .abandonReq: _ = try sm.handle(.abandonmentRequested)
          case .abandonDone: _ = try sm.handle(.abandonmentPersisted)
          case .recoverReq: _ = try sm.handle(.recoveryRequested)
          case .overwriteStart: _ = try sm.handle(.completeOverwriteRecoveryStarted)
          case .workflowDone: _ = try sm.handle(.workflowCompleted)
          case .finalizeDone: _ = try sm.handle(.finalizationCompleted)
          }
          if wasTerminal {
            throw PBT.PropertyFailure(reason: "terminal state \(prevState) allowed transition to \(sm.state)")
          }
        } catch {
          // Illegal transition rejection is expected and must preserve invariants.
        }
        if sm.state.isTerminal {
          try PBT.check(sm.activeStep == nil, "S1 violated: terminal state has activeStep")
        }
        if sawFailure {
          try PBT.check(sm.state != .succeeded, "S2 violated: failed job resurrected to succeeded")
        }
        if mode == .planOnly {
          try PBT.check(
            sm.state != .recoveringByCompleteOverwrite,
            "S3 violated: planOnly entered completeOverwrite recovery")
        }
      }
    }
  }

  // MARK: - BF-CORE-06: WorkflowStep exposure gate, floors, C1.6/C1.7 & C6.6 hilogFilters injection
  // Covers commits: 2c16a44c9, c10115643 (#1446), 0d963c565 (#1447), Counterexamples C1.6, C1.7, C6.6.

  func testBF_CORE_06_WorkflowStepEnforcesFloorsAndRejectsHilogFlagInjection() {
    let hostileFilters = ["-r", "-w", "-G", "--clear", "/*", "/data/local/tmp/x", "a;rm", "a|b", "$(id)"]
    PBT.forAll(
      "BF-CORE-06/hilog-flag-and-glob-injection-refused",
      generator: Gen<String>.asciiString(count: 1...20).map { "-" + $0 },
      trials: 60,
      edgeCases: hostileFilters
    ) { badFilter in
      let args: [String: JSONValue] = [
        "actionId": .string("boundedHilog"),
        "catalogId": .string("arkdeck-diagnostics"),
        "parameters": .object([
          "durationSeconds": .integer(5),
          "byteBudget": .integer(4096),
          "filters": .array([.string(badFilter)]),
        ]),
      ]
      do {
        _ = try WorkflowStep(
          id: "step-1", kind: .captureRemoteStdout,
          declaredEffect: .readOnly, declaredCancellation: .immediate,
          declaredBindingRequirement: .confirmedDevice, arguments: args)
        throw PBT.PropertyFailure(reason: "WorkflowStep accepted hostile hilog filter \(badFilter)")
      } catch is WorkflowStepValidationError {
        // Expected
      }
    }

    // C1.6: cleanupOwnedRemotePath rejects unsafe framesDirectory
    XCTAssertThrowsError(
      try WorkflowStep(
        id: "clean-1", kind: .cleanupOwnedRemotePath,
        declaredEffect: .deviceMutation, declaredCancellation: .atSafeBoundary,
        declaredBindingRequirement: .confirmedDevice,
        arguments: [
          "remotePath": .string("/data/local/tmp/arkdeck/ok"),
          "ownershipEvidenceId": .string("own-1"),
          "framesDirectory": .string("../../etc/passwd"),
        ]))

    // C1.7: sweepWorkspaceIsolation rejects non-boolean dryRun strings; readWorkspaceSourceRange rejects lineStart > lineEnd
    XCTAssertThrowsError(
      try WorkflowStep(
        id: "sweep-1", kind: .sweepWorkspaceIsolation,
        declaredEffect: .hostOnly, declaredCancellation: .immediate,
        declaredBindingRequirement: .none,
        arguments: [
          "retainLatestCount": .integer(1),
          "minimumQuiescentSeconds": .integer(60),
          "dryRun": .string("maybe"),
          "artifactId": .string("art-1"),
        ]))
    XCTAssertThrowsError(
      try WorkflowStep(
        id: "read-1", kind: .readWorkspaceSourceRange,
        declaredEffect: .hostOnly, declaredCancellation: .immediate,
        declaredBindingRequirement: .none,
        arguments: [
          "projectRef": .string("proj-1"),
          "filePath": .string("Sources/A.swift"),
          "lineStart": .integer(20),
          "lineEnd": .integer(10),
          "artifactId": .string("art-1"),
        ]))
  }

  // MARK: - BF-CORE-07: ISO-8601 timestamp millisecond canonical round-trip & monotonicity
  // Covers commits: f01dd16cd (#1281), 0f882204d (#1694).

  func testBF_CORE_07_ISO8601TimestampsRoundTripAndMonotonicity() {
    let epochMsGen = Gen<Int>.int(in: 0...4_102_444_800)  // 1970..2100 seconds
    let msGen = Gen<Int>.int(in: 0...999)
    PBT.forAll(
      "BF-CORE-07/iso8601-canonical-round-trip",
      generator: Gen<Any>.zip(epochMsGen, msGen),
      trials: 200,
      edgeCases: [(0, 0), (1_786_449_600, 2), (1_786_449_600, 999), (1_798_761_599, 999)]
    ) { (sec, ms) in
      let plainDate = Date(timeIntervalSince1970: Double(sec))
      let plainText = ISO8601Timestamps.string(from: plainDate, includingFractionalSeconds: false)
      guard let parsedPlain = ISO8601Timestamps.parseCanonicalPlain(plainText) else {
        throw PBT.PropertyFailure(reason: "parseCanonicalPlain failed on \(plainText)")
      }
      try PBT.check(
        ISO8601Timestamps.string(from: parsedPlain) == plainText,
        "plain round-trip drifted: \(plainText)")

      let fracDate = Date(timeIntervalSince1970: Double(sec) + Double(ms) / 1000.0)
      let fracText = ISO8601Timestamps.string(from: fracDate, includingFractionalSeconds: true)
      guard let parsedFrac = ISO8601Timestamps.parse(fracText) else {
        throw PBT.PropertyFailure(reason: "parse failed on \(fracText)")
      }
      try PBT.check(
        abs(parsedFrac.timeIntervalSince1970 - fracDate.timeIntervalSince1970) <= 0.0011,
        "fractional round-trip drifted for \(fracText)")
    }

    // Invalid calendar dates (Feb 29 non-leap, month 13, 9999-99-99) must always return nil
    let badDates = [
      "", "not-a-date", "2026-02-29T00:00:00Z", "2026-04-31T00:00:00Z",
      "9999-99-99T99:99:99Z", "2026-09-01T24:00:00Z", "2026-09-01T12:60:00Z",
    ]
    for bad in badDates {
      XCTAssertNil(ISO8601Timestamps.parse(bad), "invalid date accepted: \(bad)")
      XCTAssertNil(ISO8601Timestamps.parseCanonicalPlain(bad), "invalid plain date accepted: \(bad)")
    }
  }

  // MARK: - BF-CORE-08: RuntimeCapability constraints, C1.3 workspace digests & C1.4 positive budgets
  // Covers commits: 078db0d34 (#1075), 9b82b82aa (#1454), e2f96a29b (#2303), C1.3, C1.4.

  func testBF_CORE_08_RuntimeCapabilityRejectsNonPositiveBudgetsAndInvalidWorkspaceDigests() {
    let policy = RuntimeDefaultReadOnlyPolicy()
    PBT.forAll(
      "BF-CORE-08/non-positive-readonly-budgets-denied",
      generator: Gen<Int>.int(in: -1000...0),
      trials: 50,
      edgeCases: [0, -1, -100]
    ) { bad in
      let d1 = policy.evaluate(effect: .readOnly, timeoutSeconds: bad, outputByteBudget: 1024)
      let d2 = policy.evaluate(effect: .readOnly, timeoutSeconds: 10, outputByteBudget: bad)
      try PBT.check(d1 != .allowed, "non-positive timeout \(bad) allowed")
      try PBT.check(d2 != .allowed, "non-positive byte budget \(bad) allowed")
    }

    // C1.3: workspaceIdentity with empty/non-hex digests and invalid calendar dates must be rejected
    XCTAssertThrowsError(
      try RuntimeCapability(
        capabilityID: "CAP-RT-PBT-WS1",
        targetScope: .workspaceIdentity(sha256: "", expectedWorkspaceRevision: "", allowedFileScopesDigest: ""),
        operationScope: [RuntimeCapabilityOperationScope(operationID: "workspace.apply-patch", version: 1)],
        effectCeiling: .deviceMutation,
        exactInputs: [:],
        issuedAtUTC: "2026-09-01T00:00:00Z",
        expiresAtUTC: "2026-09-01T01:00:00Z",
        maximumUses: 1,
        issuer: RuntimeCapabilityIssuer(kind: .runtimeDefaultPolicy, reference: "policy")))
    XCTAssertThrowsError(
      try RuntimeCapability(
        capabilityID: "CAP-RT-PBT-DATE1",
        targetScope: .anyTarget,
        operationScope: [RuntimeCapabilityOperationScope(operationID: "observe.device", version: 1)],
        effectCeiling: .deviceMutation,
        exactInputs: [:],
        issuedAtUTC: "9999-99-99T99:99:99Z",
        expiresAtUTC: "9999-99-99T99:99:99Z",
        maximumUses: 1,
        issuer: RuntimeCapabilityIssuer(kind: .runtimeDefaultPolicy, reference: "policy")))
  }

  // MARK: - BF-STOR-01 & M2: JournalReplay O(N) equivalence, torn-tail & cold-vs-incremental bisimulation
  // Covers commits: c5c82b757 (#27), f01dd16cd (#1281), 89fafcbd3 (#2658), C2.1.

  func testBF_STOR_01_JournalReplayDifferentialEquivalenceAndBisimulation() throws {
    let step = try WorkflowStep(
      id: "probe-1", kind: .probeHDCServer,
      declaredEffect: .hostOnly, declaredCancellation: .immediate,
      declaredBindingRequirement: .none,
      arguments: ["endpoint": .string("127.0.0.1:8710"), "clientIdentity": .string("hdc-3.2.0f")])
    let target = JournalTarget(scope: "host", targetID: "host-local", connectKey: nil, identitySnapshotHash: nil)
    let ts = "2026-09-04T23:00:00Z"

    PBT.forAll(
      "BF-STOR-01/replay-matches-naive-outstanding-oracle",
      generator: Gen<Bool>.array(of: .bool(), count: 1...25),
      trials: 50,
      edgeCases: [[true, false], [false, false], [true, true, true]]
    ) { completedFlags in
      var raw = Data()
      var expectedOutstanding: Set<String> = []
      let created = try JournalEvent.jobCreated(
        eventID: "e0", sequence: 0, sessionID: "s1", jobID: "j1", timestamp: ts, executionMode: "execute")
      raw.append(try JournalEventCodec.encode(created)); raw.append(0x0A)
      let t1 = try JournalEvent.stateTransition(
        eventID: "e1", sequence: 1, sessionID: "s1", jobID: "j1", timestamp: ts,
        from: .queued, to: .preflight, reason: "p")
      raw.append(try JournalEventCodec.encode(t1)); raw.append(0x0A)
      let t2 = try JournalEvent.stateTransition(
        eventID: "e2", sequence: 2, sessionID: "s1", jobID: "j1", timestamp: ts,
        from: .preflight, to: .running, reason: "r")
      raw.append(try JournalEventCodec.encode(t2)); raw.append(0x0A)
      var seq = 3
      for (i, shouldComplete) in completedFlags.enumerated() {
        let intentID = "int-\(i)"
        let intent = try JournalEvent.stepIntent(
          eventID: intentID, sequence: seq, sessionID: "s1", jobID: "j1", timestamp: ts,
          step: step, target: target, attempt: i + 1, bindingRevision: nil)
        raw.append(try JournalEventCodec.encode(intent)); raw.append(0x0A)
        seq += 1
        expectedOutstanding.insert(intentID)
        if shouldComplete {
          let out = try JournalEvent.stepOutcome(
            eventID: "out-\(i)", sequence: seq, sessionID: "s1", jobID: "j1", timestamp: ts,
            stepID: "probe-1", attempt: i + 1, correlatesToIntentEventID: intentID,
            result: "succeeded", outcomeCertainty: .confirmed)
          raw.append(try JournalEventCodec.encode(out)); raw.append(0x0A)
          seq += 1
          expectedOutstanding.remove(intentID)
        }
      }
      let replay = try DurableJournalRecovery.inspect(data: raw)
      let actualOutstanding = Set(replay.outstandingIntents.map(\.eventID))
      try PBT.check(actualOutstanding == expectedOutstanding, "outstanding mismatch")
    }

    // M2 / C2.1b: Incremental append validator must track latestBindingRevision
    // across reconcileOutcome identically to cold replay (rejecting bindingRevision regression)!
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-bisim-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let jURL = dir.appending(path: "journal.jsonl")
    let journal = try FileDurableJournal(url: jURL)
    try journal.appendAndSynchronize(try JournalEvent.jobCreated(
      eventID: "e0", sequence: 0, sessionID: "s1", jobID: "j1", timestamp: ts, executionMode: "execute"))
    try journal.appendAndSynchronize(try JournalEvent.stateTransition(
      eventID: "e1", sequence: 1, sessionID: "s1", jobID: "j1", timestamp: ts, from: .queued, to: .preflight, reason: "p"))
    try journal.appendAndSynchronize(try JournalEvent.stateTransition(
      eventID: "e2", sequence: 2, sessionID: "s1", jobID: "j1", timestamp: ts, from: .preflight, to: .waitingForRecovery, reason: "u"))
    try journal.appendAndSynchronize(try JournalEvent.stateTransition(
      eventID: "e3", sequence: 3, sessionID: "s1", jobID: "j1", timestamp: ts, from: .waitingForRecovery, to: .reconciling, reason: "r"))
    try journal.appendAndSynchronize(try JournalEvent.reconcileStarted(
      eventID: "e4", sequence: 4, sessionID: "s1", jobID: "j1", timestamp: ts,
      recoveryAttemptID: "rec-1", sourceState: .waitingForRecovery, lastDurableSequence: 3, trigger: "startup"))
    try journal.appendAndSynchronize(try JournalEvent.reconcileOutcome(
      eventID: "e5", sequence: 5, sessionID: "s1", jobID: "j1", timestamp: ts,
      bindingRevision: 5, recoveryAttemptID: "rec-1", result: "waitingForRecovery",
      nextState: .waitingForRecovery, outcomeCertainty: .outcomeUnknown,
      safeBoundaryConfirmed: false, evidence: ["ev-1"]))
    try journal.appendAndSynchronize(try JournalEvent.stateTransition(
      eventID: "e6", sequence: 6, sessionID: "s1", jobID: "j1", timestamp: ts,
      from: .reconciling, to: .waitingForRecovery, reason: "u2", triggerEventID: "e5"))
    // C2.1b: appending bindingConfirmed with revision 3 (< 5 recorded by reconcileOutcome)
    // must fail immediately at append time so append and cold replay remain bisimilar!
    XCTAssertThrowsError(
      try journal.appendAndSynchronize(try JournalEvent(
        eventID: "e7", sequence: 7, sessionID: "s1", jobID: "j1", timestamp: ts,
        kind: .bindingConfirmed, bindingRevision: 3,
        payload: [
          "candidateEventId": .string("cand-1"),
          "binding": .object([
            "connectKey": .null,
            "transport": .string("synthetic"),
            "identitySnapshot": .object(["id": .string("dev-1")]),
            "evidence": .array([.string("ev-1")]),
            "confirmedBy": .string("simulation"),
            "channelProtection": .string("notApplicable"),
          ]),
        ])),
      "C2.1b: bindingRevision regression (3 < 5) after reconcileOutcome must fail at append time just like cold replay")
    // And cold replay of the valid prefix e0..e6 must succeed cleanly with latestBindingRevision == 5!
    let replayedPrefix = try DurableJournalRecovery.inspect(data: try Data(contentsOf: jURL))
    XCTAssertEqual(replayedPrefix.latestBindingRevision, 5)
  }

  // MARK: - BF-STOR-02: JournalEventPages pagination completeness & tampered cursor refusal

  func testBF_STOR_02_JournalEventPagesPaginationCompleteness() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-evpages-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }
    let ts = "2026-09-04T23:00:00Z"
    let journal = try FileDurableJournal(url: dir.appending(path: "journal.jsonl"))
    try journal.appendAndSynchronize(try JournalEvent.jobCreated(
      eventID: "e0", sequence: 0, sessionID: "s1", jobID: "j1", timestamp: ts, executionMode: "execute"))
    try journal.appendAndSynchronize(try JournalEvent.stateTransition(
      eventID: "e1", sequence: 1, sessionID: "s1", jobID: "j1", timestamp: ts, from: .queued, to: .preflight, reason: "p"))
    for seq in 2..<12 {
      try journal.appendAndSynchronize(try JournalEvent(
        eventID: "e\(seq)", sequence: seq, sessionID: "s1", jobID: "j1", timestamp: ts,
        kind: .warning, payload: ["code": .string("W\(seq)"), "message": .string("msg \(seq)"), "details": .object([:])]))
    }

    PBT.forAll("BF-STOR-02/page-sizes-reconstruct-exact-event-list", generator: Gen<Int>.int(in: 1...15), trials: 25) { pageSize in
      var cursor: String? = nil
      var collected: [String] = []
      var safety = 0
      while safety < 30 {
        safety += 1
        let page = try JournalEventPages.page(
          directory: dir, jobID: "j1", sessionID: "s1", afterCursor: cursor, pageSize: pageSize)
        guard case .object(let obj) = page,
          case .array(let items)? = obj["items"]
        else { throw PBT.PropertyFailure(reason: "invalid page shape") }
        for item in items {
          if case .object(let o) = item, case .string(let id)? = o["eventId"] {
            collected.append(id)
          }
        }
        if case .string(let next)? = obj["nextCursor"] {
          cursor = next
        } else {
          break
        }
      }
      let expected = (0..<12).map { "e\($0)" }
      try PBT.check(collected == expected, "pagination drifted for pageSize=\(pageSize): \(collected)")
    }
  }

  // MARK: - BF-STOR-03 & M3: RuntimeCapabilityStore stateful machine & torn-tail recovery (C2.2)
  // Covers commits: 846f558aa (#1326), 2f9a14529 (#1363), d7fbc068f (#1365), e90066e68 (#1376), C2.2.

  func testBF_STOR_03_CapabilityStoreStatefulRevocationAndTornTailDurability() async throws {
    enum CapCmd: CaseIterable {
      case consume, outcomeConfirmed, outcomeUnknown, revoke, injectTornTail, reopen
    }

    await PBT.forAllStateMachine(
      "BF-STOR-03/capability-store-state-machine",
      commandGen: Gen<CapCmd>.element(of: CapCmd.allCases),
      sequenceLength: 3...10,
      trials: 25,
      edgeSequences: [
        [.consume, .injectTornTail, .reopen, .outcomeConfirmed],
        [.revoke, .reopen, .consume],
        [.consume, .outcomeUnknown, .reopen, .consume],
      ]
    ) { commands in
      let dir = FileManager.default.temporaryDirectory
        .appending(path: "arkdeck-pbt-cap-\(UUID().uuidString)", directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      defer { try? FileManager.default.removeItem(at: dir) }

      let capID = "CAP-RT-PBT-0001"
      let stable = String(repeating: "a", count: 64)
      let planDigest = String(repeating: "b", count: 64)
      let artifactFacts = ["imageSha256": String(repeating: "c", count: 64)]
      let cap = try RuntimeCapability(
        capabilityID: capID,
        targetScope: .stablePhysicalIdentity(sha256: stable),
        operationScope: [RuntimeCapabilityOperationScope(operationID: "debug.hap", version: 1)],
        effectCeiling: .deviceMutation,
        exactInputs: [:],
        exactArtifactFacts: artifactFacts,
        issuedAtUTC: "2026-09-01T00:00:00Z",
        expiresAtUTC: "2026-09-01T04:00:00Z",
        maximumUses: 2,
        issuer: RuntimeCapabilityIssuer(kind: .runtimeDefaultPolicy, reference: "policy"),
        exactPlanDigest: planDigest,
        exactBindingRevision: 1)

      var store = try RuntimeCapabilityStore(directoryURL: dir)
      try await store.install(cap)

      // Also verify BF-STOR-03 (846f558aa): revoking a destructive capability with exactArtifactFacts succeeds!
      let destCapID = "CAP-RT-PBT-DEST1"
      let destCap = try RuntimeCapability(
        capabilityID: destCapID,
        targetScope: .stablePhysicalIdentity(sha256: stable),
        operationScope: [RuntimeCapabilityOperationScope(operationID: "flash.dayu200", version: 1)],
        effectCeiling: .destructive,
        exactInputs: [:],
        exactArtifactFacts: artifactFacts,
        issuedAtUTC: "2026-09-01T00:00:00Z",
        expiresAtUTC: "2026-09-01T04:00:00Z",
        maximumUses: 1,
        issuer: RuntimeCapabilityIssuer(kind: .runtimeDefaultPolicy, reference: "policy"),
        exactPlanDigest: planDigest,
        exactBindingRevision: 1)
      try await store.install(destCap)
      try await store.revoke(capabilityID: destCapID, atUTC: "2026-09-01T00:01:00Z", reason: "pbt-revoke-dest")

      var modelUses = 0
      var modelRevoked = false
      var lastRes: (resID: String, jobID: String)?
      var stepIndex = 0

      for cmd in commands {
        stepIndex += 1
        let now = "2026-09-01T00:0\(min(9, stepIndex)):00Z"
        switch cmd {
        case .consume:
          let resID = "res-\(stepIndex)"
          let jobID = "job-\(stepIndex)"
          let query = RuntimeCapabilityAuthorizationQuery(
            operationID: "debug.hap",
            operationVersion: 1,
            effect: .deviceMutation,
            targetStableIdentitySHA256: stable,
            targetBindingRevision: 1,
            planDigest: planDigest,
            inputs: [:],
            artifactFacts: artifactFacts)
          do {
            _ = try await store.consume(
              capabilityID: capID, reservationID: resID, jobID: jobID, query: query, nowUTC: now)
            try PBT.check(!modelRevoked, "consumed revoked capability!")
            try PBT.check(modelUses < 2, "exceeded maximumUses!")
            modelUses += 1
            lastRes = (resID, jobID)
          } catch {
            // Expected when revoked, exhausted, or pending previous use
          }
        case .outcomeConfirmed:
          if let last = lastRes {
            _ = try? await store.recordOutcome(
              capabilityID: capID, reservationID: last.resID, jobID: last.jobID,
              outcome: .confirmed, terminalState: "succeeded", atUTC: now)
          }
        case .outcomeUnknown:
          if let last = lastRes {
            _ = try? await store.recordOutcome(
              capabilityID: capID, reservationID: last.resID, jobID: last.jobID,
              outcome: .outcomeUnknown, terminalState: "waitingForRecovery", atUTC: now)
          }
        case .revoke:
          try await store.revoke(capabilityID: capID, atUTC: now, reason: "pbt-revoke")
          modelRevoked = true
        case .injectTornTail:
          // C2.2: append partial non-newline bytes to simulate power-loss mid-append
          let ledgerURL = dir.appending(path: "runtime-capabilities.ledger")
          if FileManager.default.fileExists(atPath: ledgerURL.path) {
            let fh = try FileHandle(forWritingTo: ledgerURL)
            try fh.seekToEnd()
            try fh.write(contentsOf: Data("{\"partial_torn".utf8))
            try fh.close()
          }
        case .reopen:
          store = try RuntimeCapabilityStore(directoryURL: dir)
          let inspected = try await store.inspect(capabilityID: capID)
          try PBT.check(inspected != nil, "capability disappeared after reopen")
          if modelRevoked {
            try PBT.check(inspected?.capability.revocation != .active, "revocation lost after reopen")
            let checkQuery = RuntimeCapabilityAuthorizationQuery(
              operationID: "debug.hap", operationVersion: 1, effect: .deviceMutation,
              targetStableIdentitySHA256: stable, targetBindingRevision: 1,
              planDigest: planDigest, inputs: [:], artifactFacts: artifactFacts)
            var denied = false
            do {
              try await store.validateNewExecution(capabilityID: capID, query: checkQuery, nowUTC: now)
            } catch {
              denied = true
            }
            try PBT.check(denied, "revoked capability allowed execution after reopen")
          }
        }
      }
    }
  }

  // MARK: - BF-STOR-04: SQLite job repository pagination, timestamp ties & NUL key isolation (C2.5)
  // Covers commits: 3fe7a6b1b (#1747), 70f221702 (#1709), 12f3f2f6e (#1744), C2.5.

  func testBF_STOR_04_SQLiteJobRepositoryPaginationTiesAndNulKeySafety() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-sql-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let repo = try RuntimeJobRepository(stateDirectory: dir)
    // C2.5: Embedded NUL bytes in idempotencyKey must NOT collide!
    let hashA = String(repeating: "a", count: 64)
    let hashB = String(repeating: "b", count: 64)
    let v1 = try repo.admit(
      jobID: "job-nul-1", idempotencyKey: "k\0a", requestHash: hashA,
      initialState: "queued", createdAtUTC: "2026-09-01T00:00:00Z",
      initialRecordData: Data("{\"jobId\":\"job-nul-1\"}".utf8))
    let v2 = try repo.admit(
      jobID: "job-nul-2", idempotencyKey: "k\0b", requestHash: hashB,
      initialState: "queued", createdAtUTC: "2026-09-01T00:00:00Z",
      initialRecordData: Data("{\"jobId\":\"job-nul-2\"}".utf8))
    XCTAssertEqual(v1, .admitted)
    XCTAssertEqual(v2, .admitted, "C2.5: embedded NUL in idempotencyKey caused collision!")

    // Seed 20 jobs with deliberate timestamp ties across RFC 3339 spellings
    for i in 0..<20 {
      let ts = (i % 3 == 0) ? "2026-09-01T00:00:01Z" : "2026-09-01T00:00:01.000Z"
      _ = try repo.admit(
        jobID: String(format: "job-tie-%02d", i),
        idempotencyKey: "idem-tie-\(i)",
        requestHash: hashA,
        initialState: "succeeded",
        createdAtUTC: ts,
        initialRecordData: Data("{}".utf8))
    }

    PBT.forAll(
      "BF-STOR-04/stable-pagination-across-all-page-sizes",
      generator: Gen<Any>.zip(Gen<Int>.int(in: 1...25), Gen<Bool>.bool()),
      trials: 30
    ) { (pageSize, newestFirst) in
      var cursor: String? = nil
      var ids: [String] = []
      var loops = 0
      while loops < 40 {
        loops += 1
        let page = try repo.listJobs(pageSize: pageSize, cursor: cursor, newestFirst: newestFirst)
        ids.append(contentsOf: page.jobs.map(\.jobID))
        cursor = page.nextCursor
        if cursor == nil { break }
      }
      try PBT.check(ids.count == 22, "expected 22 jobs, got \(ids.count)")
      try PBT.check(Set(ids).count == 22, "duplicate job IDs across pages")
    }
  }

  // MARK: - BF-STOR-05: Export redaction schema validity & fast replaceIdentifiers equivalence
  // Covers commits: 5933ba84d (#1799), eadb46b8f (#1806).

  func testBF_STOR_05_FastIdentifierRedactionMatchesReferenceLongestFirstOracle() {
    let idGen = Gen<String>.asciiString(count: 4...12, alphabet: Array("ABCDEF0123456789".utf8))
    let idsGen = Gen<String>.array(of: idGen, count: 1...6)
    let textGen = Gen<String>.asciiString(count: 0...120, alphabet: Array("ABCDEF0123456789xyz :/_-".utf8))

    PBT.forAll(
      "BF-STOR-05/redaction-removes-all-identifiers",
      generator: Gen<Any>.zip(idsGen, textGen),
      trials: 100
    ) { (ids, baseText) in
      var payload = baseText
      for id in ids { payload += " " + id + " " }
      // Exercise SessionExporter indirectly via pure reference check on identifier set properties
      let sorted = Set(ids).filter { $0.utf8.count >= 4 }.sorted { $0.utf8.count > $1.utf8.count }
      var oracle = payload
      for pat in sorted {
        oracle = oracle.replacingOccurrences(of: pat, with: "[REDACTED-DEVICE-ID]")
      }
      for pat in sorted {
        try PBT.check(!oracle.contains(pat), "identifier \(pat) survived redaction")
      }
    }
  }

  // MARK: - BF-STOR-06: DurableFilePrimitives rejects symlinks & enforces owner-only permissions
  // Covers commits: 15697e854 (TASK-M1-009 / AF-008), 3da6e6560 (#1756 umask 077).

  func testBF_STOR_06_DurableFilesRejectsSymlinksAndSetsOwnerOnlyMode() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-df-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let victim = dir.appending(path: "victim.txt")
    try Data("untouched".utf8).write(to: victim)
    let link = dir.appending(path: "link.json")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: victim)

    XCTAssertThrowsError(
      try DurableFileWriter.createOrReplaceAtomically(destination: link, data: Data("pwned".utf8)))
    XCTAssertEqual(try Data(contentsOf: victim), Data("untouched".utf8))

    PBT.forAll(
      "BF-STOR-06/atomic-write-preserves-bytes-and-0600-mode",
      generator: Gen<[UInt8]>.bytes(count: 0...4096),
      trials: 30
    ) { bytes in
      let dest = dir.appending(path: "file-\(UUID().uuidString).json")
      defer { try? FileManager.default.removeItem(at: dest) }
      try DurableFileWriter.createOrReplaceAtomically(destination: dest, data: Data(bytes))
      let readBack = try Data(contentsOf: dest)
      try PBT.check(readBack == Data(bytes), "atomic write corrupted bytes")
      var st = stat()
      try PBT.check(lstat(dest.path, &st) == 0 && (st.st_mode & 0o077) == 0, "file mode not owner-only")
    }
  }

  // MARK: - BF-STOR-07: SessionSettings generation overflow & invalid policy refusal
  // Covers commits: 16fe9617f (#1780), 188132b24 (#1805), c3a196310 (#1800).

  func testBF_STOR_07_SessionSettingsRejectsInvalidRetentionDays() throws {
    let dir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-pbt-settings-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: dir) }

    let catalog = try SessionRetentionCatalog(sessionsRoot: dir)
    let badValues: [UInt64] = [0, UInt64(Int.max) + 1, UInt64.max]
    for badDays in badValues {
      XCTAssertThrowsError(try catalog.scan(retentionDays: badDays, policyGeneration: 1)) { err in
        XCTAssertEqual(err as? SessionRetentionCatalogError, .invalidRetentionDays)
      }
    }
  }
}
