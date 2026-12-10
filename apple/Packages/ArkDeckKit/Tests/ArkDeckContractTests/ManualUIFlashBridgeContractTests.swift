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

final class ManualUIFlashBridgeContractTests: XCTestCase {
  private var repositoryRoot: URL {
    var root = URL(filePath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }
    return root
  }

  func testBridgeAOTCompilesBeforeConstructingTheClangBackedXPCInterface() throws {
    let driverURL = repositoryRoot.appending(
      path: "tools/experiments/manual_ui_flash/manual_ui_flash.swift")
    let source = try String(contentsOf: driverURL, encoding: .utf8)
    XCTAssertTrue(source.contains("manualUIAOTCompilerPath = \"/usr/bin/swiftc\""))
    XCTAssertTrue(source.contains("--manual-ui-aot-child"))
    XCTAssertTrue(source.contains("arkdeck-manual-ui-flash-aot"))
    XCTAssertTrue(source.contains("lstat($0, &value)"))
    XCTAssertTrue(source.contains("try reexecManualUIAOT(arguments: arguments)"))

    let dispatchStart = try XCTUnwrap(
      source.range(of: #"} else if arguments.first == "--xpc-flash-bridge" {"#)?.lowerBound)
    let dispatchEnd = try XCTUnwrap(
      source.range(
        of: #"} else if arguments == ["--validate-xpc-interface"] {"#,
        range: dispatchStart..<source.endIndex)?.lowerBound)
    let dispatch = source[dispatchStart..<dispatchEnd]
    let protectedMain = try XCTUnwrap(dispatch.range(of: "protectedMainActuatorCommit()"))
    let reexec = try XCTUnwrap(dispatch.range(of: "reexecManualUIAOT(arguments: arguments)"))
    XCTAssertLessThan(protectedMain.lowerBound, reexec.lowerBound)

    let bridgeStart = try XCTUnwrap(source.range(of: "func runFlashBridge(")?.lowerBound)
    let bridgeEnd = try XCTUnwrap(
      source.range(of: "func validateCandidate(", range: bridgeStart..<source.endIndex)?.lowerBound)
    XCTAssertTrue(
      source[bridgeStart..<bridgeEnd].contains(
        "let protectedMainCommitOID = try protectedMainActuatorCommit()"))

    let moduleCache = try ManualUIFlashFixtures.sharedModuleCache()
    let output = Pipe()
    let errors = Pipe()
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/xcrun")
    process.arguments = [
      "swift", "-module-cache-path", moduleCache.path,
      driverURL.path, "--validate-xpc-interface",
    ]
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let stdout = output.fileHandleForReading.readDataToEndOfFile()
    let stderr = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let errorText = String(decoding: stderr, as: UTF8.self)
    XCTAssertEqual(process.terminationStatus, 0, errorText)
    XCTAssertTrue(String(decoding: stdout, as: UTF8.self).contains("XPC_INTERFACE_VALID: aot"))
    XCTAssertFalse(errorText.contains("NSInvalidArgumentException"))
  }

  func testAOTCompileRemovesStaleDigestDirectoriesAndNothingElse() throws {
    let driverURL = repositoryRoot.appending(
      path: "tools/experiments/manual_ui_flash/manual_ui_flash.swift")
    // The driver derives this root the same way; a digest no source can name
    // and a directory that is not digest-shaped are planted next to the real
    // one, and only the former may be gone afterwards.
    let root = FileManager.default.temporaryDirectory.standardizedFileURL
      .appendingPathComponent("arkdeck-manual-ui-flash-aot", isDirectory: true)
    let stale = root.appendingPathComponent(String(repeating: "f", count: 64), isDirectory: true)
    let unrelated = root.appendingPathComponent("not-a-digest", isDirectory: true)
    for directory in [root, stale, unrelated] {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    defer {
      try? FileManager.default.removeItem(at: stale)
      try? FileManager.default.removeItem(at: unrelated)
    }

    let moduleCache = try ManualUIFlashFixtures.sharedModuleCache()
    let errors = Pipe()
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/xcrun")
    process.arguments = [
      "swift", "-module-cache-path", moduleCache.path,
      driverURL.path, "--validate-xpc-interface",
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    try process.run()
    let stderr = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, String(decoding: stderr, as: UTF8.self))

    XCTAssertFalse(
      FileManager.default.fileExists(atPath: stale.path),
      "a digest directory no current source names must be removed after publication")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: unrelated.path),
      "removal is limited to digest-shaped names")
  }
}

final class HeadlessHDCServerHostContractTests: XCTestCase {
  func testForegroundHostUsesExactLoopbackEndpointAndClosedEnvironment() throws {
    let executable = ResolvedExecutable(
      path: "/Applications/DevEco-Studio.app/Contents/sdk/hdc",
      sha256: String(repeating: "a", count: 64))
    let endpoint = try HDCServerEndpointSelector.select(inheritedEnvironment: [:])

    let request = HeadlessHDCServerHost.foregroundRequest(
      executable: executable, endpoint: endpoint)
    XCTAssertEqual(request.process.executable.path, executable.path)
    XCTAssertEqual(request.expectedSHA256, executable.sha256)
    XCTAssertEqual(request.process.arguments, ["-s", "127.0.0.1:8710", "-m"])
    XCTAssertEqual(request.process.environment, ["OHOS_HDC_SERVER_PORT": "8710"])
    XCTAssertNil(request.process.timeout, "the daemon owns this child until service shutdown")
    XCTAssertFalse(request.process.arguments.contains { $0.contains("sh -c") })

    let readiness = HeadlessHDCServerHost.readinessPlan(endpoint: endpoint)
    guard case .process(_, let arguments, let timeout) = readiness.kind else {
      return XCTFail("readiness must remain an exact descriptor-bound process")
    }
    XCTAssertEqual(arguments, ["-s", "127.0.0.1:8710", "checkserver"])
    XCTAssertEqual(timeout, 2)
    XCTAssertEqual(readiness.action, .hdc(.observeServer))
  }

  func testColdStartReturnsOnlyAfterTheForegroundListenerIsReachable() async throws {
    let fixture = productsDirectory.appending(path: "ArkDeckFakeHDCFixture")
    guard FileManager.default.isExecutableFile(atPath: fixture.path) else {
      throw XCTSkip("ArkDeckFakeHDCFixture binary not built")
    }
    let port = try availableDaemonLoopbackPort()
    let endpoint = HDCServerEndpointSelection(
      endpoint: HDCServerEndpoint("127.0.0.1:\(port)"),
      source: .inheritedEnvironment,
      childEnvironment: ["OHOS_HDC_SERVER_PORT": String(port)])
    let executable = try resolvedExecutable(at: fixture)

    let host = try await HeadlessHDCServerHost.startTestFixture(
      executable: executable, endpoint: endpoint)
    XCTAssertTrue(
      HeadlessHDCServerHost.loopbackListenerIsReachable(endpoint: endpoint.endpoint),
      "semantic checkserver output must not make startup ready before the managed listener")
    XCTAssertEqual(host.diagnostics.endpoint, "127.0.0.1:\(port)")
    XCTAssertEqual(host.diagnostics.endpointSource, "inheritedEnvironment")
    XCTAssertEqual(host.diagnostics.clientVersion, "3.2.0d")
    XCTAssertEqual(host.diagnostics.serverVersion, "3.2.0d")

    await host.stop()
    let deadline = Date().addingTimeInterval(2)
    while HeadlessHDCServerHost.loopbackListenerIsReachable(endpoint: endpoint.endpoint),
      Date() < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertFalse(
      HeadlessHDCServerHost.loopbackListenerIsReachable(endpoint: endpoint.endpoint),
      "stopping the host must drain the foreground listener")
  }

  func testForegroundExitFailsReadinessWithTheClosedProcessOutcome() async throws {
    let falseExecutable = URL(filePath: "/usr/bin/false")
    guard FileManager.default.isExecutableFile(atPath: falseExecutable.path) else {
      throw XCTSkip("/usr/bin/false is unavailable")
    }
    let port = try availableDaemonLoopbackPort()
    let endpoint = HDCServerEndpointSelection(
      endpoint: HDCServerEndpoint("127.0.0.1:\(port)"), source: .inheritedEnvironment,
      childEnvironment: ["OHOS_HDC_SERVER_PORT": String(port)])

    do {
      _ = try await HeadlessHDCServerHost.start(
        executable: resolvedExecutable(at: falseExecutable), endpoint: endpoint)
      XCTFail("an exited foreground server must not wait out the startup deadline")
    } catch let error as HeadlessHDCServerHostError {
      XCTAssertEqual(
        error, .serverDidNotBecomeReady("foreground HDC server exited with status 1"))
    }
  }

  func testCancellingColdStartDoesNotLeaveTheOwnedListenerBehind() async throws {
    let fixture = productsDirectory.appending(path: "ArkDeckFakeHDCFixture")
    guard FileManager.default.isExecutableFile(atPath: fixture.path) else {
      throw XCTSkip("ArkDeckFakeHDCFixture binary not built")
    }
    let port = try availableDaemonLoopbackPort()
    let endpoint = HDCServerEndpointSelection(
      endpoint: HDCServerEndpoint("127.0.0.1:\(port)"), source: .inheritedEnvironment,
      childEnvironment: ["OHOS_HDC_SERVER_PORT": String(port)])
    let executable = try resolvedExecutable(at: fixture)
    let startup = Task {
      try await HeadlessHDCServerHost.startTestFixture(executable: executable, endpoint: endpoint)
    }
    // The existing cold-start fixture delays binding for one second.
    try await Task.sleep(for: .milliseconds(100))
    startup.cancel()
    do {
      let unexpected = try await startup.value
      await unexpected.stop()
      XCTFail("cancelled startup must not publish a ready host")
    } catch is CancellationError {
      // The owning task has awaited process-group cleanup before returning.
    }
    try await Task.sleep(for: .milliseconds(1100))
    XCTAssertFalse(HeadlessHDCServerHost.loopbackListenerIsReachable(endpoint: endpoint.endpoint),
      "the cancelled startup's child must never publish an orphan listener")
  }

  private func resolvedExecutable(at url: URL) throws -> ResolvedExecutable {
    let digest = SHA256.hash(data: try Data(contentsOf: url))
      .map { String(format: "%02x", $0) }.joined()
    return ResolvedExecutable(path: url.path, sha256: digest)
  }

  private var productsDirectory: URL {
    #if os(macOS)
      for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
        return bundle.bundleURL.deletingLastPathComponent()
      }
    #endif
    return Bundle.main.bundleURL
  }
}
