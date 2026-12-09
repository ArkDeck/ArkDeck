// Architecture boundary contract (docs/ArchitectureRules.md).
//
// These tests are structural fitness functions: they read Package.swift, the
// Xcode project and the source tree and fail when a dependency edge, an
// import, a target or a token crosses a boundary that the compiler alone
// cannot see.
//
// The shape they defend (CHG-2026-064, CHG-2026-089):
//
//   External agent / macOS App decides -> Pure Swift Runtime admits and
//   executes -> Provider operates -> Artifact proves
//
// Concretely:
//   - ArkDeck targets macOS exclusively with a pure Swift architecture
//     (CHG-2026-089 supersedes CHG-2026-074 / CHG-2026-078). The layered Swift
//     Runtime, Daemon (arkdeck-agentd), and CLI (arkdeck) live in ArkDeckKit
//     under the dependency matrix below.
//   - ArkDeck.app stands strictly on ArkDeckClientKit, ArkDeckCore, and
//     ArkDeckTraceAdapter and talks to arkdeck-agentd over signed XPC
//     (com.arkdeck.agentd). Linking or importing ArkDeckWorkflows or any other
//     Runtime layer from the GUI App is forbidden.
//   - There is no in-process decision plane (ArkDeckHarness stays permanently
//     forbidden) and no model surface or raw shell command API.
//
// When one of these tests fails, the fix is almost never to edit the test.
// Widening a matrix entry is an architecture decision and belongs in the same
// review as the code that needs it.

import Foundation
import XCTest

final class ArchitectureBoundaryContractTests: XCTestCase {

  // MARK: - Layer matrix (single source of truth for these tests)

  /// Allowed `import` edges between ArkDeck modules, keyed by target name.
  /// A target may import strictly fewer modules than listed, never more.
  /// Executable composition roots are deliberately wide; library layers are
  /// deliberately narrow.
  private static let allowedImports: [String: Set<String>] = [
    "ArkDeckCore": [],
    "ArkDeckClientKit": ["ArkDeckCore"],
    "ArkDeckTraceAdapter": [],
    "ArkDeckProcess": ["ArkDeckCore"],
    "ArkDeckRuntime": ["ArkDeckCore"],
    "ArkDeckOpenHarmony": ["ArkDeckCore", "ArkDeckProcess"],
    "ArkDeckStorage": ["ArkDeckCore"],
    // ArkForgeProtocol and ArkForgeClient are external SDK products owned by
    // ArkForge. This matrix lists only ArkDeck-to-ArkDeck edges.
    "ArkDeckWorkflows": [
      "ArkDeckClientKit",
      "ArkDeckCore", "ArkDeckProcess", "ArkDeckRuntime", "ArkDeckOpenHarmony", "ArkDeckStorage",
    ],
    "ArkDeckAgentComposition": [
      "ArkDeckCore", "ArkDeckProcess", "ArkDeckRuntime", "ArkDeckStorage",
      "ArkDeckWorkflows", "ArkDeckAgentClient",
    ],
    "ArkDeckAgentClient": ["ArkDeckCore"],
    "ArkDeckBootstrap": ["ArkDeckCore"],
    "ArkDeckLaunchAgent": ["ArkDeckCore"],
    "ArkDeckAgentDaemon": [
      "ArkDeckClientKit", "ArkDeckCore", "ArkDeckStorage", "ArkDeckWorkflows",
    ],
    "ArkDeckCLI": [
      "ArkDeckClientKit", "ArkDeckCore", "ArkDeckRuntime", "ArkDeckWorkflows",
      "ArkDeckAgentComposition", "ArkDeckAgentClient", "ArkDeckBootstrap", "ArkDeckLaunchAgent",
    ],
    "ArkDeckAgentDaemonMain": [
      "ArkDeckAgentDaemon", "ArkDeckAgentComposition", "ArkDeckClientKit", "ArkDeckCore",
      "ArkDeckBootstrap", "ArkDeckLaunchAgent", "ArkDeckRuntime", "ArkDeckStorage",
      "ArkDeckTraceAdapter", "ArkDeckWorkflows",
    ],
  ]

  /// Test-only executables and their permitted ArkDeckKit dependencies.
  private static let fixtureTargets: [String: Set<String>] = [
    "ArkDeckFakeHDCFixture": [],
    "ArkDeckFakeHapSignerFixture": [],
    "ArkDeckJournalCrashFixture": ["ArkDeckCore", "ArkDeckStorage"],
    "ArkDeckRuntimePortFixture": ["ArkDeckRuntime"],
    "ArkDeckEngineCrashFixture": [
      "ArkDeckBootstrap", "ArkDeckCore", "ArkDeckOpenHarmony", "ArkDeckStorage",
      "ArkDeckWorkflows", "ArkDeckLaunchAgent",
    ],
    "ArkDeckRuntimeSoakFixture": [
      "ArkDeckAgentClient", "ArkDeckAgentDaemon", "ArkDeckCore", "ArkDeckOpenHarmony",
      "ArkDeckStorage", "ArkDeckWorkflows",
    ],
  ]

  /// The package's test targets and the maximum ArkDeckKit modules each may link.
  private static let testTargets: [String: Set<String>] = [
    "ArkDeckClientKitTests": ["ArkDeckClientKit", "ArkDeckCore"],
    "ArkDeckCoreTests": ["ArkDeckCore"],
    "ArkDeckTraceAdapterTests": ["ArkDeckTraceAdapter"],
    "ArkDeckContractTests": [
      "ArkDeckClientKit", "ArkDeckCore", "ArkDeckProcess", "ArkDeckRuntime",
      "ArkDeckOpenHarmony", "ArkDeckWorkflows", "ArkDeckAgentComposition", "ArkDeckStorage",
      "ArkDeckAgentDaemon", "ArkDeckAgentClient", "ArkDeckBootstrap", "ArkDeckLaunchAgent",
      "ArkDeckCLI", "ArkDeckFakeHDCFixture", "ArkDeckFakeHapSignerFixture",
    ],
  ]

  /// Permanently forbidden targets whose names and source directories must never
  /// return: the in-process decision plane removed by CHG-2026-064.
  private static let forbiddenTargets: [(target: String, path: String)] = [
    ("ArkDeckHarness", "Sources/ArkDeckHarness"),
  ]

  /// Where each allowed non-test target's sources live, relative to the package
  /// root, plus any subdirectories belonging to a carved-out target.
  private static let targetRoots: [(target: String, path: String, carveOuts: [String])] = [
    ("ArkDeckCore", "Sources/ArkDeckCore", []),
    ("ArkDeckClientKit", "Sources/ArkDeckClientKit", []),
    ("ArkDeckTraceAdapter", "Sources/ArkDeckTraceAdapter", []),
    ("ArkDeckProcess", "Sources/ArkDeckProcess", []),
    ("ArkDeckRuntime", "Sources/ArkDeckRuntime", []),
    ("ArkDeckOpenHarmony", "Sources/ArkDeckOpenHarmony", []),
    ("ArkDeckStorage", "Sources/ArkDeckStorage", []),
    ("ArkDeckWorkflows", "Sources/ArkDeckWorkflows", ["AgentComposition"]),
    ("ArkDeckAgentComposition", "Sources/ArkDeckWorkflows/AgentComposition", []),
    ("ArkDeckAgentClient", "Sources/ArkDeckAgentClient", []),
    ("ArkDeckBootstrap", "Sources/ArkDeckBootstrap", []),
    ("ArkDeckLaunchAgent", "LaunchAgents", []),
    ("ArkDeckAgentDaemon", "Sources/ArkDeckAgentDaemon", []),
    ("ArkDeckCLI", "Sources/ArkDeckCLI", []),
    ("ArkDeckAgentDaemonMain", "Sources/ArkDeckAgentDaemonMain", []),
  ]

  // MARK: - 1. Manifest targets and layer matrix

  /// Every declared target in Package.swift must belong to the approved pure-Swift
  /// macOS layer matrix, fixtures, or test targets, and ArkDeckHarness may never return.
  func testThePackageDeclaresOnlyAllowedTargets() throws {
    let targets = try Self.parseTargets(manifest: manifestText())
    XCTAssertFalse(targets.isEmpty, "no targets parsed from Package.swift")
    let known = Set(Self.allowedImports.keys)
      .union(Self.fixtureTargets.keys)
      .union(Self.testTargets.keys)
    let unknown = Set(targets.keys).subtracting(known)
    XCTAssertEqual(
      unknown, [],
      "Package.swift declares unknown target(s) outside docs/ArchitectureRules.md: \(unknown.sorted())")
    XCTAssertEqual(
      Set(targets.keys), known,
      "Package.swift targets drifted from the pure-Swift macOS architecture matrix (CHG-2026-089)")
    let manifest = try manifestText()
    XCTAssertTrue(
      manifest.contains(#".executable(name: "arkdeck","#),
      "pure Swift arkdeck CLI executable must be declared")
    XCTAssertTrue(
      manifest.contains(#".executable(name: "arkdeck-agentd","#),
      "pure Swift arkdeck-agentd daemon executable must be declared")
    XCTAssertTrue(
      manifest.contains("https://github.com/ArkDeck/ArkForge.git"),
      "ArkForge SwiftPM SDK pin must be declared")
    for (name, path) in Self.forbiddenTargets {
      XCTAssertNil(targets[name], "\(name) is permanently forbidden (CHG-2026-064)")
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: packageRoot().appending(path: path).path),
        "\(path) returned; the in-process decision plane is permanently forbidden (CHG-2026-064)")
    }
  }

  /// Every present library, executable, fixture, and test target links only its
  /// permitted ArkDeckKit dependencies.
  func testPresentTargetsLinkOnlyTheLayerMatrix() throws {
    let targets = try Self.parseTargets(manifest: manifestText())
    for (name, dependencies) in targets {
      let arkdeck = dependencies.filter { $0.hasPrefix("ArkDeck") }
      if let allowed = Self.allowedImports[name] {
        XCTAssertEqual(
          arkdeck.subtracting(allowed), [],
          "\(name) declares forbidden dependencies; allowed: \(allowed.sorted())")
      } else if let allowed = Self.testTargets[name] {
        XCTAssertEqual(
          arkdeck.subtracting(allowed), [],
          "test target \(name) links forbidden targets \(arkdeck.subtracting(allowed).sorted())")
      } else if let allowed = Self.fixtureTargets[name] {
        XCTAssertEqual(
          arkdeck.subtracting(allowed), [],
          "fixture target \(name) links forbidden targets \(arkdeck.subtracting(allowed).sorted())")
      }
    }
  }

  /// Every present source file's ArkDeck imports respect the matrix.
  func testSourceImportsRespectLayerMatrix() throws {
    let presentTargets = Set(try Self.parseTargets(manifest: manifestText()).keys)
    var checkedFiles = 0
    for (target, path, carveOuts) in Self.targetRoots {
      guard presentTargets.contains(target) else { continue }
      let allowed = Self.allowedImports[target] ?? []
      for file in try swiftFiles(under: path, excluding: carveOuts) {
        checkedFiles += 1
        let violations = try arkdeckImports(of: file).subtracting(allowed).subtracting([target])
        XCTAssertTrue(
          violations.isEmpty,
          "\(relative(file)) imports \(violations.sorted()) but target \(target) may only "
            + "import \(allowed.sorted()) (docs/ArchitectureRules.md)")
      }
    }
    XCTAssertGreaterThan(checkedFiles, 100, "layout drifted: too few files scanned")
  }

  func testArkTraceEngineIsPinnedAndNeverCopiedIntoArkDeckKit() throws {
    let revision = "1d0e02fbe571fe5af6a99b6fe2b3c764fc488400"
    let manifest = try manifestText()
    XCTAssertTrue(manifest.contains("https://github.com/ArkDeck/ArkTrace.git"))
    XCTAssertTrue(manifest.contains("revision: \"\(revision)\""))
    for directory in [
      "ArkDeckTraceCore", "ArkDeckTraceParser", "ArkDeckTraceStore",
      "ArkDeckTraceRuntime", "ArkDeckTraceAnalysis", "ArkDeckTraceRendering",
      "ArkDeckTraceAppSupport", "ArkDeckTraceCLI", "ArkDeckTraceCLIExecutable",
      "ArkDeckTraceCLIResourceFixtures", "ArkDeckTraceSignalShim", "ArkForgeIPC",
    ] {
      XCTAssertFalse(
        FileManager.default.fileExists(
          atPath: packageRoot().appending(path: "Sources/\(directory)").path),
        "\(directory) is a forbidden copy of a pinned dependency")
    }
    let project = try String(
      contentsOf: repositoryRoot().appending(path: "apple/ArkDeck.xcodeproj/project.pbxproj"),
      encoding: .utf8)
    XCTAssertTrue(project.contains("XCRemoteSwiftPackageReference \"ArkTrace\""))
    XCTAssertTrue(project.contains("revision = \(revision);"))
    for resolvedPath in [
      "apple/Packages/ArkDeckKit/Package.resolved",
      "apple/ArkDeck.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
    ] {
      let resolved = try String(
        contentsOf: repositoryRoot().appending(path: resolvedPath), encoding: .utf8)
      XCTAssertTrue(resolved.contains("\"identity\" : \"arktrace\""), resolvedPath)
      XCTAssertTrue(resolved.contains("\"revision\" : \"\(revision)\""), resolvedPath)
    }
  }

  // MARK: - 2. No decision plane, no model, no raw command

  func testNoModelSurfaceOrRawCommandAPIExists() throws {
    let presentTargets = Set(try Self.parseTargets(manifest: manifestText()).keys)
    let modelTokens = [
      "HarnessAgentModelGateway", "HarnessAgentOpenAIGateway", "HarnessAgentLoop",
      "ARKDECK_HARNESS_MODEL_", "api.openai.com", "Authorization: Bearer", "chat/completions",
      "import ArkDeckHarness",
    ]
    let rawCommand =
      "public\\s+(func|init)[^{]*\\b(command|shellCommand|shellScript|commandLine|rawCommand)"
      + "\\s*:\\s*String"
    var scanned = 0
    for (target, path, carveOuts) in Self.targetRoots {
      guard presentTargets.contains(target) else { continue }
      for file in try swiftFiles(under: path, excluding: carveOuts) {
        scanned += 1
        let code = try codeWithoutComments(of: file)
        for token in modelTokens {
          XCTAssertFalse(
            code.contains(token),
            "\(relative(file)): names \(token); decisions come from external agents")
        }
        XCTAssertNil(
          code.range(of: rawCommand, options: .regularExpression),
          "\(relative(file)): public API accepts a raw command string")
      }
    }
    XCTAssertGreaterThan(scanned, 100, "the scan covered almost nothing")
  }

  /// The App admits only the standalone daemon's identity; the retired
  /// façade's identifier may not return to its code requirement.
  func testTheAppAdmitsOnlyTheStandaloneDaemonIdentity() throws {
    let code = try codeWithoutComments(
      of: packageRoot().appending(path: "Sources/ArkDeckCore/AgentXPCContract.swift"))
    XCTAssertTrue(code.contains(#"identifier \"com.arkdeck.agentd\"""#))
    XCTAssertFalse(code.contains("com.arkdeck.agentd.facade"))
  }

  // MARK: - 3. The App stands on ClientKit (never links Workflows or Runtime)

  /// The ArkDeckKit products each target of `apple/ArkDeck.xcodeproj` may link, and
  /// so import. The App reaches the Swift Runtime daemon through ClientKit + XPC alone.
  private static let xcodeTargetProducts: [String: Set<String>] = [
    "ArkDeck": ["ArkDeckClientKit", "ArkDeckCore", "ArkDeckTraceAdapter"],
    "ArkDeckHDCUITests": ["ArkDeckClientKit", "ArkDeckCore"],
  ]

  private static let xcodeTargetSources: [String: String] = [
    "ArkDeck": "apple/ArkDeckApp",
    "ArkDeckHDCUITests": "apple/ArkDeckAppUITests",
  ]

  func testTheAppLinksAndImportsOnlyClientKitCoreAndTheTraceAdapter() throws {
    let project = try String(
      contentsOf: repositoryRoot().appending(path: "apple/ArkDeck.xcodeproj/project.pbxproj"),
      encoding: .utf8)
    let linked = try Self.arkDeckKitProductsByXcodeTarget(project: project)
    XCTAssertEqual(
      Set(linked.keys), Set(Self.xcodeTargetProducts.keys),
      "apple/ArkDeck.xcodeproj's targets drifted from xcodeTargetProducts")
    for (target, products) in linked.sorted(by: { $0.key < $1.key }) {
      let allowed = Self.xcodeTargetProducts[target] ?? []
      XCTAssertTrue(
        products.isSubset(of: allowed),
        "Xcode target \(target) links \(products.subtracting(allowed).sorted()) but may link "
          + "only \(allowed.sorted()) from ArkDeckKit")
    }
    var checkedFiles = 0
    for (target, directory) in Self.xcodeTargetSources.sorted(by: { $0.key < $1.key }) {
      let allowed = Self.xcodeTargetProducts[target] ?? []
      for file in try repositorySwiftFiles(under: directory) {
        checkedFiles += 1
        let imports = try arkdeckImports(of: file)
        XCTAssertTrue(
          imports.isSubset(of: allowed),
          "\(file.lastPathComponent) imports \(imports.subtracting(allowed).sorted()), which "
            + "Xcode target \(target) does not link")
      }
    }
    XCTAssertGreaterThan(checkedFiles, 30, "App layout drifted: too few files scanned")
  }

  // MARK: - Helpers

  private func manifestText() throws -> String {
    try String(contentsOf: packageRoot().appending(path: "Package.swift"), encoding: .utf8)
  }

  /// `(name, declared dependency names)` for every target in the manifest: a
  /// balanced-parenthesis scan over the target blocks, then the quoted strings
  /// of their `dependencies: [...]` arrays.
  private static func parseTargets(manifest: String) throws -> [String: Set<String>] {
    var result: [String: Set<String>] = [:]
    for opener in [".target(", ".executableTarget(", ".testTarget("] {
      var search = manifest.startIndex
      while let start = manifest.range(of: opener, range: search..<manifest.endIndex) {
        var depth = 1
        var index = start.upperBound
        while index < manifest.endIndex, depth > 0 {
          switch manifest[index] {
          case "(": depth += 1
          case ")": depth -= 1
          default: break
          }
          index = manifest.index(after: index)
        }
        let block = String(manifest[start.upperBound..<index])
        search = index
        guard let name = quotedStrings(after: "name:", in: block, single: true).first else {
          continue
        }
        var dependencies: Set<String> = []
        if let range = block.range(of: "dependencies:") {
          let tail = String(block[range.upperBound...])
          if let open = tail.firstIndex(of: "["), let close = tail.firstIndex(of: "]"),
            open < close
          {
            dependencies = Set(quotedStrings(after: nil, in: String(tail[open...close]), single: false))
          }
        }
        result[name] = dependencies
      }
    }
    return result
  }

  private static func quotedStrings(after label: String?, in text: String, single: Bool)
    -> [String]
  {
    var scope = Substring(text)
    if let label {
      guard let range = scope.range(of: label) else { return [] }
      scope = scope[range.upperBound...]
    }
    var results: [String] = []
    while let open = scope.firstIndex(of: "\"") {
      let afterOpen = scope.index(after: open)
      guard let close = scope[afterOpen...].firstIndex(of: "\"") else { break }
      results.append(String(scope[afterOpen..<close]))
      if single { return results }
      scope = scope[scope.index(after: close)...]
    }
    return results
  }

  /// Each native target's ArkDeckKit package products, read from its
  /// `packageProductDependencies` and the project's product declarations.
  private static func arkDeckKitProductsByXcodeTarget(
    project: String
  ) throws -> [String: Set<String>] {
    let identifier = "[0-9A-Za-z]+"
    // The local package path is relative to the project directory (apple/), so the
    // pbxproj still names Packages/ArkDeckKit rather than a repository-root path.
    let localPackage = try NSRegularExpression(
      pattern: "(\(identifier)) /\\* XCLocalSwiftPackageReference \"Packages/ArkDeckKit\" \\*/ = \\{")
    let fullRange = NSRange(project.startIndex..., in: project)
    guard let packageMatch = localPackage.firstMatch(in: project, range: fullRange),
      let packageRange = Range(packageMatch.range(at: 1), in: project)
    else {
      XCTFail("apple/ArkDeck.xcodeproj no longer references Packages/ArkDeckKit")
      return [:]
    }
    let packageID = String(project[packageRange])
    var productsByID: [String: String] = [:]
    let productDeclaration = try NSRegularExpression(
      pattern: "(\(identifier)) /\\*[^*]*\\*/ = \\{\\s*isa = XCSwiftPackageProductDependency;"
        + "\\s*package = (\(identifier)) /\\*[^*]*\\*/;\\s*productName = ([A-Za-z0-9_]+);")
    for match in productDeclaration.matches(in: project, range: fullRange) {
      guard let id = Range(match.range(at: 1), in: project),
        let package = Range(match.range(at: 2), in: project),
        let name = Range(match.range(at: 3), in: project),
        String(project[package]) == packageID
      else { continue }
      productsByID[String(project[id])] = String(project[name])
    }
    var result: [String: Set<String>] = [:]
    let nativeTarget = try NSRegularExpression(
      pattern: "= \\{\\s*isa = PBXNativeTarget;(.*?)\\n\\t\\t\\};",
      options: [.dotMatchesLineSeparators])
    let targetName = try NSRegularExpression(pattern: "\\n\\t\\t\\tname = ([^;]+);")
    let dependencies = try NSRegularExpression(
      pattern: "packageProductDependencies = \\((.*?)\\);", options: [.dotMatchesLineSeparators])
    let reference = try NSRegularExpression(pattern: "(\(identifier)) /\\*")
    for match in nativeTarget.matches(in: project, range: fullRange) {
      guard let bodyRange = Range(match.range(at: 1), in: project) else { continue }
      let body = String(project[bodyRange])
      let bodyRangeNS = NSRange(body.startIndex..., in: body)
      guard let nameMatch = targetName.firstMatch(in: body, range: bodyRangeNS),
        let nameRange = Range(nameMatch.range(at: 1), in: body)
      else {
        XCTFail("a PBXNativeTarget has no name")
        continue
      }
      var products: Set<String> = []
      if let list = dependencies.firstMatch(in: body, range: bodyRangeNS),
        let listRange = Range(list.range(at: 1), in: body)
      {
        let entries = String(body[listRange])
        for entry in reference.matches(
          in: entries, range: NSRange(entries.startIndex..., in: entries))
        {
          guard let idRange = Range(entry.range(at: 1), in: entries),
            let product = productsByID[String(entries[idRange])]
          else { continue }
          products.insert(product)
        }
      }
      result[String(body[nameRange]).trimmingCharacters(in: CharacterSet(charactersIn: "\""))] =
        products
    }
    return result
  }

  private func packageRoot() -> URL {
    // …/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift -> package root
    URL(filePath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func repositoryRoot() -> URL {
    packageRoot().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  private func relative(_ url: URL) -> String {
    let root = packageRoot().standardizedFileURL.path + "/"
    let path = url.standardizedFileURL.path
    return path.hasPrefix(root) ? String(path.dropFirst(root.count)) : path
  }

  private func swiftFiles(under relativePath: String, excluding carveOuts: [String] = []) throws
    -> [URL]
  {
    let root = packageRoot().appending(path: relativePath)
    let excludedPrefixes = carveOuts.map { root.appending(path: $0).standardizedFileURL.path + "/" }
    return try swiftFiles(in: root, named: relativePath).filter { url in
      let path = url.standardizedFileURL.path
      return !excludedPrefixes.contains(where: { path.hasPrefix($0) })
    }
  }

  private func repositorySwiftFiles(under directory: String) throws -> [URL] {
    try swiftFiles(
      in: repositoryRoot().appending(path: directory, directoryHint: .isDirectory),
      named: directory)
  }

  private func swiftFiles(in root: URL, named name: String) throws -> [URL] {
    guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
    else {
      XCTFail("cannot enumerate \(name)")
      return []
    }
    let files = enumerator.compactMap { entry -> URL? in
      guard let url = entry as? URL, url.pathExtension == "swift" else { return nil }
      return url.standardizedFileURL
    }
    XCTAssertFalse(files.isEmpty, "no Swift sources under \(name) — layout drifted")
    return files.sorted { $0.path < $1.path }
  }

  private func arkdeckImports(of file: URL) throws -> Set<String> {
    let code = try String(contentsOf: file, encoding: .utf8)
    let regex = try NSRegularExpression(
      pattern: "^\\s*(?:@testable\\s+|@_exported\\s+)?import\\s+([A-Za-z_][A-Za-z0-9_]*)",
      options: [.anchorsMatchLines])
    var result: Set<String> = []
    regex.enumerateMatches(in: code, range: NSRange(code.startIndex..., in: code)) { match, _, _ in
      guard let match, let range = Range(match.range(at: 1), in: code) else { return }
      let module = String(code[range])
      if module.hasPrefix("ArkDeck") { result.insert(module) }
    }
    return result
  }

  /// Strips line and block comments so the token scans judge code, not prose.
  /// String literals stay: a forbidden fragment inside one is what they catch.
  private func codeWithoutComments(of file: URL) throws -> String {
    let raw = try String(contentsOf: file, encoding: .utf8)
    var lines: [String] = []
    var inBlockComment = false
    for line in raw.split(separator: "\n", omittingEmptySubsequences: false) {
      var text = String(line)
      if inBlockComment {
        guard let end = text.range(of: "*/") else { continue }
        text = String(text[end.upperBound...])
        inBlockComment = false
      }
      while let start = text.range(of: "/*") {
        if let end = text.range(of: "*/", range: start.upperBound..<text.endIndex) {
          text.removeSubrange(start.lowerBound..<end.upperBound)
        } else {
          text = String(text[..<start.lowerBound])
          inBlockComment = true
          break
        }
      }
      if let comment = text.range(of: "//") {
        text = String(text[..<comment.lowerBound])
      }
      lines.append(text)
    }
    return lines.joined(separator: "\n")
  }
}

/// `AFA-AC-1`: Rockchip lowering remains outside product Swift code; `arkforged`
/// owns the complete RockUSB protocol vocabulary (CHG-2026-059).
final class RockchipLoweringRemovalContractTests: XCTestCase {

  private func productSwiftFiles() throws -> [(path: String, source: String)] {
    let root = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "Sources", directoryHint: .isDirectory)
    var out: [(String, String)] = []
    let walker = FileManager.default.enumerator(
      at: root, includingPropertiesForKeys: nil)
    while let url = walker?.nextObject() as? URL {
      guard url.pathExtension == "swift" else { continue }
      out.append((url.path, try String(contentsOf: url, encoding: .utf8)))
    }
    return out
  }

  private func codeOnly(_ source: String) -> String {
    source.split(separator: "\n", omittingEmptySubsequences: false)
      .map { line -> Substring in
        let trimmed = line.drop(while: { $0 == " " })
        if trimmed.hasPrefix("//") { return "" }
        if let comment = line.range(of: "//") { return line[line.startIndex..<comment.lowerBound] }
        return line
      }
      .joined(separator: "\n")
  }

  func testProductCodeNeverPhrasesARockchipWriteOrSectorRead() throws {
    let delegated = [
      "\"ld\"", "\"rd\"", "\"wlx\"", "\"wl\"", "\"rl\"", "\"ppt\"",
      "\"db\"", "\"gpt\"", "\"ul\"", "\"ef\"",
    ]
    for (path, source) in try productSwiftFiles() {
      let code = codeOnly(source)
      for verb in delegated {
        XCTAssertFalse(
          code.contains(verb),
          "\(path) phrases \(verb) as an argv element; that lowering is arkforged's "
            + "(CHG-2026-059)")
      }
    }
  }

  func testTheReadDomainLessonSurvivedItsCode() throws {
    let repoRoot = URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let index = repoRoot.appending(path: "docs/design/rockchip-read-domain.md")
    let text = try String(contentsOf: index, encoding: .utf8)
    XCTAssertTrue(text.contains("AD-006"), "the read-domain index must cite AD-006")
    XCTAssertTrue(text.contains("AD-019"), "and its independent reproduction, AD-019")
    XCTAssertTrue(text.contains("0xCC"), "and name what the window returns")
    XCTAssertTrue(text.contains("65536"), "and where the window ends")
  }
}
