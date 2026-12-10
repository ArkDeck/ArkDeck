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
  /// `TASK-XPA-001`: a registered project's `show` answers through the control
  /// plane so its result shape enters the recorded corpus, and it keeps the
  /// same §7.9 promise as discovery: the host root never crosses.
  func testARegisteredWorkspaceProjectShowsThroughTheControlPlane() async throws {
    let (handler, _) = try makeStack(workspaceProjects: [
      WorkspaceProjectPublication(
        projectRef: "demo-app", kind: "primary", available: true, reasonCode: nil, reason: nil,
        allowedFileGlobs: ["entry/src/**"],
        presets: [.init(presetRef: "debug", kind: "build", timeoutSeconds: 900)],
        operations: [
          .init(reference: "workspace.build-openharmony@1", available: true, reasonCode: nil, reason: nil)
        ])
    ])
    let shown = try await request(
      handler, method: "workspace.project.show", params: ["projectRef": .string("demo-app")])
    XCTAssertTrue(shown.ok, shown.error?.message ?? "-")
    guard case .object(let project)? = shown.result else {
      return XCTFail("workspace.project.show must answer the project")
    }
    XCTAssertEqual(project["projectRef"], .string("demo-app"))
    let rendered = String(
      data: try JSONEncoder().encode(shown.result ?? .null), encoding: .utf8) ?? ""
    XCTAssertTrue(rendered.contains("debug"), "preset refs are published")
    XCTAssertFalse(rendered.contains("private-demo-app"), "the host root never crosses the control plane")
  }

  /// `TASK-XPA-015`: `show` publishes the same per-operation answer as
  /// discovery. An operation the composition could not offer carries its code
  /// and reason there too — the project's own view is where a caller looks for
  /// what to install — so its result shape enters the recorded corpus with
  /// both members as text.
  func testAShownWorkspaceProjectSaysWhyAnOperationIsUnavailable() async throws {
    let (handler, _) = try makeStack(workspaceProjects: [
      WorkspaceProjectPublication(
        projectRef: "demo-app", kind: "primary", available: true, reasonCode: nil, reason: nil,
        allowedFileGlobs: ["entry/src/**"],
        presets: [.init(presetRef: "debug", kind: "build", timeoutSeconds: 900)],
        operations: [
          .init(
            reference: "workspace.build-openharmony@1", available: true, reasonCode: nil,
            reason: nil),
          .init(
            reference: "workspace.inspect-git-status@1", available: false,
            reasonCode: "workspace_preset_unavailable", reason: "workspace.presetUnavailable"),
        ])
    ])
    let shown = try await request(
      handler, method: "workspace.project.show", params: ["projectRef": .string("demo-app")])
    XCTAssertTrue(shown.ok, shown.error?.message ?? "-")
    guard case .object(let project)? = shown.result,
      case .array(let operations)? = project["operations"]
    else { return XCTFail("workspace.project.show must answer the project's operations") }
    XCTAssertEqual(
      operations,
      [
        .object([
          "reference": .string("workspace.build-openharmony@1"),
          "availability": .string("available"), "reasonCode": .null, "reason": .null,
        ]),
        .object([
          "reference": .string("workspace.inspect-git-status@1"),
          "availability": .string("unavailable"),
          "reasonCode": .string("workspace_preset_unavailable"),
          "reason": .string("workspace.presetUnavailable"),
        ]),
      ])
  }

  /// §7.9: an unknown reference is `workspaceReferenceNotFound`, which is not
  /// `notFound`. The two send a caller somewhere different — one to a
  /// different identity, the other to `workspace project list`.
  func testAnUnregisteredWorkspaceReferenceHasItsOwnCode() async throws {
    let (handler, _) = try makeStack(workspaceProjects: [
      WorkspaceProjectPublication(
        projectRef: "demo-app", kind: "primary", available: true, reasonCode: nil, reason: nil,
        allowedFileGlobs: [], presets: [.init(presetRef: "debug", kind: "build",
          timeoutSeconds: 900)],
        operations: [])
    ])
    let unknownProject = try await request(
      handler, method: "workspace.project.show", params: ["projectRef": .string("nope")])
    XCTAssertFalse(unknownProject.ok)
    XCTAssertEqual(unknownProject.error?.code, "workspaceReferenceNotFound")

    let unknownPreset = try await request(
      handler, method: "workspace.preset.show",
      params: ["projectRef": .string("demo-app"), "presetRef": .string("nope")])
    XCTAssertFalse(unknownPreset.ok)
    XCTAssertEqual(unknownPreset.error?.code, "invalidInput")

    // The kind filter is a closed set; a value outside it is a bad argument
    // rather than an empty list, which would read as "this project has none".
    let badKind = try await request(
      handler, method: "workspace.preset.list",
      params: ["projectRef": .string("demo-app"), "kind": .string("sideways")])
    XCTAssertFalse(badKind.ok)
    XCTAssertEqual(badKind.error?.code, "invalidInput")

    let filtered = try await request(
      handler, method: "workspace.preset.list",
      params: ["projectRef": .string("demo-app"), "kind": .string("test")])
    XCTAssertTrue(filtered.ok)
    guard case .object(let collection)? = filtered.result, case .array(let rows)? = collection["presets"] else {
      return XCTFail("the preset list must be an array")
    }
    XCTAssertTrue(rows.isEmpty, "no test preset is registered, and that is not an error")
  }

  /// A project the daemon was configured with and could not resolve is
  /// published, not omitted. An empty list would mean both "nothing
  /// configured" and "configured but unusable", and only the second is
  /// something an operator can act on.
  func testAnUnresolvedWorkspaceProjectIsPublishedWithItsReason() async throws {
    let (handler, _) = try makeStack(workspaceProjects: [
      .unresolved(projectRef: "second-app", reason: "only the active project gets a profile")
    ])
    let listed = try await request(handler, method: "workspace.project.list")
    guard case .object(let page)? = listed.result, case .array(let rows)? = page["projects"], case .object(let row)? = rows.first else {
      return XCTFail("the unresolved project must still be listed")
    }
    XCTAssertEqual(row["projectRef"], .string("second-app"))
    XCTAssertEqual(row["availability"], .string("unavailable"))
    XCTAssertEqual(row["kind"], .string("arkdeck"), "the registered kind survives failed composition")
    XCTAssertNotNil(row["reason"], "an operator needs to know why")
  }

  /// Native frames for existing registration failures and not-yet-composed
  /// project reads. All filesystem mutations are confined to test-owned roots.
  func testWorkspaceProjectControlFramesPreserveRegistrationAndStorageFailures() async throws {
    let roots = stateDirectory.appending(path: "workspace-frame-roots")
    try FileManager.default.createDirectory(at: roots, withIntermediateDirectories: true)
    guard let physicalPath = realpath(roots.path, nil) else { throw POSIXError(.ENOENT) }
    defer { free(physicalPath) }
    let physicalRoots = URL(filePath: String(cString: physicalPath), directoryHint: .isDirectory)
    let first = physicalRoots.appending(path: "first")
    let second = physicalRoots.appending(path: "second")
    for root in [first, second] { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    let ownerURL = stateDirectory.appending(path: "workspace-frame-owner")
    let store = try RuntimeWorkspaceProjectStore(rootURL: ownerURL, nowUTC: { "2026-09-19T00:00:00.000Z" })
    let (handler, _) = try makeStack(workspaceProjectStore: store)
    func params(_ request: String, _ root: URL, kind: String = "openharmony") -> [String: JSONValue] {
      ["registrationRequestId": .string(request), "kind": .string(kind), "root": .string(root.path)]
    }
    let registered = try await request(handler, method: "workspace.project.register", params: params("workspace-frame", first))
    XCTAssertTrue(registered.ok)
    guard case .object(let resource)? = registered.result, case .string(let reference)? = resource["projectRef"] else { return XCTFail("missing project") }
    let shown = try await request(handler, method: "workspace.project.show", params: ["projectRef": .string(reference)])
    XCTAssertEqual(shown.result, registered.result)
    for (parameters, code) in [(params("workspace-frame", second), "idempotencyConflict"), (params("workspace-other", first), "resourceConflict"), (params("workspace-invalid", first, kind: "unknown"), "invalidInput")] {
      let answer = try await request(handler, method: "workspace.project.register", params: parameters)
      XCTAssertEqual(answer.error?.code, code)
    }
    let malformed = try await request(handler, method: "workspace.project.show", params: ["projectRef": .string("bad/reference")])
    XCTAssertEqual(malformed.error?.code, "invalidInput")

    // A full owner reaches the real quota guard before any 65th write.
    for n in 1..<64 {
      let root = physicalRoots.appending(path: "quota-\(n)")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      _ = try store.register(requestID: "quota-\(n)", kind: "openharmony", rootPath: root.path)
    }
    let quota = try await request(handler, method: "workspace.project.register", params: params("quota-overflow", second))
    XCTAssertEqual(quota.error?.code, "quotaExceeded")

    let projects = ownerURL.appending(path: "workspace-projects/projects.json")
    let original = try Data(contentsOf: projects)
    var document = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
    document["pendingToolchainMutation"] = ["action": "release", "toolchainRef": "toolchain:sha256:" + String(repeating: "a", count: 64), "toolchainGeneration": 1, "presetRef": "preset-retained"]
    let pending = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    try pending.write(to: projects)
    for method in ["workspace.project.register", "workspace.project.list", "workspace.project.show"] {
      let fields = method.hasSuffix("register") ? params("pending-registration", second) : method.hasSuffix("show") ? ["projectRef": JSONValue.string(reference)] : [:]
      let answer = try await request(handler, method: method, params: fields)
      XCTAssertEqual(answer.error?.code, "operationUnavailable")
      XCTAssertEqual(try Data(contentsOf: projects), pending)
    }
    try Data("{broken".utf8).write(to: projects)
    for method in ["workspace.project.register", "workspace.project.list", "workspace.project.show"] {
      let fields = method.hasSuffix("register") ? params("unreadable-registration", second) : method.hasSuffix("show") ? ["projectRef": JSONValue.string(reference)] : [:]
      let answer = try await request(handler, method: method, params: fields)
      XCTAssertEqual(answer.error?.code, "recordUnreadable")
    }

    // Existing injected clocks run after load but before durable publication;
    // they deterministically expose the real staging and rename failure paths.
    for failure in ["ioFailure", "outcomeUnknown"] {
      let faultOwner = stateDirectory.appending(path: "workspace-frame-\(failure)")
      let privateDirectory = faultOwner.appending(path: "workspace-projects")
      let faulty = try RuntimeWorkspaceProjectStore(rootURL: faultOwner, nowUTC: {
        if failure == "ioFailure" { _ = chmod(privateDirectory.path, 0o500) }
        else { try? FileManager.default.createDirectory(at: privateDirectory.appending(path: "projects.json"), withIntermediateDirectories: false) }
        return "2026-09-19T00:00:00.000Z"
      })
      defer { _ = chmod(privateDirectory.path, 0o700) }
      let (faultHandler, _) = try makeStack(workspaceProjectStore: faulty)
      let answer = try await request(faultHandler, method: "workspace.project.register", params: params("workspace-\(failure)", second))
      XCTAssertEqual(answer.error?.code, failure)
    }
  }

  /// Native frames for the workspace project mutations and every preset
  /// method (TASK-XPA-015, M3): their answers, each refusal the owner raises,
  /// the pending-dependency and unreadable-document refusals and the storage
  /// failures, so that their published schemas carry the vocabulary a Rust
  /// owner replays. Dependency pinning is test-owned and accepts every pin
  /// except one foreign credential; every path is a test-owned root.
  /// The DevEco toolchain owner's own refusals, as a workspace preset meets
  /// them through the production pin (TASK-XPA-015, M3).
  ///
  /// The preset oracle pinned through a test owner that accepted everything,
  /// so the published schemas carry none of the registry's codes: an
  /// unregistered toolchain, a retired one, its reference bound, a missing
  /// child and changed content. The isolated Rust daemon composes the same pin
  /// over its own registry, so it answers them too.
  func testWorkspacePresetPinsRecordTheDevEcoRegistryRefusals() async throws {
    let home = stateDirectory.appending(path: "deveco-pin-frames", directoryHint: .isDirectory)
    let projectRoot = home.appending(path: "project", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
    guard let physical = realpath(projectRoot.path, nil) else { throw POSIXError(.ENOENT) }
    defer { free(physical) }
    let registryRoot = home.appending(path: "registry", directoryHint: .isDirectory)
    let inspect: (URL) throws -> BootstrapToolTrust = { url in
      url.pathExtension == "app"
        ? BootstrapToolTrust(
          signature: "verified", identifier: "com.huawei.devecostudio.ds",
          teamIdentifier: "TZEA3TN37Q", codeDirectorySHA256: String(repeating: "a", count: 64))
        : BootstrapToolTrust(
          signature: "verified", identifier: "node", teamIdentifier: "HX7739G8FX",
          codeDirectorySHA256: String(repeating: "b", count: 64))
    }
    let registry = BootstrapDevEcoToolchainRegistry(
      owner: BootstrapBundleRegistry(root: registryRoot),
      inspectTrust: inspect, inspectPublisherTrust: inspect,
      verifySignedResources: { contents, expected in
        for (relativePath, digest) in expected {
          guard
            SHA256Hex.string(of: try Data(contentsOf: contents.appending(path: relativePath)))
              == digest
          else { throw AgentExecutionControlFailure("fileIdentityChanged", "resource changed") }
        }
      },
      nowUTC: { "2026-09-01T00:00:00Z" })
    // Three fabricated toolchains: one retired mid-timeline, one that reaches
    // its reference bound and then changes, one that loses a child.
    func toolchain(_ name: String) throws -> String {
      let contents = try Self.devEcoContents(
        at: home.appending(path: "\(name)/DevEco-Studio.app/Contents", directoryHint: .isDirectory),
        marker: name)
      guard case .object(let fields) = try registry.register(root: contents),
        case .string(let reference)? = fields["toolRef"]
      else { throw POSIXError(.EINVAL) }
      return reference
    }
    let first = try toolchain("first")
    let second = try toolchain("second")
    let third = try toolchain("third")
    let unknown = "toolchain:sha256:" + String(repeating: "e", count: 64)

    // The composition root's pin, as `ArkDeckAgentDaemonMain` builds it.
    let pinning = RuntimeWorkspaceToolchainPinning(
      acquire: { reference, generation, presetRef in
        do {
          let owner = try BootstrapBundleRegistry.ReferenceOwner(
            kind: .workspacePreset, id: presetRef)
          _ = try registry.acquire(
            reference, expectedGeneration: String(generation), owner: owner)
        } catch let failure as AgentExecutionControlFailure {
          throw RuntimeWorkspaceProjectFailure(failure.code, failure.message)
        }
      },
      release: { reference, presetRef in
        do {
          let owner = try BootstrapBundleRegistry.ReferenceOwner(
            kind: .workspacePreset, id: presetRef)
          try registry.release(reference, owner: owner)
        } catch let failure as AgentExecutionControlFailure {
          throw RuntimeWorkspaceProjectFailure(failure.code, failure.message)
        }
      })
    let store = try RuntimeWorkspaceProjectStore(
      rootURL: home.appending(path: "owner", directoryHint: .isDirectory),
      toolchainPinning: pinning, nowUTC: { "2026-09-19T00:00:00.000Z" })
    let (handler, _) = try makeStack(workspaceProjectStore: store)
    func answer(
      _ method: String, _ params: [String: JSONValue], _ code: String? = nil,
      file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [String: JSONValue] {
      let response = try await request(handler, method: method, params: params)
      if let code {
        XCTAssertEqual(response.error?.code, code, "\(method)", file: file, line: line)
        return [:]
      }
      XCTAssertTrue(
        response.ok, "\(method): \(String(describing: response.error))", file: file, line: line)
      guard case .object(let result)? = response.result else { return [:] }
      return result
    }
    let project = try await answer(
      "workspace.project.register",
      ["registrationRequestId": .string("pin-project"), "kind": .string("openharmony"),
       "root": .string(String(cString: physical))])
    guard case .string(let projectRef)? = project["projectRef"] else {
      return XCTFail("registration must name its project")
    }
    func build(_ toolchain: String, generation: String = "1") -> [String: JSONValue] {
      ["projectRef": .string(projectRef), "kind": .string("build"),
       "templateRef": .string("openharmony.hvigor-build@1"), "timeoutSeconds": .string("600"),
       "toolchainRef": .string(toolchain), "toolchainGeneration": .string(generation),
       "module": .string("entry"), "product": .string("default"),
       "buildMode": .string("debug")]
    }
    func register(
      _ request: String, _ fields: [String: JSONValue], _ code: String? = nil
    ) async throws -> [String: JSONValue] {
      try await answer(
        "workspace.preset.register",
        fields.merging(["registrationRequestId": .string(request)], uniquingKeysWith: { _, new in new }),
        code)
    }
    func update(
      _ request: String, _ presetRef: String, _ generation: String,
      _ fields: [String: JSONValue], _ code: String? = nil
    ) async throws -> [String: JSONValue] {
      try await answer(
        "workspace.preset.update",
        fields.merging(
          ["mutationRequestId": .string(request), "presetRef": .string(presetRef),
           "expectedGeneration": .string(generation)], uniquingKeysWith: { _, new in new }),
        code)
    }

    // A pin that the registry grants, and the refusals it answers instead.
    let pinned = try await register("pin-first", build(first))
    guard case .string(let presetRef)? = pinned["presetRef"] else {
      return XCTFail("registration must name its preset")
    }
    _ = try await register("pin-unknown", build(unknown), "resourceNotFound")
    _ = try await register("pin-stale", build(first, generation: "2"), "resourceConflict")
    _ = try await update("pin-to-unknown", presetRef, "1", build(unknown), "resourceNotFound")
    let moved = try await update("pin-to-second", presetRef, "1", build(second))
    XCTAssertEqual(moved["toolchainRef"], .string(second))
    _ = try registry.remove(first, expectedGeneration: "1")
    _ = try await update("pin-to-retired", presetRef, "2", build(first), "resourceConflict")
    let removed = try await answer(
      "workspace.preset.remove",
      ["mutationRequestId": .string("pin-remove"), "projectRef": .string(projectRef),
       "presetRef": .string(presetRef), "expectedGeneration": .string("2")])
    XCTAssertEqual(removed["configurationStatus"], .string("removed"))

    // A missing child, the reference bound, and changed content.
    try FileManager.default.removeItem(
      at: home.appending(path: "third/DevEco-Studio.app/Contents/tools/node/bin/node"))
    _ = try await register("pin-missing-child", build(third), "fileIdentityChanged")
    let held = try await register("pin-second", build(second))
    guard case .string(let heldRef)? = held["presetRef"] else {
      return XCTFail("registration must name its preset")
    }
    try Self.seedToolchainReferences(
      at: registryRoot.appending(path: "deveco-toolchains.json"), reference: second, count: 1_024)
    _ = try await register("pin-bound", build(second), "quotaExceeded")
    try Data("changed hvigor".utf8).write(
      to: home.appending(
        path: "second/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw.js"))
    _ = try await register("pin-changed", build(second), "recordUnreadable")
    // The release verifies the same content, so a removal cannot complete it.
    // Its intent stays, and every later request meets it; this is last.
    _ = try await answer(
      "workspace.preset.remove",
      ["mutationRequestId": .string("pin-remove-changed"), "projectRef": .string(projectRef),
       "presetRef": .string(heldRef), "expectedGeneration": .string("1")],
      "recordUnreadable")
  }

  /// `BootstrapToolRegistryContractTests.devecoFixture`'s Contents root, whose
  /// `marker` makes one fabricated toolchain differ from the next.
  static func devEcoContents(at contents: URL, marker: String) throws -> URL {
    for relative in [
      "Resources", "sdk/default/openharmony", "tools/node/bin", "tools/hvigor/bin",
      "_CodeSignature",
    ] {
      try FileManager.default.createDirectory(
        at: contents.appending(path: relative, directoryHint: .isDirectory),
        withIntermediateDirectories: true)
    }
    try Data("""
      {"name":"DevEco Studio","version":"26.0.0.2","buildNumber":"26002",
       "productCode":"DS","productVendor":"Huawei",
       "launch":[{"os":"macOS","arch":"aarch64"}]}
      """.utf8).write(to: contents.appending(path: "Resources/product-info.json"))
    try Data("""
      {"data":{"apiVersion":"26","platformVersion":"26.0.0","version":"26.0.0.25"}}
      """.utf8).write(to: contents.appending(path: "sdk/default/sdk-pkg.json"))
    let node = contents.appending(path: "tools/node/bin/node")
    try Data("fixture native node \(marker)".utf8).write(to: node)
    guard chmod(node.path, 0o755) == 0 else { throw POSIXError(.EPERM) }
    try Data("fixture hvigor".utf8).write(
      to: contents.appending(path: "tools/hvigor/bin/hvigorw.js"))
    try Data("fixture signed resource envelope".utf8).write(
      to: contents.appending(path: "_CodeSignature/CodeResources"))
    return contents
  }

  /// `count` workspace-preset pins written into the registry index in its own
  /// canonical form. Acquiring them one by one synchronizes the file each time.
  static func seedToolchainReferences(at index: URL, reference: String, count: Int) throws {
    guard
      case .object(var document) = try JSONDecoder().decode(
        JSONValue.self, from: Data(contentsOf: index)),
      case .array(var records)? = document["records"]
    else { throw POSIXError(.EINVAL) }
    for (offset, record) in records.enumerated() {
      guard case .object(var fields) = record, fields["reference"] == .string(reference) else {
        continue
      }
      fields["references"] = .array(
        (0..<count).map {
          .object([
            "kind": .string("workspacePreset"), "id": .string(String(format: "seed-%04d", $0)),
          ])
        })
      records[offset] = .object(fields)
    }
    document["records"] = .array(records)
    try CanonicalJSONEncoders.canonical().encode(JSONValue.object(document)).write(to: index)
  }

  func testWorkspacePresetAndProjectMutationControlFramesRecordTheirRefusals() async throws {
    let roots = stateDirectory.appending(path: "workspace-mutation-roots")
    try FileManager.default.createDirectory(at: roots, withIntermediateDirectories: true)
    guard let physicalPath = realpath(roots.path, nil) else { throw POSIXError(.ENOENT) }
    defer { free(physicalPath) }
    let physicalRoots = URL(filePath: String(cString: physicalPath), directoryHint: .isDirectory)
    let first = physicalRoots.appending(path: "first")
    let second = physicalRoots.appending(path: "second")
    let third = physicalRoots.appending(path: "third")
    let fourth = physicalRoots.appending(path: "fourth")
    for root in [first, second, third, fourth] {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    let toolchain = "toolchain:sha256:" + String(repeating: "b", count: 64)
    let credential = "credential:sha256-" + String(repeating: "c", count: 64)
    let foreign = "credential:sha256-" + String(repeating: "d", count: 64)
    func pinnedStore(_ name: String, nowUTC: @escaping @Sendable () -> String = {
      "2026-09-19T00:00:00.000Z"
    }) throws -> RuntimeWorkspaceProjectStore {
      try RuntimeWorkspaceProjectStore(
        rootURL: stateDirectory.appending(path: name),
        toolchainPinning: RuntimeWorkspaceToolchainPinning(
          acquire: { _, _, _ in }, release: { _, _ in }),
        credentialPinning: RuntimeWorkspaceCredentialPinning(
          validateBinding: { reference, _ in
            if reference == foreign {
              throw RuntimeWorkspaceProjectFailure(
                "resourceConflict", "signing credential belongs to another project")
            }
          },
          acquire: { _, _, _ in }, release: { _, _ in }),
        nowUTC: nowUTC)
    }
    let ownerURL = stateDirectory.appending(path: "workspace-mutation-owner")
    let store = try pinnedStore("workspace-mutation-owner")
    let (handler, _) = try makeStack(workspaceProjectStore: store)
    func answer(
      _ method: String, _ params: [String: JSONValue], _ code: String? = nil,
      file: StaticString = #filePath, line: UInt = #line
    ) async throws -> [String: JSONValue] {
      let response = try await request(handler, method: method, params: params)
      if let code {
        XCTAssertEqual(response.error?.code, code, "\(method) \(params)", file: file, line: line)
        return [:]
      }
      XCTAssertTrue(response.ok, "\(method): \(String(describing: response.error))", file: file, line: line)
      guard case .object(let result)? = response.result else { return [:] }
      return result
    }
    func project(_ request: String, _ root: URL) async throws -> String {
      let result = try await answer(
        "workspace.project.register",
        ["registrationRequestId": .string(request), "kind": .string("openharmony"),
         "root": .string(root.path)])
      guard case .string(let reference)? = result["projectRef"] else {
        XCTFail("registration must name its project"); return ""
      }
      return reference
    }
    let alpha = try await project("mutation-alpha", first)
    let beta = try await project("mutation-beta", second)
    // Removed only: a project whose presets were removed cannot be removed
    // without leaving preset records that name no project, which every later
    // load refuses, so the removal frame comes from a project with none.
    let gamma = try await project("mutation-gamma", fourth)

    func definition(
      _ kind: String, template: String? = nil, timeout: String = "600",
      toolchain toolchainRef: String? = nil, toolchainGeneration: String? = nil,
      credential credentialRef: String? = nil, module: String? = nil,
      product: String? = nil, buildMode: String? = nil, sourceMap: String? = nil
    ) -> [String: JSONValue] {
      let templates = [
        "build": "openharmony.hvigor-build@1", "test": "openharmony.hvigor-test@1",
        "signing": "openharmony.local-sign@1", "symbol": "openharmony.arkts-symbol@1",
      ]
      var fields: [String: JSONValue] = [
        "kind": .string(kind), "templateRef": .string(template ?? templates[kind] ?? kind),
        "timeoutSeconds": .string(timeout),
      ]
      for (key, value) in [
        ("toolchainRef", toolchainRef), ("toolchainGeneration", toolchainGeneration),
        ("credentialRef", credentialRef), ("module", module), ("product", product),
        ("buildMode", buildMode), ("relativeSourceMap", sourceMap),
      ] {
        if let value { fields[key] = .string(value) }
      }
      return fields
    }
    func register(
      _ request: String, _ projectRef: String, _ fields: [String: JSONValue],
      _ code: String? = nil
    ) async throws -> [String: JSONValue] {
      try await answer(
        "workspace.preset.register",
        fields.merging(
          ["registrationRequestId": .string(request), "projectRef": .string(projectRef)],
          uniquingKeysWith: { _, new in new }),
        code)
    }
    let build = definition(
      "build", toolchain: toolchain, toolchainGeneration: "1",
      module: "entry", product: "default", buildMode: "debug")
    let symbol = definition("symbol", sourceMap: "entry/build/sourceMaps.map")
    let signing = definition(
      "signing", toolchain: toolchain, toolchainGeneration: "1", credential: credential)

    // Registration: each kind, a replay, and every refusal of the owner.
    let buildPreset = try await register("preset-build", alpha, build)
    guard case .string(let buildRef)? = buildPreset["presetRef"] else {
      return XCTFail("preset registration must name its preset")
    }
    let replayedBuild = try await register("preset-build", alpha, build)
    XCTAssertEqual(replayedBuild, buildPreset)
    let symbolPreset = try await register("preset-symbol", alpha, symbol)
    guard case .string(let symbolRef)? = symbolPreset["presetRef"] else {
      return XCTFail("preset registration must name its preset")
    }
    _ = try await register("preset-signing", beta, signing)
    _ = try await register("preset-build", alpha, symbol, "idempotencyConflict")
    _ = try await register("preset-unknown-project", "project-unknown", symbol, "workspaceReferenceNotFound")
    _ = try await register("preset-foreign", beta, definition(
      "signing", toolchain: toolchain, toolchainGeneration: "1", credential: foreign),
      "resourceConflict")
    for (label, fields) in [
      ("kind", definition("sideways", template: "openharmony.hvigor-build@1")),
      ("template", definition("build", template: "openharmony.hvigor-test@1",
        toolchain: toolchain, toolchainGeneration: "1", module: "entry",
        product: "default", buildMode: "debug")),
      ("timeout", definition("symbol", timeout: "3601", sourceMap: "entry/a.map")),
      ("toolchain", definition("build", toolchain: "toolchain:md5:abc",
        toolchainGeneration: "1", module: "entry", product: "default", buildMode: "debug")),
      ("generation", definition("build", toolchain: toolchain, module: "entry",
        product: "default", buildMode: "debug")),
      ("credential", definition("signing", toolchain: toolchain,
        toolchainGeneration: "1", credential: "credential:bad/ref")),
      ("constraints", definition("build", toolchain: toolchain, toolchainGeneration: "1",
        module: "entry", product: "default")),
      ("source-map", definition("symbol", sourceMap: "../escape.map")),
    ] {
      _ = try await register("preset-invalid-\(label)", alpha, fields, "invalidInput")
    }
    _ = try await register("bad/request", alpha, symbol, "invalidInput")
    _ = try await answer(
      "workspace.preset.register", ["registrationRequestId": .string("preset-missing")],
      "invalidParams")

    // Reads: a whole project, one kind, and their refusals.
    let listed = try await answer("workspace.preset.list", ["projectRef": .string(alpha)])
    guard case .array(let presets)? = listed["presets"] else { return XCTFail("list shape") }
    XCTAssertEqual(presets.count, 2)
    _ = try await answer(
      "workspace.preset.list", ["projectRef": .string(alpha), "kind": .string("symbol")])
    _ = try await answer(
      "workspace.preset.list", ["projectRef": .string("project-unknown")],
      "workspaceReferenceNotFound")
    _ = try await answer(
      "workspace.preset.list", ["projectRef": .string("bad/reference")], "invalidInput")
    _ = try await answer(
      "workspace.preset.list", ["projectRef": .string(alpha), "extra": .string("x")],
      "invalidParams")
    _ = try await answer(
      "workspace.preset.show", ["projectRef": .string(alpha), "presetRef": .string(symbolRef)])
    _ = try await answer(
      "workspace.preset.show", ["projectRef": .string(beta), "presetRef": .string(symbolRef)],
      "workspaceReferenceNotFound")

    // Updates: a new definition, its replay and every refusal.
    func mutation(
      _ request: String, _ projectRef: String, _ presetRef: String, _ generation: String
    ) -> [String: JSONValue] {
      ["mutationRequestId": .string(request), "projectRef": .string(projectRef),
       "presetRef": .string(presetRef), "expectedGeneration": .string(generation)]
    }
    let longer = definition("symbol", timeout: "900", sourceMap: "entry/build/sourceMaps.map")
    let updateFields = mutation("symbol-update", alpha, symbolRef, "1")
      .merging(longer, uniquingKeysWith: { _, new in new })
    let updated = try await answer("workspace.preset.update", updateFields)
    XCTAssertEqual(updated["generation"], .string("2"))
    let replayedUpdate = try await answer("workspace.preset.update", updateFields)
    XCTAssertEqual(replayedUpdate, updated)
    _ = try await answer(
      "workspace.preset.update",
      mutation("symbol-update", alpha, symbolRef, "1").merging(
        symbol, uniquingKeysWith: { _, new in new }),
      "idempotencyConflict")
    _ = try await answer(
      "workspace.preset.update",
      mutation("symbol-stale", alpha, symbolRef, "1").merging(
        symbol, uniquingKeysWith: { _, new in new }),
      "resourceConflict")
    _ = try await answer(
      "workspace.preset.update",
      mutation("symbol-elsewhere", beta, symbolRef, "2").merging(
        symbol, uniquingKeysWith: { _, new in new }),
      "workspaceReferenceNotFound")
    _ = try await answer(
      "workspace.preset.update",
      mutation("symbol-invalid", alpha, symbolRef, "2").merging(
        definition("symbol", timeout: "3601", sourceMap: "entry/a.map"),
        uniquingKeysWith: { _, new in new }),
      "invalidInput")
    _ = try await answer(
      "workspace.preset.update", mutation("symbol-partial", alpha, symbolRef, "2"),
      "invalidParams")

    // A project with a registered preset keeps its kind and its registration.
    func projectMutation(
      _ projectRef: String, _ generation: String, kind: String? = nil, root: URL? = nil
    ) -> [String: JSONValue] {
      var fields: [String: JSONValue] = [
        "projectRef": .string(projectRef), "expectedGeneration": .string(generation),
      ]
      if let kind { fields["kind"] = .string(kind) }
      if let root { fields["root"] = .string(root.path) }
      return fields
    }
    _ = try await answer(
      "workspace.project.update", projectMutation(alpha, "1", kind: "arkdeck", root: first),
      "resourceConflict")
    _ = try await answer(
      "workspace.project.update", projectMutation(alpha, "1", kind: "openharmony", root: second),
      "resourceConflict")
    _ = try await answer(
      "workspace.project.update", projectMutation(alpha, "7", kind: "openharmony", root: third),
      "resourceConflict")
    _ = try await answer(
      "workspace.project.update",
      projectMutation("project-unknown", "1", kind: "openharmony", root: third),
      "workspaceReferenceNotFound")
    _ = try await answer(
      "workspace.project.update", projectMutation(alpha, "1", kind: "sideways", root: third),
      "invalidInput")
    _ = try await answer(
      "workspace.project.update",
      projectMutation(alpha, "1", kind: "openharmony", root: third.appending(path: "absent")),
      "invalidInput")
    let moved = try await answer(
      "workspace.project.update", projectMutation(alpha, "1", kind: "openharmony", root: third))
    XCTAssertEqual(moved["generation"], .string("2"))
    _ = try await answer("workspace.project.remove", projectMutation(alpha, "2"), "resourceConflict")
    _ = try await answer("workspace.project.remove", projectMutation(alpha, "1"), "resourceConflict")
    _ = try await answer(
      "workspace.project.remove", projectMutation("project-unknown", "1"),
      "workspaceReferenceNotFound")
    _ = try await answer(
      "workspace.project.remove", projectMutation("bad/reference", "1"), "invalidInput")

    // Removals: a preset, its replay and every refusal; then the project.
    let removeSymbol = mutation("symbol-remove", alpha, symbolRef, "2")
    let removed = try await answer("workspace.preset.remove", removeSymbol)
    XCTAssertEqual(removed["configurationStatus"], .string("removed"))
    let replayedRemoval = try await answer("workspace.preset.remove", removeSymbol)
    XCTAssertEqual(replayedRemoval, removed)
    _ = try await answer(
      "workspace.preset.remove", mutation("symbol-remove", alpha, symbolRef, "1"),
      "idempotencyConflict")
    _ = try await answer(
      "workspace.preset.remove", mutation("build-stale", alpha, buildRef, "3"),
      "resourceConflict")
    _ = try await answer(
      "workspace.preset.remove", mutation("build-elsewhere", beta, buildRef, "1"),
      "workspaceReferenceNotFound")
    _ = try await answer(
      "workspace.preset.remove", mutation("bad/request", alpha, buildRef, "1"), "invalidInput")
    _ = try await answer("workspace.preset.remove", mutation("build-remove", alpha, buildRef, "1"))
    let gone = try await answer("workspace.project.remove", projectMutation(gamma, "1"))
    XCTAssertEqual(gone["configurationStatus"], .string("removed"))
    XCTAssertEqual(gone["availability"], .string("removed"))

    // Without a toolchain owner, a pinned preset is refused before any write.
    let (unpinnedHandler, _) = try makeStack(
      workspaceProjectStore: try RuntimeWorkspaceProjectStore(
        rootURL: ownerURL, nowUTC: { "2026-09-19T00:00:00.000Z" }))
    let unpinned = try await request(
      unpinnedHandler, method: "workspace.preset.register",
      params: build.merging(
        ["registrationRequestId": .string("preset-unpinned"), "projectRef": .string(beta)],
        uniquingKeysWith: { _, new in new }))
    XCTAssertEqual(unpinned.error?.code, "operationUnavailable")

    // A full owner reaches the preset quota before a 257th record.
    let quotaStore = try pinnedStore("workspace-mutation-quota")
    let quotaProject = try quotaStore.register(
      requestID: "quota-project", kind: "openharmony", rootPath: first.path)
    for n in 0..<256 {
      _ = try quotaStore.registerPreset(
        requestID: "quota-\(n)", projectRef: quotaProject.projectRef, kind: "symbol",
        templateRef: "openharmony.arkts-symbol@1", toolchainRef: nil,
        toolchainGeneration: nil, credentialRef: nil, timeoutSeconds: 60,
        constraints: RuntimeWorkspacePresetConstraints(relativeSourceMap: "entry/\(n).map"))
    }
    let (quotaHandler, _) = try makeStack(workspaceProjectStore: quotaStore)
    let quota = try await request(
      quotaHandler, method: "workspace.preset.register",
      params: symbol.merging(
        ["registrationRequestId": .string("quota-overflow"),
         "projectRef": .string(quotaProject.projectRef)],
        uniquingKeysWith: { _, new in new }))
    XCTAssertEqual(quota.error?.code, "quotaExceeded")

    // A retained pending dependency mutation, then an unreadable document,
    // refuse every method without rewriting the owner's file.
    let projects = ownerURL.appending(path: "workspace-projects/projects.json")
    let original = try Data(contentsOf: projects)
    var document = try XCTUnwrap(
      JSONSerialization.jsonObject(with: original) as? [String: Any])
    document["pendingToolchainMutation"] = [
      "action": "release", "toolchainRef": toolchain, "toolchainGeneration": 1,
      "presetRef": "preset-retained",
    ]
    let pending = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
    let retained: [(String, [String: JSONValue])] = [
      ("workspace.project.update", projectMutation(beta, "1", kind: "openharmony", root: third)),
      ("workspace.project.remove", projectMutation(beta, "1")),
      ("workspace.preset.register", symbol.merging(
        ["registrationRequestId": .string("preset-retained"), "projectRef": .string(beta)],
        uniquingKeysWith: { _, new in new })),
      ("workspace.preset.update", mutation("retained", beta, symbolRef, "1").merging(
        symbol, uniquingKeysWith: { _, new in new })),
      ("workspace.preset.remove", mutation("retained", beta, symbolRef, "1")),
      ("workspace.preset.list", ["projectRef": .string(beta)]),
      ("workspace.preset.show", ["projectRef": .string(beta), "presetRef": .string(symbolRef)]),
    ]
    for (unreadable, bytes) in [(false, pending), (true, Data("{broken".utf8))] {
      try bytes.write(to: projects)
      // Only an owner without dependency pins leaves the mutation retained.
      for (method, params) in retained {
        let response = try await request(unpinnedHandler, method: method, params: params)
        XCTAssertEqual(
          response.error?.code, unreadable ? "recordUnreadable" : "operationUnavailable", method)
        XCTAssertEqual(try Data(contentsOf: projects), bytes, method)
      }
    }
    try original.write(to: projects)

    // Existing injected clocks run after load but before durable publication;
    // they deterministically expose the real staging and rename failure paths.
    // Each attempt gets its own owner, holding one project and one preset.
    let longerSymbol = definition("symbol", timeout: "900", sourceMap: "entry/a.map")
    for failure in ["ioFailure", "outcomeUnknown"] {
      for (index, method) in [
        "workspace.project.update", "workspace.project.remove", "workspace.preset.register",
        "workspace.preset.update", "workspace.preset.remove",
      ].enumerated() {
        let name = "workspace-mutation-\(failure)-\(index)"
        let privateDirectory = stateDirectory.appending(path: "\(name)/workspace-projects")
        let prepared = try pinnedStore(name)
        let faultProject = try prepared.register(
          requestID: "fault-project", kind: "openharmony", rootPath: first.path)
        var presetRef = ""
        if method != "workspace.project.remove" {
          presetRef = try prepared.registerPreset(
            requestID: "fault-preset", projectRef: faultProject.projectRef, kind: "symbol",
            templateRef: "openharmony.arkts-symbol@1", toolchainRef: nil,
            toolchainGeneration: nil, credentialRef: nil, timeoutSeconds: 60,
            constraints: RuntimeWorkspacePresetConstraints(relativeSourceMap: "entry/a.map")
          ).presetRef
        }
        let faulty = try pinnedStore(name, nowUTC: {
          if failure == "ioFailure" {
            _ = chmod(privateDirectory.path, 0o500)
          } else {
            let document = privateDirectory.appending(path: "projects.json")
            try? FileManager.default.removeItem(at: document)
            try? FileManager.default.createDirectory(at: document, withIntermediateDirectories: false)
          }
          return "2026-09-19T00:00:00.000Z"
        })
        defer { _ = chmod(privateDirectory.path, 0o700) }
        let (faultHandler, _) = try makeStack(workspaceProjectStore: faulty)
        let project = faultProject.projectRef
        let params: [String: JSONValue]
        switch method {
        case "workspace.project.update":
          params = projectMutation(project, "1", kind: "openharmony", root: second)
        case "workspace.project.remove":
          params = projectMutation(project, "1")
        case "workspace.preset.register":
          params = symbol.merging(
            ["registrationRequestId": .string("fault-register"), "projectRef": .string(project)],
            uniquingKeysWith: { _, new in new })
        case "workspace.preset.update":
          params = mutation("fault-update", project, presetRef, "1").merging(
            longerSymbol, uniquingKeysWith: { _, new in new })
        default:
          params = mutation("fault-remove", project, presetRef, "1")
        }
        if method == "workspace.project.remove" {
          // Removal reads no clock: a read-only directory fails its staging
          // write, and it has no rename failure to inject.
          if failure == "outcomeUnknown" { continue }
          _ = chmod(privateDirectory.path, 0o500)
        }
        let response = try await request(faultHandler, method: method, params: params)
        XCTAssertEqual(response.error?.code, failure, "\(failure) \(method)")
      }
    }
  }

  func testTargetCLIRegistersUpdatesAndRemovesAWorkspaceProjectWithoutPublishingItsRoot() throws {
    var firstRoot = stateDirectory.appending(path: "private-project-a", directoryHint: .isDirectory)
    var secondRoot = stateDirectory.appending(path: "private-project-b", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
    func canonicalRoot(_ root: URL) throws -> URL {
      guard let canonical = realpath(root.path, nil) else { throw POSIXError(.ENOENT) }
      defer { free(canonical) }
      return URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
    }
    firstRoot = try canonicalRoot(firstRoot)
    secondRoot = try canonicalRoot(secondRoot)
    let projectStore = try RuntimeWorkspaceProjectStore(
      rootURL: stateDirectory.appending(path: "workspace-owner", directoryHint: .isDirectory),
      nowUTC: { "2026-09-01T12:00:00.000Z" })
    let (handler, _) = try makeStack(workspaceProjectStore: projectStore)
    let server = try startServer(handler)

    let (registerExit, registerEnvelope) = try runObservationCLI([
      "workspace", "project", "register",
      "--registration-request-id", "cli-registration-1",
      "--kind", "arkdeck", "--root", firstRoot.path,
    ], server: server)
    XCTAssertEqual(registerExit, 0)
    guard case .object(let registered)? = registerEnvelope["result"],
      case .string(let projectRef)? = registered["projectRef"]
    else { return XCTFail("registration must return the stable project resource") }
    XCTAssertEqual(registered["schemaVersion"], .string("arkdeck.workspace-project/1"))
    XCTAssertEqual(registered["generation"], .string("1"))
    XCTAssertEqual(registered["configurationStatus"], .string("runtimeRestartRequired"))
    XCTAssertEqual(registered["availability"], .string("unavailable"))

    let registerBytes = try JSONEncoder().encode(registerEnvelope)
    let registerText = String(decoding: registerBytes, as: UTF8.self)
    XCTAssertFalse(registerText.contains(firstRoot.path))
    XCTAssertFalse(registerText.contains(secondRoot.path))

    let (listExit, listEnvelope) = try runObservationCLI(
      ["workspace", "project", "list"], server: server)
    XCTAssertEqual(listExit, 0)
    guard case .object(let listed)? = listEnvelope["result"],
      case .array(let projects)? = listed["projects"]
    else { return XCTFail("target project list must publish its versioned collection") }
    XCTAssertEqual(listed["schemaVersion"], .string("arkdeck.workspace-project-list/1"))
    XCTAssertEqual(projects.count, 1)

    let (updateExit, updateEnvelope) = try runObservationCLI([
      "workspace", "project", "update", "--project", projectRef,
      "--expected-generation", "1", "--kind", "arkdeck", "--root", secondRoot.path,
    ], server: server)
    XCTAssertEqual(updateExit, 0)
    guard case .object(let updated)? = updateEnvelope["result"] else {
      return XCTFail("update must return the advanced project resource")
    }
    XCTAssertEqual(updated["generation"], .string("2"))
    XCTAssertEqual(updated["configurationStatus"], .string("runtimeRestartRequired"))

    let (removeExit, removeEnvelope) = try runObservationCLI([
      "workspace", "project", "remove", "--project", projectRef,
      "--expected-generation", "2",
    ], server: server)
    XCTAssertEqual(removeExit, 0)
    guard case .object(let removed)? = removeEnvelope["result"] else {
      return XCTFail("remove must return the removed generation")
    }
    XCTAssertEqual(removed["configurationStatus"], .string("removed"))
    XCTAssertEqual(removed["availability"], .string("removed"))
    XCTAssertTrue(FileManager.default.fileExists(atPath: firstRoot.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: secondRoot.path))
    XCTAssertTrue(try projectStore.list().isEmpty)
  }

  func testTargetCLIRegistersUpdatesAndRemovesATypedWorkspacePreset() throws {
    var root = stateDirectory.appending(path: "preset-project", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    guard let canonical = realpath(root.path, nil) else { throw POSIXError(.ENOENT) }
    defer { free(canonical) }
    root = URL(filePath: String(cString: canonical), directoryHint: .isDirectory)
    let store = try RuntimeWorkspaceProjectStore(
      rootURL: stateDirectory.appending(path: "preset-owner", directoryHint: .isDirectory),
      toolchainPinning: RuntimeWorkspaceToolchainPinning(
        acquire: { _, _, _ in }, release: { _, _ in }),
      nowUTC: { "2026-09-01T12:00:00.000Z" })
    let project = try store.register(
      requestID: "preset-cli-project", kind: "openharmony", rootPath: root.path)
    let (handler, _) = try makeStack(workspaceProjectStore: store)
    let server = try startServer(handler)
    let firstToolchain = "toolchain:sha256:" + String(repeating: "d", count: 64)
    let secondToolchain = "toolchain:sha256:" + String(repeating: "e", count: 64)

    let (registerExit, registerEnvelope) = try runObservationCLI([
      "workspace", "preset", "register",
      "--registration-request-id", "preset-cli-registration",
      "--project", project.projectRef, "--kind", "build",
      "--template", "openharmony.hvigor-build@1",
      "--toolchain", firstToolchain, "--toolchain-generation", "1",
      "--timeout-seconds", "1800", "--module", "entry",
      "--product", "default", "--build-mode", "debug",
    ], server: server)
    XCTAssertEqual(registerExit, 0)
    guard case .object(let registered)? = registerEnvelope["result"],
      case .string(let presetRef)? = registered["presetRef"]
    else { return XCTFail("preset registration must return its typed resource") }
    XCTAssertEqual(registered["schemaVersion"], .string("arkdeck.workspace-preset/1"))
    XCTAssertEqual(registered["generation"], .string("1"))
    XCTAssertEqual(registered["toolchainRef"], .string(firstToolchain))
    XCTAssertEqual(registered["configurationStatus"], .string("runtimeRestartRequired"))
    let rendered = String(
      decoding: try JSONEncoder().encode(registerEnvelope), as: UTF8.self)
    XCTAssertFalse(rendered.contains(root.path))
    XCTAssertFalse(rendered.contains("argv"))
    XCTAssertFalse(rendered.contains("executable"))

    let (listExit, listEnvelope) = try runObservationCLI([
      "workspace", "preset", "list", "--project", project.projectRef,
      "--kind", "build",
    ], server: server)
    XCTAssertEqual(listExit, 0)
    guard case .object(let listed)? = listEnvelope["result"],
      case .array(let presets)? = listed["presets"]
    else { return XCTFail("target preset list must be a versioned collection") }
    XCTAssertEqual(listed["schemaVersion"], .string("arkdeck.workspace-preset-list/1"))
    XCTAssertEqual(presets.count, 1)

    let (showExit, showEnvelope) = try runObservationCLI([
      "workspace", "preset", "show", "--project", project.projectRef,
      "--preset", presetRef,
    ], server: server)
    XCTAssertEqual(showExit, 0)
    guard case .object(let shown)? = showEnvelope["result"] else {
      return XCTFail("preset show must return the owner projection")
    }
    XCTAssertEqual(shown["presetRef"], .string(presetRef))

    let (updateExit, updateEnvelope) = try runObservationCLI([
      "workspace", "preset", "update", "--mutation-request-id", "preset-cli-update",
      "--project", project.projectRef, "--preset", presetRef,
      "--expected-generation", "1", "--kind", "build",
      "--template", "openharmony.hvigor-build@1",
      "--toolchain", secondToolchain, "--toolchain-generation", "1",
      "--timeout-seconds", "1200", "--module", "entry",
      "--product", "default", "--build-mode", "debug",
    ], server: server)
    XCTAssertEqual(updateExit, 0)
    guard case .object(let updated)? = updateEnvelope["result"] else {
      return XCTFail("preset update must return its advanced generation")
    }
    XCTAssertEqual(updated["generation"], .string("2"))
    XCTAssertEqual(updated["toolchainRef"], .string(secondToolchain))

    let (removeExit, removeEnvelope) = try runObservationCLI([
      "workspace", "preset", "remove", "--mutation-request-id", "preset-cli-remove",
      "--project", project.projectRef, "--preset", presetRef,
      "--expected-generation", "2",
    ], server: server)
    XCTAssertEqual(removeExit, 0)
    guard case .object(let removed)? = removeEnvelope["result"] else {
      return XCTFail("preset remove must return its tombstone")
    }
    XCTAssertEqual(removed["generation"], .string("3"))
    XCTAssertEqual(removed["configurationStatus"], .string("removed"))
    XCTAssertTrue(try store.listPresets(projectRef: project.projectRef).isEmpty)
  }
}
