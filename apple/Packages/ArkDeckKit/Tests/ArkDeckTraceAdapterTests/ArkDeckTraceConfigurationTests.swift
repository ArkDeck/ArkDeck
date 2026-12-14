import ArkDeckTraceAdapter
import ArkTraceAppSupport
import CryptoKit
import Foundation
import Testing

struct ArkDeckTraceConfigurationTests {
  @Test func arkDeckOwnsOnlyItsProductProfile() {
    let configuration = ArkDeckTraceConfiguration.make(
      bundleURL: URL(filePath: "/Applications/ArkDeck.app"),
      cachesDirectory: URL(filePath: "/tmp/arkdeck-contract-cache")
    )

    #expect(
      configuration.cacheDirectory.path
        == "/tmp/arkdeck-contract-cache/ArkDeck/Trace/traces")
    #expect(
      configuration.stagingDirectory.path
        == "/tmp/arkdeck-contract-cache/ArkDeck/Trace/staging")
    #expect(
      configuration.recentDocumentsKey
        == "ArkDeck.Trace.RecentTraceBookmarks.v1")
    #expect(configuration.signpostSubsystem == "com.arkdeck.desktop.trace")
    #expect(
      ArkDeckTraceConfiguration.supportedTraceExtensions
        == ["htrace", "ftrace", "systrace", "trace"])
    #expect(ArkDeckTraceConfiguration.supportedTraceContentTypes.count == 4)
    #expect(
      configuration.bundledParser.executableRelativePath
        == "Contents/Helpers/trace_streamer")
    #expect(
      configuration.bundledParser.manifestRelativePath
        == "Contents/Resources/TraceStreamer/manifest.json")
    #expect(
      configuration.bundledParserExecutionPolicy
        == .signedBundleInPlace)
  }

  @Test func bundledParserCanActuallyIndexAnExistingCapture() async throws {
    // An executable that agrees with its own manifest may still be refused by
    // the pinned ArkTrace library. Use its real in-place parser contract.
    let files = FileManager.default
    let kit = URL(filePath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let input = kit.appending(path: "ThirdParty/TraceStreamer/macx")
    let root = files.temporaryDirectory.resolvingSymlinksInPath()
      .appending(path: "arkdeck-trace-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    let bundle = root.appending(path: "ArkDeck.app", directoryHint: .isDirectory)
    defer { try? files.removeItem(at: root) }
    let configuration = ArkDeckTraceConfiguration.make(
      bundleURL: bundle, cachesDirectory: root.appending(path: "Caches"))
    for (name, relative) in [
      ("trace_streamer", configuration.bundledParser.executableRelativePath),
      ("manifest.json", configuration.bundledParser.manifestRelativePath),
    ] {
      let destination = bundle.appending(path: relative)
      try files.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      try files.copyItem(at: input.appending(path: name), to: destination)
    }
    let source = root.appending(path: "sample.ftrace")
    let bytes = Data(
      ("""
      # tracer: nop
                <idle>-0       (-----) [000] d..2.  1000.000000: sched_switch: prev_comm=swapper/0 prev_pid=0 prev_prio=120 prev_state=R ==> next_comm=render_service next_pid=612 next_prio=120
        render_service-612     (  612) [000] d..2.  1000.005000: sched_switch: prev_comm=render_service prev_pid=612 prev_prio=120 prev_state=S ==> next_comm=swapper/0 next_pid=0 next_prio=120
      """ + "\n").utf8)
    try bytes.write(to: source)
    let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let report = try await TraceOfflineInspectionService(configuration: configuration).inspect(
      source: source, expectedSourceSHA256: hash, expectedSourceByteCount: Int64(bytes.count))
    #expect(report.sourceSHA256 == hash)
    #expect(report.provenance.upstreamDatabaseByteCount > 0)
  }

  @Test func daemonDerivesTheSandboxCacheRootFromTheReviewedBundleIdentity() {
    let root = ArkDeckTraceConfiguration.appContainerCachesDirectory(
      homeDirectory: URL(filePath: "/Users/fixture", directoryHint: .isDirectory))
    #expect(
      root.path
        == "/Users/fixture/Library/Containers/com.arkdeck.desktop/Data/Library/Caches")
  }

  @Test func maintenanceOwnsOnlyEmptyDerivedCacheSiblings() async throws {
    let root = FileManager.default.temporaryDirectory.appending(
      path: "arkdeck-trace-maintenance-\(UUID().uuidString)",
      directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let originalTrace = root.appending(path: "original.htrace")
    try Data("trace fixture".utf8).write(to: originalTrace)

    let service = try ArkDeckTraceCacheMaintenanceService(cachesDirectory: root)
    let inventory = try await service.inventory()
    #expect(
      inventory
        == ArkDeckTraceCacheInventory(entryCount: 0, totalByteCount: 0, activeEntryCount: 0))

    let report = try await service.purgeUnused()
    #expect(report.before == inventory)
    #expect(report.after == inventory)
    #expect(report.removedEntryCount == 0)
    #expect(FileManager.default.fileExists(atPath: originalTrace.path))
  }
}
