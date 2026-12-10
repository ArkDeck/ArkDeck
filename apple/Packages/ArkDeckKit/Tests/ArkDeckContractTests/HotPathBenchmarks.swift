@testable import ArkDeckClientKit
@testable import ArkDeckCore
@testable import ArkDeckRuntime
@testable import ArkDeckStorage
@testable import ArkDeckWorkflows
import Darwin
import Foundation
import XCTest

final class HotPathBenchmarks: XCTestCase {
  private func requireEnabled() throws {
    guard ProcessInfo.processInfo.environment["ARKDECK_RUN_BENCHMARKS"] == "1" else {
      throw XCTSkip("set ARKDECK_RUN_BENCHMARKS=1 to run hot-path benchmarks")
    }
  }

  private func elapsedMS(_ body: () throws -> Void) rethrows -> Double {
    var start = timespec()
    var end = timespec()
    clock_gettime(CLOCK_UPTIME_RAW, &start)
    try body()
    clock_gettime(CLOCK_UPTIME_RAW, &end)
    return Double(end.tv_sec - start.tv_sec) * 1000.0
      + Double(end.tv_nsec - start.tv_nsec) / 1_000_000.0
  }

  private func measureMedianMS(
    name: String,
    rounds: Int = 5,
    warmup: Int = 1,
    _ body: () throws -> Void
  ) throws {
    for _ in 0..<warmup { try body() }
    var samples: [Double] = []
    samples.reserveCapacity(rounds)
    for _ in 0..<rounds {
      samples.append(try elapsedMS(body))
    }
    samples.sort()
    let median = samples[samples.count / 2]
    let minVal = samples.first ?? 0
    print(
      String(
        format: "ARKDECK_BENCH {\"name\":\"%@\",\"median_ms\":%.4f,\"min_ms\":%.4f,\"rounds\":%d}",
        name, median, minVal, rounds))
  }

  func testHotPathSuite() throws {
    try requireEnabled()

    // 1. StrictJSON + ControlFrameJSON.decodeObject (500 realistic control-plane frames)
    var frameObj: [String: JSONValue] = [
      "id": .string("req-0001-abcdef"),
      "method": .string("job.list"),
      "schemaVersion": .string("arkdeck.control-frame/2"),
    ]
    var paramsObj: [String: JSONValue] = [:]
    for i in 0..<40 {
      paramsObj["field_\(i)"] = .object([
        "id": .string("item-\(i)"),
        "path": .string("/Users/operator/workspace/Sources/Module\(i)/File\(i).swift"),
        "sha256": .string(String(repeating: "a", count: 64)),
        "count": .integer(Int64(i * 17)),
        "active": .bool(i % 2 == 0),
        "tags": .array([.string("alpha"), .string("beta\\nline"), .string("gamma/delta")]),
      ])
    }
    frameObj["params"] = .object(paramsObj)
    let frameBytes = try PortableCanonicalJSON.canonicalBytes(.object(frameObj))
    try measureMedianMS(name: "strict_json_decode_200x") {
      var sink = 0
      for _ in 0..<200 {
        let obj = try ControlFrameJSON.decodeObject(frameBytes, maximumBytes: 4 * 1024 * 1024)
        sink += obj.count
      }
      XCTAssertGreaterThan(sink, 0)
    }

    // 2. ISO8601Timestamps.parse (50,000 plain + fractional timestamps)
    let plainTimestamps: [String] = (0..<100).map { i in
      let day = (i % 28) + 1
      let hour = i % 24
      let min = (i * 7) % 60
      let sec = (i * 13) % 60
      return String(format: "2026-09-%02dT%02d:%02d:%02dZ", day, hour, min, sec)
    }
    let fractionalTimestamps: [String] = (0..<100).map { i in
      let day = (i % 28) + 1
      let hour = i % 24
      let min = (i * 7) % 60
      let sec = (i * 13) % 60
      let ms = (i * 37) % 1000
      return String(format: "2026-09-%02dT%02d:%02d:%02d.%03dZ", day, hour, min, sec, ms)
    }
    try measureMedianMS(name: "iso8601_parse_50k_plain") {
      var sink: Double = 0
      for _ in 0..<500 {
        for ts in plainTimestamps {
          if let d = ISO8601Timestamps.parse(ts) { sink += d.timeIntervalSinceReferenceDate }
        }
      }
      XCTAssertNotEqual(sink, 0)
    }
    try measureMedianMS(name: "iso8601_parse_50k_fractional") {
      var sink: Double = 0
      for _ in 0..<500 {
        for ts in fractionalTimestamps {
          if let d = ISO8601Timestamps.parse(ts) { sink += d.timeIntervalSinceReferenceDate }
        }
      }
      XCTAssertNotEqual(sink, 0)
    }

    // 3. PortableCanonicalJSON.canonicalBytes (500 complex objects)
    let canonicalVal = JSONValue.object(frameObj)
    try measureMedianMS(name: "portable_canonical_json_500x") {
      var sink = 0
      for _ in 0..<500 {
        sink += try PortableCanonicalJSON.canonicalBytes(canonicalVal).count
      }
      XCTAssertGreaterThan(sink, 0)
    }

    // 4. JournalReplay (3,002 events = 1,500 intent/outcome pairs!)
    let journalData: Data = try {
      let step = try WorkflowStep(
        id: "probe-step",
        kind: .probeHDCServer,
        declaredEffect: .hostOnly,
        declaredCancellation: .immediate,
        declaredBindingRequirement: .none,
        arguments: [
          "endpoint": .string("127.0.0.1:8710"),
          "clientIdentity": .string("hdc-3.2.0f"),
        ])
      let target = JournalTarget(
        scope: "host",
        targetID: "host-local",
        connectKey: nil,
        identitySnapshotHash: nil)
      var raw = Data()
      let ts = "2026-09-04T23:00:00Z"
      let created = try JournalEvent.jobCreated(
        eventID: "evt-0", sequence: 0, sessionID: "sess-1", jobID: "job-1",
        timestamp: ts, executionMode: "execute")
      raw.append(try JournalEventCodec.encode(created))
      raw.append(0x0A)
      let trans = try JournalEvent.stateTransition(
        eventID: "evt-1", sequence: 1, sessionID: "sess-1", jobID: "job-1",
        timestamp: ts, from: .queued, to: .preflight, reason: "bench")
      raw.append(try JournalEventCodec.encode(trans))
      raw.append(0x0A)
      let trans2 = try JournalEvent.stateTransition(
        eventID: "evt-2", sequence: 2, sessionID: "sess-1", jobID: "job-1",
        timestamp: ts, from: .preflight, to: .running, reason: "bench")
      raw.append(try JournalEventCodec.encode(trans2))
      raw.append(0x0A)
      var seq = 3
      for i in 0..<1_500 {
        let intentID = "intent-\(i)"
        let intent = try JournalEvent.stepIntent(
          eventID: intentID, sequence: seq, sessionID: "sess-1", jobID: "job-1",
          timestamp: ts, step: step, target: target, attempt: i + 1, bindingRevision: nil)
        raw.append(try JournalEventCodec.encode(intent))
        raw.append(0x0A)
        seq += 1
        let outcome = try JournalEvent.stepOutcome(
          eventID: "outcome-\(i)", sequence: seq, sessionID: "sess-1", jobID: "job-1",
          timestamp: ts, stepID: "probe-step", attempt: i + 1,
          correlatesToIntentEventID: intentID, result: "succeeded",
          outcomeCertainty: .confirmed)
        raw.append(try JournalEventCodec.encode(outcome))
        raw.append(0x0A)
        seq += 1
      }
      return raw
    }()
    try measureMedianMS(name: "journal_replay_3003_events", rounds: 3, warmup: 1) {
      let replay = try DurableJournalRecovery.inspect(data: journalData)
      XCTAssertEqual(replay.events.count, 3003)
      XCTAssertTrue(replay.outstandingIntents.isEmpty)
    }

    // 5. RuntimeSnapshotPager (30 job rows, 20 calls — ipc.jobList hot core)
    let pagerDir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-bench-pager-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: pagerDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: pagerDir) }
    let pager = try RuntimeSnapshotPager(directory: pagerDir)
    let jobRows: [JSONValue] = (0..<30).map { i in
      .object([
        "jobId": .string("job-bench-\(String(format: "%04d", i))"),
        "operationRef": .string("observe.device@1"),
        "state": .string("succeeded"),
        "createdAtUtc": .string("2026-09-04T23:00:\(String(format: "%02d", i))Z"),
        "updatedAtUtc": .string("2026-09-04T23:01:\(String(format: "%02d", i))Z"),
        "targetId": .string("tgt-dayu200-01"),
        "outcomeUnknown": .bool(false),
      ])
    }
    try measureMedianMS(name: "snapshot_pager_30rows_20x", rounds: 5, warmup: 1) {
      for _ in 0..<20 {
        let page = try pager.page(
          method: "job.list", filters: [:], order: "newestFirst", pageSize: 50, cursor: nil
        ) { jobRows }
        guard case .object(let o) = page, o["items"] != nil else {
          XCTFail("invalid page")
          return
        }
      }
    }

    // 6. JSCrashSymbolizer (5,000-segment source map, 20 frames)
    let (sourceMapData, crashDumpText): (Data, String) = try {
      let seg = "AAAA,CAAC,GAAG,IAAI,CAAC,GAAG,IAAI,CAAC,GAAG,IAAI"
      let mappings = Array(repeating: seg, count: 500).joined(separator: ";")
      let mapObj: [String: Any] = [
        "entry|entry|1.0.0|src/main/ets/h/l.ts": [
          "version": 3,
          "sources": ["src/main/ets/CrashProbe.ets"],
          "mappings": mappings,
        ]
      ]
      let mapData = try JSONSerialization.data(withJSONObject: mapObj)
      var lines = ["Stacktrace:"]
      for f in 0..<20 {
        let row = 50 + f * 20
        lines.append("    at anonymous (entry|entry|1.0.0|src/main/ets/h/l.ts:\(row):12)")
      }
      return (mapData, lines.joined(separator: "\n"))
    }()
    try measureMedianMS(name: "js_crash_symbolizer_500rows_20frames", rounds: 5, warmup: 1) {
      let out = try JSCrashSymbolizer.symbolize(sourceMapData: sourceMapData, dumpText: crashDumpText)
      XCTAssertTrue(out.contains("resolved: 20"))
    }

    // 7. HilogSummaryDerivedAnalyzer (25,000 realistic HiLog lines ~2.5 MiB)
    let hilogData: Data = {
      let sampleLines = [
        "09-04 23:01:12.345  1024  2048 I C01234/ArkUI: frame rendered cleanly in 4.2ms\n",
        "09-04 23:01:12.346  1024  2049 D 03900/Ace: layout pass completed for root node\n",
        "09-04 23:01:12.347  1024  2050 W C02d06/XComponent: slow frame threshold reached\n",
        "09-04 23:01:12.348  1024  2051 E C01400/OHOS::RS: buffer queue acquire timed out\n",
        "09-04 23:01:12.349  1024  2052 F C02d11/DfxFaultLogger: fatal signal captured\n",
        "unrecognized continuation line without header timestamp\n",
        "   \n",
      ]
      var buf = Data()
      buf.reserveCapacity(2_500_000)
      for i in 0..<25_000 {
        buf.append(contentsOf: sampleLines[i % sampleLines.count].utf8)
      }
      return buf
    }()
    try measureMedianMS(name: "hilog_analyzer_25k_lines", rounds: 5, warmup: 1) {
      let out = try HilogSummaryDerivedAnalyzer.analyze(hilogData)
      XCTAssertGreaterThan(out.count, 50)
    }

    // 8. ViewerCaptureParser + ViewerHitTesting + Search (5k parsed / 20k synthetic)
    let synthetic20k = ViewerUIFixture.syntheticTree(count: 20_000)
    let capture20k = ViewerCapture(
      screenshotData: Data(),
      screenshotWidth: ViewerUIFixture.screenWidth,
      screenshotHeight: ViewerUIFixture.screenHeight,
      roots: synthetic20k.filter { $0.parentIdentity == nil }.map(\.identity),
      nodes: synthetic20k,
      rawDumpDocument: nil,
      identity: ViewerCaptureIdentity(
        jobID: "job-bench", targetID: "target-bench", bindingRevision: 1,
        capturedAtUTC: "2026-09-04T23:00:00Z"),
      coordinatesAreVerified: true)
    try measureMedianMS(name: "viewer_hittest_20k_10x", rounds: 5, warmup: 1) {
      for i in 0..<10 {
        let hit = ViewerHitTesting.node(in: capture20k, x: 40.0 + Double(i), y: 60.0 + Double(i))
        XCTAssertNotNil(hit)
      }
    }
    try measureMedianMS(name: "viewer_search_20k_5x", rounds: 5, warmup: 1) {
      for _ in 0..<5 {
        let rows = capture20k.visibleTreeNodes(
          rootIdentity: nil, query: "Text", expandedNodeIdentities: [])
        XCTAssertFalse(rows.isEmpty)
      }
    }

    // Build a 4,000-node JSON UI dump + 1x1 valid PNG header for ViewerCaptureParser
    let (pngHeader, uiTreeJSON): (Data, Data) = try {
      var png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
      png.append(contentsOf: [0, 0, 0, 13])  // IHDR length
      png.append(contentsOf: "IHDR".utf8)
      png.append(contentsOf: [0, 0, 0x04, 0x38])  // width 1080
      png.append(contentsOf: [0, 0, 0x09, 0x60])  // height 2400
      png.append(contentsOf: [8, 2, 0, 0, 0])
      png.append(contentsOf: [0, 0, 0, 0])
      var children: [[String: Any]] = []
      children.reserveCapacity(4_000)
      for i in 0..<4_000 {
        children.append([
          "attributes": [
            "id": "node_\(i)",
            "type": i % 3 == 0 ? "Text" : "Column",
            "text": "Sample Label \(i)",
            "bounds": "[\(i % 900),\(i % 2000)][\((i % 900) + 120),\((i % 2000) + 60)]",
            "visible": "true",
          ],
          "children": [],
        ])
      }
      let root: [String: Any] = [
        "attributes": [
          "id": "root",
          "type": "Root",
          "bounds": "[0,0][1080,2400]",
          "visible": "true",
        ],
        "children": children,
      ]
      return (png, try JSONSerialization.data(withJSONObject: root))
    }()
    let viewerID = ViewerCaptureIdentity(
      jobID: "job-parse", targetID: "target-parse", bindingRevision: 1,
      capturedAtUTC: "2026-09-04T23:00:00Z")
    try measureMedianMS(name: "viewer_capture_parse_4k_nodes", rounds: 5, warmup: 1) {
      let cap = try ViewerCaptureParser.parse(
        screenshotData: pngHeader, treeData: uiTreeJSON, rawDumpData: nil, identity: viewerID)
      XCTAssertEqual(cap.nodes.count, 4_001)
    }

    // 9. RuntimeJobRepository open + listJobs over 1,000 seeded jobs
    let repoDir = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-bench-repo-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: repoDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: repoDir) }
    do {
      let seedRepo = try RuntimeJobRepository(stateDirectory: repoDir)
      let samplePayload = Data("{\"jobId\":\"seed\"}".utf8)
      for i in 0..<1_000 {
        let ts = String(
          format: "2026-09-%02dT%02d:%02d:%02dZ",
          (i / 864) % 28 + 1, (i / 36) % 24, (i / 6) % 60, i % 60)
        _ = try seedRepo.admit(
          jobID: String(format: "job-%05d", i),
          idempotencyKey: "idem-\(i)",
          requestHash: String(repeating: "b", count: 64),
          initialState: "succeeded",
          createdAtUTC: ts,
          initialRecordData: samplePayload)
      }
    }
    try measureMedianMS(name: "job_repo_open_1k_jobs", rounds: 5, warmup: 1) {
      let reopened = try RuntimeJobRepository(stateDirectory: repoDir)
      let page = try reopened.listJobs(pageSize: 50, cursor: nil, newestFirst: true)
      XCTAssertEqual(page.jobs.count, 50)
    }
    let hotRepo = try RuntimeJobRepository(stateDirectory: repoDir)
    try measureMedianMS(name: "job_repo_list_50_x100", rounds: 5, warmup: 1) {
      for _ in 0..<100 {
        let page = try hotRepo.listJobs(pageSize: 50, cursor: nil, newestFirst: true)
        XCTAssertEqual(page.jobs.count, 50)
      }
    }
  }
}
