import Foundation
import XCTest

/// Typechecks the external-consumer API baseline against the already-built
/// package modules as part of the ordinary test gate, so `swift test` fails
/// whenever the published public API drifts below what an out-of-package
/// consumer needs without spawning a nested `swift build` of the entire
/// dependency graph.
///
/// Compiling under module name `ArkDeckKitAPIBaseline` with no `-package-name`
/// gives the exact visibility a repository-external importer has (`package`
/// symbols remain invisible), verified mechanically by a companion negative
/// probe in the same test.
final class APIBaselineGateContractTests: XCTestCase {
  private func packageRoot() -> URL {
    // …/Tests/ArkDeckContractTests/APIBaselineGateContractTests.swift -> package root
    URL(filePath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func resolveScratchRoot(productsDirectory: URL) -> URL {
    var candidate = productsDirectory.resolvingSymlinksInPath()
    for _ in 0..<5 {
      if FileManager.default.fileExists(atPath: candidate.appending(path: "checkouts").path)
        || FileManager.default.fileExists(atPath: candidate.appending(path: "CACHEDIR.TAG").path)
      {
        return candidate
      }
      let parent = candidate.deletingLastPathComponent()
      if parent.path == candidate.path { break }
      candidate = parent
    }
    return packageRoot().appending(path: ".build").resolvingSymlinksInPath()
  }

  private func moduleName(inModuleMap contents: String) -> String? {
    for rawLine in contents.split(whereSeparator: \.isNewline) {
      let line = rawLine.drop(while: { $0 == " " || $0 == "\t" })
      guard line.hasPrefix("module ") else { continue }
      let rest = line.dropFirst("module ".count).drop(while: { $0 == " " || $0 == "\t" })
      let name = rest.prefix(while: { $0.isLetter || $0.isNumber || $0 == "_" })
      if !name.isEmpty {
        return String(name)
      }
    }
    return nil
  }

  private func typecheckArguments() throws -> [String] {
    let productsDirectory = Bundle(for: Self.self).bundleURL
      .deletingLastPathComponent()
      .resolvingSymlinksInPath()
    let scratchRoot = resolveScratchRoot(productsDirectory: productsDirectory)
    let fileManager = FileManager.default

    var includeDirectories = Set<String>([productsDirectory.path])
    let classicModules = productsDirectory.appending(path: "Modules")
    if fileManager.fileExists(atPath: classicModules.path) {
      includeDirectories.insert(classicModules.path)
    }

    var explicitModuleMaps: [String: String] = [:]
    let registerModuleMap = { (url: URL) in
      guard let text = try? String(contentsOf: url, encoding: .utf8),
        !text.contains("-Swift.h")
      else {
        return
      }
      includeDirectories.insert(url.deletingLastPathComponent().path)
      if url.lastPathComponent != "module.modulemap"
        || url.deletingLastPathComponent().pathExtension == "build"
      {
        let key = self.moduleName(inModuleMap: text) ?? url.lastPathComponent
        if explicitModuleMaps[key] == nil {
          explicitModuleMaps[key] = url.path
        }
      }
    }

    let checkoutsDirectory = scratchRoot.appending(path: "checkouts")
    if let enumerator = fileManager.enumerator(
      at: checkoutsDirectory,
      includingPropertiesForKeys: [.isDirectoryKey],
      options: [.skipsHiddenFiles]
    ) {
      for case let url as URL in enumerator {
        let path = url.path
        if path.contains("/Benchmarks/") {
          enumerator.skipDescendants()
          continue
        }
        if url.lastPathComponent == "include",
          (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        {
          includeDirectories.insert(path)
        } else if url.pathExtension == "modulemap" {
          registerModuleMap(url)
        }
      }
    }

    let generatedMaps = scratchRoot.appending(path: "out/Intermediates.noindex/GeneratedModuleMaps")
    if let entries = try? fileManager.contentsOfDirectory(
      at: generatedMaps, includingPropertiesForKeys: nil)
    {
      for entry in entries.sorted(by: { $0.path < $1.path }) where entry.pathExtension == "modulemap"
      {
        registerModuleMap(entry)
      }
    }
    if let entries = try? fileManager.contentsOfDirectory(
      at: productsDirectory, includingPropertiesForKeys: nil)
    {
      for entry in entries.sorted(by: { $0.path < $1.path }) where entry.pathExtension == "build" {
        let map = entry.appending(path: "module.modulemap")
        if fileManager.fileExists(atPath: map.path) {
          registerModuleMap(map)
        }
      }
    }

    let sdkProcess = Process()
    let sdkPipe = Pipe()
    sdkProcess.executableURL = URL(filePath: "/usr/bin/xcrun")
    sdkProcess.arguments = ["--show-sdk-path"]
    sdkProcess.standardOutput = sdkPipe
    try sdkProcess.run()
    let sdkPath = String(
      decoding: sdkPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    sdkProcess.waitUntilExit()
    XCTAssertEqual(sdkProcess.terminationStatus, 0, "xcrun --show-sdk-path failed")

    let candidateCaches = [
      scratchRoot.appending(path: "out/ModuleCache.noindex"),
      productsDirectory.appending(path: "ModuleCache"),
      fileManager.temporaryDirectory.appending(path: "arkdeck-api-baseline-modules"),
    ]
    let moduleCache =
      candidateCaches.first(where: { fileManager.fileExists(atPath: $0.path) })
      ?? candidateCaches[2]
    try fileManager.createDirectory(at: moduleCache, withIntermediateDirectories: true)

    var arguments = [
      "swiftc", "-typecheck",
      "-target", "arm64-apple-macosx27.0",
      "-sdk", sdkPath,
      "-module-name", "ArkDeckKitAPIBaseline",
      "-module-cache-path", moduleCache.path,
      "-Werror", "DeprecatedDeclaration",
      "-enable-upcoming-feature", "NonisolatedNonsendingByDefault",
      "-enable-upcoming-feature", "InferIsolatedConformances",
      "-enable-upcoming-feature", "MemberImportVisibility",
    ]
    for directory in includeDirectories.sorted() {
      arguments.append(contentsOf: ["-I", directory])
    }
    for key in explicitModuleMaps.keys.sorted() {
      if let mapPath = explicitModuleMaps[key] {
        arguments.append(contentsOf: ["-Xcc", "-fmodule-map-file=\(mapPath)"])
      }
    }
    return arguments
  }

  private func runTypecheck(baseArguments: [String], sources: [URL]) throws -> (Int32, String) {
    let output = Pipe()
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/xcrun")
    process.arguments = baseArguments + sources.map(\.path)
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let transcript = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: transcript, as: UTF8.self))
  }

  func testExternalConsumerBaselineBuildsAgainstThePublishedPublicAPI() throws {
    let baselineSourcesDir = packageRoot().appending(path: "APIBaseline/Sources/APIBaseline")
    var isDirectory: ObjCBool = false
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: baselineSourcesDir.path, isDirectory: &isDirectory)
        && isDirectory.boolValue,
      "API baseline sources directory is missing at \(baselineSourcesDir.path)")

    let sources = try FileManager.default.contentsOfDirectory(
      at: baselineSourcesDir, includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "swift" }
    .sorted { $0.path < $1.path }
    XCTAssertFalse(sources.isEmpty, "API baseline contains no Swift sources")

    let baseArguments = try typecheckArguments()
    let (status, transcript) = try runTypecheck(baseArguments: baseArguments, sources: sources)
    XCTAssertEqual(
      status, 0,
      "external-consumer API baseline no longer compiles — the published "
        + "public API lost something a repository-external importer needs:\n"
        + transcript)

    // Prove the fast typecheck enforces the external-consumer boundary:
    // package-scoped symbols in ArkDeckCore must remain invisible without -package-name.
    let probeDirectory = FileManager.default.temporaryDirectory
      .appending(path: "arkdeck-api-baseline-probe-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: probeDirectory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: probeDirectory) }
    let probeFile = probeDirectory.appending(path: "PackageVisibilityProbe.swift")
    try "import ArkDeckCore\nlet _ = SHA256Hex.self\n".write(
      to: probeFile, atomically: true, encoding: .utf8)
    let (probeStatus, _) = try runTypecheck(baseArguments: baseArguments, sources: [probeFile])
    XCTAssertNotEqual(
      probeStatus, 0,
      "API baseline typecheck must reject package-scoped ArkDeckKit symbols")
  }
}
