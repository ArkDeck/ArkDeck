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
  func makeStack(
    targetStore: RuntimeTargetStore? = nil,
    targetObservations: TargetObservationCoordinator? = nil,
    artifactStore: RuntimeArtifactStore? = nil,
    historyFilterStore: RuntimeHistoryFilterStore? = nil,
    includeDefaultArtifactStore: Bool = true,
    flashBundleImportPolicy: FlashBundleImportPolicy = .production,
    flashPrerequisiteObserver: (any RockchipFlashPrerequisiteObserving)? = nil,
    flashLanePlanPreviewer: (any FlashLanePlanPreviewing)? = nil,
    rockchipBootloaderStatusObserver: (any RockchipBootloaderStatusObserving)? = nil,
    rockchipDeviceAccessObserver: (any RockchipDeviceAccessObserving)? = nil,
    rockchipLoaderBindingCoordinator: (any RockchipLoaderBindingCoordinating)? = nil,
    rockchipPostFlashAliasReconciler: (any RockchipPostFlashAliasReconciling)? = nil,
    hdcRuntimeDiagnostics: HDCManagedRuntimeDiagnostics? = nil,
    workspaceProjectStore: RuntimeWorkspaceProjectStore? = nil,
    workspaceProjects: [WorkspaceProjectPublication] = [],
    dispatcher: any RuntimeProcessDispatching = HappyDispatcher()
  ) throws -> (RuntimeControlPlaneHandler, RuntimeJobEngine) {
    var workspaceProjectStore = workspaceProjectStore
    if workspaceProjectStore == nil, !workspaceProjects.isEmpty {
      let store = try RuntimeWorkspaceProjectStore(
        rootURL: stateDirectory.appending(path: "workspace-fixture-owner"),
        nowUTC: { "2026-07-29T00:00:00Z" })
      var generations: [String: UInt64] = [:]
      for project in workspaceProjects {
        let root = stateDirectory.appending(path: "private-" + project.projectRef)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let canonical = realpath(root.path, nil) else { throw POSIXError(.ENOENT) }
        let path = String(cString: canonical)
        free(canonical)
        let registered = try store.register(
          requestID: "fixture-" + project.projectRef, kind: "arkdeck", rootPath: path,
          projectRef: project.projectRef)
        generations[registered.projectRef] = registered.generation
      }
      store.markApplied(generations)
      workspaceProjectStore = store
    }
    let capabilityStore = try RuntimeCapabilityStore(
      directoryURL: stateDirectory.appending(path: "capabilities", directoryHint: .isDirectory))
    let resolvedArtifactStore: RuntimeArtifactStore?
    if let artifactStore {
      resolvedArtifactStore = artifactStore
    } else if includeDefaultArtifactStore {
      resolvedArtifactStore = try RuntimeArtifactStore(
        rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
        nowUTC: { "2026-07-29T00:00:00Z" })
    } else {
      resolvedArtifactStore = nil
    }
    let providers = DeviceProviderRegistry(providers: [
      HDCObservationProviderAdapter(factsPort: FactsPort())
    ])
    let engine = try RuntimeJobEngine(
      configuration: .init(
        stateDirectory: stateDirectory.appending(path: "engine", directoryHint: .isDirectory)),
      providers: providers,
      dispatcher: dispatcher,
      capabilityStore: capabilityStore,
      artifactStore: resolvedArtifactStore,
      workspaceProjectStore: workspaceProjectStore,
      nowUTC: { "2026-07-29T00:00:00Z" })
    let handler = RuntimeControlPlaneHandler(
      engine: engine, capabilityStore: capabilityStore,
      providerIDs: providers.registeredProviderIDs,
      nowUTC: { "2026-07-29T00:00:00Z" },
      targetStore: targetStore,
      bootstrap: nil,
      targetObservations: targetObservations,
      hdcRuntimeDiagnostics: hdcRuntimeDiagnostics,
      artifactStore: resolvedArtifactStore,
      historyFilterStore: historyFilterStore,
      flashBundleImportDirectory: stateDirectory.appending(
        path:
          "flash-bundle-imports-\(UUID().uuidString)", directoryHint: .isDirectory),
      flashBundleImportPolicy: flashBundleImportPolicy,
      flashPrerequisiteObserver: flashPrerequisiteObserver,
      flashLanePlanPreviewer: flashLanePlanPreviewer,
      rockchipBootloaderStatusObserver: rockchipBootloaderStatusObserver,
      rockchipDeviceAccessObserver: rockchipDeviceAccessObserver,
      rockchipLoaderBindingCoordinator: rockchipLoaderBindingCoordinator,
      rockchipPostFlashAliasReconciler: rockchipPostFlashAliasReconciler,
      workspaceProjects: workspaceProjects,
      methodObserver: nil)
    return (handler, engine)
  }

  func request(
    _ handler: RuntimeControlPlaneHandler,
    method: String,
    params: [String: JSONValue]? = nil
  ) async throws -> AgentWireProtocol.Response {
    let frame = try JSONEncoder().encode(
      AgentWireProtocol.Request(id: UUID().uuidString, method: method, params: params))
    return await handler.handleFrame(frame)
  }

  struct TargetControlRequest: Encodable {
    let contractIdentity = ArkDeckControlProtocol.contractIdentity
    let protocolVersion: String
    let id: String
    let method: String
    let params: [String: JSONValue]?
  }

  func importAppendParams(id: String, offset: Int64, bytes: Data) -> [String: JSONValue] {
    ["importId": .string(id), "generation": .string("1"), "offset": .string(String(offset)),
     "byteCount": .string(String(bytes.count)), "sha256": .string(SHA256Hex.string(of: bytes)),
     "base64": .string(bytes.base64EncodedString())]
  }

  func targetRequest(
    _ handler: RuntimeControlPlaneHandler,
    method: String,
    params: [String: JSONValue]? = nil
  ) async throws -> AgentWireProtocol.Response {
    let frame = try JSONEncoder().encode(
      TargetControlRequest(
        protocolVersion: ArkDeckControlProtocol.currentVersion,
        id: UUID().uuidString, method: method, params: params))
    return await handler.handleFrame(frame)
  }

  func startServer(_ handler: RuntimeControlPlaneHandler) throws -> AgentDaemonServer {
    let server = AgentDaemonServer(
      stateDirectory: stateDirectory, handler: handler, nowUTC: { "2026-07-29T00:00:00Z" })
    let result = try server.start()
    guard result == .started else {
      throw AgentDaemonError.io("expected fresh start, got \(result)")
    }
    self.server = server
    return server
  }

  // MARK: - Doctor publishes what the first request needs

  /// A caller with no prior context starts at `doctor`, and the envelope
  /// contract was the one thing it was about to need and could not ask for.
  ///
  /// The assertion is deliberately not "equals 2.0.0" and not "equals the
  /// constant the handler read" — either would pass while admission enforced
  /// something else entirely. Instead a request built with exactly the
  /// advertised version has to survive the real decode path, and the adjacent
  /// major has to be refused by it. That is what makes the advertised string a
  /// fact about admission rather than a number the report happens to carry.
  func testDoctorPublishesTheRequestEnvelopeAdmissionActuallyEnforces() async throws {
    let (handler, _) = try makeStack()
    let doctor = try await request(handler, method: "doctor")
    XCTAssertTrue(doctor.ok, doctor.error?.message ?? "-")
    guard case .object(let report)? = doctor.result,
      case .object(let checks)? = report["checks"],
      case .object(let runtime)? = checks["runtime"],
      case .object(let catalog)? = checks["catalog"],
      case .string(let advertised)? = runtime["runtimeRequestSchemaVersion"],
      case .integer(let operationCount)? = catalog["operationCount"]
    else {
      return XCTFail("doctor must publish the request envelope and the catalog size")
    }

    let accepted = try RuntimeOperationCodec.decodeRequest(
      envelopeProbe(schemaVersion: advertised))
    XCTAssertEqual(accepted.operation.reference, "observe.device@1")

    let advertisedMajor = Int(advertised.split(separator: ".").first.map(String.init) ?? "")
    let neighbouringMajor = "\((try XCTUnwrap(advertisedMajor)) + 1).0.0"
    XCTAssertThrowsError(
      try RuntimeOperationCodec.decodeRequest(
        envelopeProbe(schemaVersion: neighbouringMajor))
    ) { error in
      XCTAssertEqual(
        (error as? RuntimeOperationRequestRejection)?.code, .unsupportedVersion,
        "doctor would be advertising a version admission does not gate on")
    }

    // Counted from the catalog rather than restated, so a published operation
    // cannot appear or disappear without this number following it.
    XCTAssertEqual(operationCount, Int64(RuntimeOperationCatalog.operations.count))
    XCTAssertGreaterThan(operationCount, 0)
  }

  func testTargetDoctorReturnsACompleteReportWhenChecksFindBlockers() async throws {
    let (handler, _) = try makeStack()
    let doctor = try await targetRequest(
      handler, method: "doctor", params: ["deep": .bool(false)])
    XCTAssertTrue(doctor.ok, doctor.error?.message ?? "-")
    guard case .object(let report)? = doctor.result,
      case .array(let findings)? = report["findings"],
      case .object(let checks)? = report["checks"],
      case .object(let counts)? = report["findingCounts"]
    else {
      return XCTFail("target doctor must return the complete versioned report")
    }
    XCTAssertEqual(report["schemaVersion"], .string("arkdeck.doctor-report/1"))
    XCTAssertEqual(report["mode"], .string("standard"))
    XCTAssertEqual(report["overall"], .string("blocked"))
    XCTAssertEqual(report["ready"], .bool(false))
    XCTAssertFalse(findings.isEmpty)
    XCTAssertNotEqual(counts["blocker"], .integer(0))
    for scope in ["runtime", "catalog", "providers", "hdc", "storage", "target", "recovery"] {
      XCTAssertNotNil(checks[scope], "doctor omitted the \(scope) check")
    }
  }

  func testTargetDoctorDeepChecksAreBoundedAndBadParamsDispatchNothing() async throws {
    let (handler, _) = try makeStack()
    let deep = try await targetRequest(
      handler, method: "doctor", params: ["deep": .bool(true)])
    guard case .object(let report)? = deep.result,
      case .object(let checks)? = report["checks"],
      case .object(let storage)? = checks["storage"],
      case .object(let runtimeArtifacts)? = storage["runtimeArtifacts"],
      case .object(let sessionOutput)? = storage["sessionOutput"],
      case .object(let recovery)? = checks["recovery"]
    else {
      return XCTFail("deep doctor must retain typed storage and recovery checks")
    }
    XCTAssertEqual(report["mode"], .string("deep"))
    XCTAssertEqual(runtimeArtifacts["checked"], .bool(true))
    XCTAssertEqual(recovery["checked"], .bool(true))
    XCTAssertNotEqual(runtimeArtifacts["totalBytes"], .null)
    XCTAssertEqual(sessionOutput["availability"], .string("unavailable"))
    XCTAssertEqual(
      sessionOutput["reasonCode"], .string("storage.sessionOutputOwnerNotPublished"),
      "doctor must not merge the App Session root with Runtime Artifact quota")
    XCTAssertNotEqual(recovery["outstandingCleanupCount"], .null)

    for params in [
      ["deep": JSONValue.string("true")],
      ["unknown": JSONValue.bool(true)],
    ] {
      let invalid = try await targetRequest(handler, method: "doctor", params: params)
      XCTAssertFalse(invalid.ok)
      XCTAssertEqual(invalid.error?.code, AgentDaemonErrorCode.invalidParams.rawValue)
    }
  }

  func envelopeProbe(schemaVersion: String) -> Data {
    Data(
      """
      {
        "documentType": "runtime-operation-request",
        "schemaVersion": "\(schemaVersion)",
        "requestId": "req-doctor-probe",
        "idempotencyKey": "idem-doctor-probe",
        "target": { "targetId": "TGT-DAYU200-01" },
        "operation": { "id": "observe.device", "version": 1 }
      }
      """.utf8)
  }

  // MARK: - describe publishes the input contract

  /// `operation.describe` existed and answered with title, provider, effect,
  /// binding and availability — everything except what a caller needs to build
  /// a request. Field names were discoverable only by being refused for
  /// omitting one, and meanings only by reading the catalog source.
  ///
  /// The example is the load-bearing part and the assertion is behavioural:
  /// every published operation's example must survive the real decode path. A
  /// hand-kept example would be a second statement of the contract; one that
  /// silently stopped being valid is worse than none, because a caller copies
  /// it.
  func testDescribePublishesEveryOperationsInputContractAndAUsableExample() async throws {
    let (handler, _) = try makeStack()
    for descriptor in RuntimeOperationCatalog.operations {
      let described = try await request(
        handler, method: "operation.describe",
        params: ["reference": .string(descriptor.reference)])
      XCTAssertTrue(described.ok, "\(descriptor.reference): \(described.error?.message ?? "-")")
      guard case .object(let fields)? = described.result,
        case .array(let inputs)? = fields["inputs"],
        case .array(let outputs)? = fields["outputs"]
      else {
        return XCTFail("\(descriptor.reference): describe must project the input contract")
      }

      // Same source, not a parallel transcription.
      XCTAssertEqual(
        inputs.count, descriptor.inputs.count, descriptor.reference)
      XCTAssertEqual(
        outputs.count, descriptor.outputs.count, descriptor.reference)
      for (projected, field) in zip(inputs, descriptor.inputs) {
        guard case .object(let row) = projected else {
          return XCTFail("\(descriptor.reference): a field must project as an object")
        }
        XCTAssertEqual(row["name"], .string(field.name))
        XCTAssertEqual(row["type"], .string(field.type.rawValue))
        XCTAssertEqual(row["required"], .bool(field.isRequired))
        XCTAssertEqual(row["default"], field.defaultValue, "\(field.name) default")
        XCTAssertEqual(
          row["description"], field.summary.map(JSONValue.string), "\(field.name) description")
      }

      guard let example = fields["exampleRequest"], example != .null else {
        return XCTFail("\(descriptor.reference): describe must carry an example request")
      }
      let encoded = try CanonicalJSONEncoders.canonical().encode(example)
      let decoded = try RuntimeOperationCodec.decodeRequest(encoded)
      XCTAssertEqual(
        decoded.operation.reference, descriptor.reference,
        "the example must be a request for the operation it describes")
      // Every required input is present, so a caller who fills in the
      // placeholders is not still missing a field.
      for field in descriptor.inputs where field.isRequired {
        XCTAssertNotNil(
          decoded.inputs[field.name],
          "\(descriptor.reference): the example omits required input \(field.name)")
      }
    }
  }

  func testDescribeFailsClosedOnAnOperationThatDoesNotExist() async throws {
    let (handler, _) = try makeStack()
    let described = try await request(
      handler, method: "operation.describe",
      params: ["reference": .string("observe.galaxy@9")])
    XCTAssertFalse(described.ok)
    XCTAssertEqual(described.error?.code, AgentDaemonErrorCode.notFound.rawValue)
  }

  // MARK: - Transport-free protocol negatives

  func testRawXPCAdapterUsesCurrentEnvelopeErrorsAndRetainsTheAppJobGate() async throws {
    let (handler, engine) = try makeStack()
    let endpoint = AgentXPCEndpoint(handler: handler, appJobs: AgentXPCAppJobGate())
    let frame = try ArkDeckAgentXPC.requestFrame(method: "health", requestID: "raw-xpc")
    let original = try JSONDecoder().decode([String: JSONValue].self, from: frame)
    let cases: [([String: JSONValue], String, String)] = [
      (["arkdeckOrigin": .object(["foregroundConsole": .bool(true)])], "malformedFrame", ""),
      (["protocolVersion": .string("0.0.0")], "unsupportedProtocolVersion", "raw-xpc"),
      (["method": .string("unpublished.method")], "unknownMethod", "raw-xpc"),
      (["method": .string("job.run"), "params": .object(["jobId": .string("JOB-UNOWNED")])],
        "methodNotAllowlisted", "raw-xpc"),
    ]
    for (changes, code, id) in cases {
      let fields = original.merging(changes) { _, new in new }
      let response = await endpoint.responseFrame(try CanonicalJSONEncoders.canonical().encode(fields))
      let decoded = try JSONDecoder().decode([String: JSONValue].self, from: response)
      XCTAssertEqual(decoded["id"], .string(id))
      XCTAssertEqual(decoded["ok"], .bool(false))
      guard case .object(let error)? = decoded["error"] else { return XCTFail("missing refusal") }
      XCTAssertEqual(error["code"], .string(code))
      XCTAssertNil(error["details"], "the transport cannot issue an owner dispatch proof")
    }
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  /// Health reports this build's actual protocol registry and registered
  /// provider adapters; it never probes hardware or dispatches an operation.
  func testHealthProducerFramesUseCurrentRegistryWithEmptyAndHDCProviders() async throws {
    let dispatcher = RuntimeAgentExecutionContractTests.Dispatcher()
    let registries = [
      DeviceProviderRegistry(providers: []),
      DeviceProviderRegistry(providers: [HDCObservationProviderAdapter(factsPort: FactsPort())]),
    ]
    for (index, providers) in registries.enumerated() {
      let root = stateDirectory.appending(path: "health-registry-\(index)")
      let capabilities = try RuntimeCapabilityStore(directoryURL: root.appending(path: "capabilities"))
      let engine = try RuntimeJobEngine(configuration: .init(stateDirectory: root.appending(path: "engine")),
        providers: providers, dispatcher: dispatcher, capabilityStore: capabilities,
        nowUTC: { "2026-09-11T00:00:00Z" })
      let handler = RuntimeControlPlaneHandler(engine: engine, capabilityStore: capabilities,
        providerIDs: providers.registeredProviderIDs, nowUTC: { "2026-09-11T00:00:00Z" })
      let response = try await request(handler, method: "health")
      XCTAssertTrue(response.ok, response.error?.message ?? "health refused")
      guard case .object(let fields)? = response.result else { return XCTFail("missing health object") }
      XCTAssertEqual(fields["protocolVersion"], .string(ArkDeckControlProtocol.currentVersion))
      XCTAssertEqual(fields["contractIdentity"], .string(ArkDeckControlProtocol.contractIdentity))
      XCTAssertEqual(fields["publishedMethods"], .array(ArkDeckControlProtocol.methods.sorted().map(JSONValue.string)))
      XCTAssertEqual(fields["catalogDigest"], .string(RuntimeOperationCatalog.catalogDigest))
      XCTAssertEqual(fields["providers"], .array(providers.registeredProviderIDs.map(JSONValue.string)))
      XCTAssertEqual(providers.registeredProviderIDs, index == 0 ? [] : ["hdc"])
      let jobs = try await engine.listJobs()
      XCTAssertTrue(jobs.isEmpty)
    }
    XCTAssertEqual(dispatcher.dispatchCount, 0)
  }

  func testDefaultClientUsesTheOnlyCurrentHealthContract() async throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let client = AgentClient(socketPath: server.socketURL.path)
    let health = try client.request(method: "health")
    guard case .object(let fields) = health else { return XCTFail("missing health object") }
    XCTAssertEqual(client.protocolVersion, "1.0.0")
    XCTAssertEqual(fields["protocolVersion"], .string("1.0.0"))
    XCTAssertEqual(fields["contractIdentity"], .string(ArkDeckControlProtocol.contractIdentity))
    XCTAssertEqual(fields["publishedMethods"], .array(ArkDeckControlProtocol.methods.sorted().map(JSONValue.string)))
    XCTAssertEqual(Set(fields.keys), ["status", "protocolVersion", "contractIdentity", "publishedMethods", "catalogDigest", "providers"])
  }

  func testRetiredMethodsCannotReachDispatch() async throws {
    let (handler, engine) = try makeStack()
    for method in ["artifact.importHap.begin", "protocol.negotiate", "device.candidates", "job.list-page", "capability.install"] {
      let frame = try ArkDeckAgentXPC.requestFrame(method: method, params: [:], requestID: "refused-1")
      let reply = await handler.handleFrame(frame)
      XCTAssertFalse(reply.ok, method)
      XCTAssertEqual(reply.error?.code, "unknownMethod", method)
    }
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  func testCurrentContractPublishesClosedPlanSubmitAndRun() async throws {
    let (handler, engine) = try makeStack()
    let server = try startServer(handler)
    let client = try AgentClient(socketPath: server.socketURL.path)
    let requestJSON = """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-target-job-lifecycle","idempotencyKey":"idem-target-job-lifecycle",\
      "target":{"targetId":"TGT-001","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """

    XCTAssertThrowsError(
      try client.request(
        method: "job.plan",
        params: ["requestJson": .string(requestJSON), "extra": .bool(true)])) { error in
      guard case AgentClientError.structuredDaemonError(let code, _, let details) = error else {
        return XCTFail("expected a structured closed-contract refusal, got \(error)")
      }
      XCTAssertEqual(code, "invalidInput")
      XCTAssertEqual(details["phase"], .string("preAdmission"))
      XCTAssertEqual(details["newDispatchCount"], .integer(0))
    }
    XCTAssertThrowsError(
      try client.request(
        method: "job.run", params: ["jobId": .string("JOB-ABSENT")])) { error in
      guard case AgentClientError.structuredDaemonError(let code, _, let details) = error else {
        return XCTFail("expected an exact absent-Job refusal, got \(error)")
      }
      XCTAssertEqual(code, "resourceNotFound")
      XCTAssertEqual(details["phase"], .string("preAdmission"))
      XCTAssertEqual(details["newDispatchCount"], .integer(0))
    }

    let planned = try client.request(
      method: "job.plan", params: ["requestJson": .string(requestJSON)])
    guard case .object(let plan) = planned else { return XCTFail("missing target plan") }
    XCTAssertEqual(plan["schemaVersion"], .string("arkdeck.job-plan/1"))
    XCTAssertEqual(plan["operation"], .string("observe.device@1"))
    XCTAssertEqual(plan["targetId"], .string("TGT-001"))
    XCTAssertEqual(plan["jobAdmitted"], .bool(false))
    XCTAssertEqual(plan["dispatchDisposition"], .string("notDispatched"))
    let afterPlan = try await engine.listJobs()
    XCTAssertTrue(afterPlan.isEmpty)

    var driftedDocument = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(requestJSON.utf8)) as? [String: Any])
    driftedDocument["reviewedPlanDigest"] = String(repeating: "0", count: 64)
    let driftedJSON = try XCTUnwrap(
      String(
        data: JSONSerialization.data(
          withJSONObject: driftedDocument, options: [.sortedKeys]),
        encoding: .utf8))
    XCTAssertThrowsError(
      try client.request(
        method: "job.submit", params: ["requestJson": .string(driftedJSON)])) { error in
      guard case AgentClientError.structuredDaemonError(let code, _, let details) = error else {
        return XCTFail("expected a reviewed-plan refusal, got \(error)")
      }
      XCTAssertEqual(code, "reviewedPlanMismatch")
      XCTAssertEqual(details["phase"], .string("preAdmission"))
      XCTAssertEqual(details["newDispatchCount"], .integer(0))
    }
    let afterDrift = try await engine.listJobs()
    XCTAssertTrue(afterDrift.isEmpty)

    let submitted = try client.request(
      method: "job.submit", params: ["requestJson": .string(requestJSON)])
    guard case .object(let acceptance) = submitted,
      case .string(let jobID)? = acceptance["jobId"]
    else { return XCTFail("missing target Job acceptance") }
    XCTAssertEqual(acceptance["schemaVersion"], .string("arkdeck.job-acceptance/1"))
    XCTAssertEqual(acceptance["deduplicated"], .bool(false))
    XCTAssertEqual(acceptance["newDispatchCount"], .integer(0))

    let duplicate = try client.request(
      method: "job.submit", params: ["requestJson": .string(requestJSON)])
    guard case .object(let duplicateFields) = duplicate else {
      return XCTFail("missing duplicate acceptance")
    }
    XCTAssertEqual(duplicateFields["jobId"], .string(jobID))
    XCTAssertEqual(duplicateFields["deduplicated"], .bool(true))
    let afterDuplicate = try await engine.listJobs()
    XCTAssertEqual(afterDuplicate.count, 1)

    let ran = try client.request(
      method: "job.run", params: ["jobId": .string(jobID)])
    guard case .object(let status) = ran else { return XCTFail("missing target Job status") }
    XCTAssertEqual(status["schemaVersion"], .string("arkdeck.job-status/1"))
    XCTAssertEqual(status["jobId"], .string(jobID))
    XCTAssertEqual(status["state"], .string("succeeded"))

    XCTAssertThrowsError(
      try client.request(method: "job.run", params: ["jobId": .string(jobID)])) { error in
      guard case AgentClientError.structuredDaemonError(let code, _, let details) = error else {
        return XCTFail("expected an already-terminal refusal, got \(error)")
      }
      XCTAssertEqual(code, "resourceConflict")
      XCTAssertEqual(details["jobId"], .string(jobID))
      XCTAssertEqual(details["newDispatchCount"], .integer(0))
    }

    let direct = try await request(handler, method: "job.plan", params: ["requestJson": .string(requestJSON)])
    guard case .object(let directPlan)? = direct.result else { return XCTFail("missing current plan") }
    XCTAssertEqual(directPlan["schemaVersion"], .string("arkdeck.job-plan/1"))
    XCTAssertEqual(directPlan["operation"], .string("observe.device@1"))
  }

  func testOldNegotiationAndBundledDomainInputAreRefused() async throws {
    let (handler, engine) = try makeStack()
    let invalid = [
      #"{"bootstrapVersion":"arkdeck.control.negotiation/1","id":"neg-1","method":"protocol.negotiate","supportedExactVersions":["1.0.0"],"requiredMajor":1,"params":{"method":"target.adopt"}}"#,
      #"{"protocolVersion":"1.0.0","id":"bad","method":"health","method":"target.adopt"}"#,
      #"{"protocolVersion":"1.0.0","id":"bad","method":"job.submit","credentials":"caller-facts"}"#,
    ]
    for raw in invalid {
      let answer = await handler.handleLine(Data(raw.utf8))
      XCTAssertEqual(answer.filter { $0 == 0x0A }.count, 1)
      let object = try JSONDecoder().decode([String: JSONValue].self, from: answer)
      XCTAssertEqual(object["ok"], .bool(false))
    }
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  func testCLIRendersTheSameCurrentContractAndRejectsVersionSelection() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let products = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
    for selection in [false, true] {
      let process = Process()
      process.executableURL = products.appending(path: "arkdeck")
      process.arguments = [
        "runtime", "health",
        "--socket", server.socketURL.path, "--output", "json",
      ]
      if selection { process.arguments! += ["--require-protocol", "1"] }
      let out = Pipe()
      let err = Pipe()
      process.standardOutput = out
      process.standardError = err
      try process.run()
      let bytes = out.fileHandleForReading.readDataToEndOfFile()
      let errorBytes = err.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let envelope = try JSONDecoder().decode([String: JSONValue].self, from: bytes)
      if selection {
        XCTAssertEqual(process.terminationStatus, 64)
        XCTAssertEqual(envelope["ok"], .bool(false))
      } else {
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: errorBytes, as: UTF8.self))
        guard case .object(let result)? = envelope["result"],
          case .object(let meta)? = envelope["meta"]
        else { return XCTFail("health must have a result and metadata") }
        XCTAssertEqual(result["protocolVersion"], .string(ArkDeckControlProtocol.currentVersion))
        XCTAssertEqual(meta["controlProtocolVersion"], result["protocolVersion"])
      }
    }
  }

  func testTargetAdoptionHasTypedRefusalsAndNeverInfersSelection() async throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    let targets = try RuntimeTargetStore(directoryURL: stateDirectory.appending(path: "targets"))
    let owner = TargetObservationCoordinator(
      observation: port, targetStore: targets, usbRelations: { try port.relations() },
      nowUTC: { "2026-08-31T12:00:00Z" })
    let (handler, engine) = try makeStack(targetStore: targets, targetObservations: owner)
    let server = try startServer(handler)
    let client = try AgentClient(socketPath: server.socketURL.path)

    port.setState("Unauthorized")
    let observed = try client.request(method: "device.observations")
    guard case .object(let snapshot) = observed,
      case .array(let rows)? = snapshot["observations"], case .object(let row)? = rows.first
    else { return XCTFail("expected an observation snapshot") }
    let params: [String: JSONValue] = [
      "candidate": try XCTUnwrap(row["candidateKey"]),
      "observationId": try XCTUnwrap(row["observationId"]),
      "observationGeneration": try XCTUnwrap(snapshot["snapshotGeneration"]),
    ]
    for (payload, expected) in [([String: JSONValue](), "invalidInput"), (params, "targetTrustPending")] {
      XCTAssertThrowsError(try client.request(method: "target.adopt", params: payload)) {
        guard case AgentClientError.structuredDaemonError(let code, _, let details) = $0 else {
          return XCTFail("target failures need structured zero-dispatch evidence")
        }
        XCTAssertEqual(code, expected)
        XCTAssertEqual(details["phase"], .string("preAdmission"))
        XCTAssertEqual(details["newDispatchCount"], .integer(0))
      }
    }
    port.setState("Connected")
    XCTAssertThrowsError(try client.request(method: "target.adopt", params: params)) {
      guard case AgentClientError.structuredDaemonError(let code, _, _) = $0 else {
        return XCTFail("stale generation must have a typed refusal")
      }
      XCTAssertEqual(code, "resourceConflict")
    }
    XCTAssertEqual(try targets.list().count, 0)
    let jobs = try await engine.listJobs()
    XCTAssertEqual(jobs.count, 0, "adoption must not create or run a Job")
  }

  func testCLIAdoptsTheExactCurrentObservationAndKeepsErrorsMachineReadable() throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    let targets = try RuntimeTargetStore(directoryURL: stateDirectory.appending(path: "targets"))
    let owner = TargetObservationCoordinator(
      observation: port, targetStore: targets, usbRelations: { try port.relations() },
      nowUTC: { "2026-08-31T12:00:00Z" })
    let (handler, _) = try makeStack(targetStore: targets, targetObservations: owner)
    let server = try startServer(handler)
    func run(_ arguments: [String]) throws -> (Int32, [String: JSONValue]) {
      let process = Process()
      process.executableURL = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent()
        .appending(path: "arkdeck")
      process.arguments = arguments + ["--socket", server.socketURL.path, "--output", "json"]
      let output = Pipe()
      process.standardOutput = output
      process.standardError = Pipe()
      try process.run()
      let bytes = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return (process.terminationStatus, try JSONDecoder().decode([String: JSONValue].self, from: bytes))
    }
    let (discoveryExit, discovered) = try run(["device", "candidates"])
    XCTAssertEqual(discoveryExit, 0)
    guard case .object(let snapshot)? = discovered["result"],
      case .string(let generation)? = snapshot["snapshotGeneration"],
      case .array(let rows)? = snapshot["observations"], case .object(let row)? = rows.first,
      case .string(let candidate)? = row["candidateKey"],
      case .string(let observation)? = row["observationId"]
    else { return XCTFail("discovery must expose an exact adoption reference") }
    let arguments = [
      "target", "adopt", "--candidate", candidate, "--observation", observation,
      "--observation-generation", generation,
    ]
    let (adoptExit, adopted) = try run(arguments)
    XCTAssertEqual(adoptExit, 0)
    XCTAssertEqual(adopted["ok"], .bool(true))
    XCTAssertEqual(try targets.list().count, 1)
    port.setRelations([TargetObservationCoordinatorContractTests.Port.relation(id: 99)])
    let (refusedExit, refused) = try run(arguments)
    XCTAssertEqual(refusedExit, 65)
    guard case .object(let error)? = refused["error"], case .object(let details)? = error["details"] else {
      return XCTFail("refusal must be a machine error with zero-dispatch details")
    }
    XCTAssertEqual(error["code"], .string("resourceConflict"))
    XCTAssertEqual(details["newDispatchCount"], .integer(0))
    guard case .object(let meta)? = refused["meta"] else { return XCTFail("missing error metadata") }
    XCTAssertEqual(meta["controlProtocolVersion"], .string(ArkDeckControlProtocol.currentVersion))
    XCTAssertEqual(try targets.list().count, 1)
  }

  func observationWaitStack(_ port: TargetObservationCoordinatorContractTests.Port) throws
    -> (RuntimeTargetStore, AgentDaemonServer, [String], Int64)
  {
    let targets = try RuntimeTargetStore(directoryURL: stateDirectory.appending(path: "targets"))
    let owner = TargetObservationCoordinator(
      observation: port, targetStore: targets, usbRelations: { try port.relations() },
      nowUTC: { "2026-08-31T14:00:00Z" })
    let (handler, _) = try makeStack(targetStore: targets, targetObservations: owner)
    let server = try startServer(handler)
    let client = try AgentClient(socketPath: server.socketURL.path)

    let snapshot = try client.request(method: "device.observations")
    guard case .object(let fields) = snapshot, case .string(let generation)? = fields["snapshotGeneration"],
      case .array(let rows)? = fields["observations"], case .object(let row)? = rows.first,
      case .string(let candidate)? = row["candidateKey"],
      case .string(let observation)? = row["observationId"], let number = Int64(generation)
    else { throw AgentClientError.malformedResponse("fixture observation missing") }
    return (targets, server, ["device", "wait", "--candidate", candidate, "--observation", observation,
      "--observation-generation", generation], number)
  }

  func runObservationCLI(_ arguments: [String], server: AgentDaemonServer) throws
    -> (Int32, [String: JSONValue])
  {
    let process = Process()
    process.executableURL = Bundle(for: type(of: self)).bundleURL.deletingLastPathComponent().appending(path: "arkdeck")
    process.arguments = arguments + ["--socket", server.socketURL.path, "--output", "json"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = Pipe()
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    guard exited.wait(timeout: .now() + 8) == .success else {
      process.terminate()
      throw AgentClientError.transport("fixture CLI exceeded its watchdog")
    }
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    return (process.terminationStatus, try JSONDecoder().decode([String: JSONValue].self, from: bytes))
  }

  /// A domain leaf used to submit on the frozen 1.x wire. The daemon's coarse
  /// `rejected` reply was then flattened into a terminal execution receipt,
  /// which made a preflight refusal look like `ok: true` plus exit 1 even
  /// though no Job existed. The current leaf must use the target Job owner and
  /// preserve its exact reason and mechanical zero-dispatch proof.
  func testCLIDomainPreflightRefusalIsAnErrorEnvelopeAndCreatesNoJob() async throws {
    let (handler, engine) = try makeStack()
    let server = try startServer(handler)
    let inputs = stateDirectory.appending(path: "workspace-patch-missing-artifact.json")
    try Data(#"{"projectRef":"TestProject"}"#.utf8).write(to: inputs)

    let (exit, envelope) = try runObservationCLI([
      "workspace", "patch", "--inputs-file", inputs.path,
      "--execution-id", "domain-preflight-refusal-001",
    ], server: server)

    XCTAssertEqual(exit, 65)
    XCTAssertEqual(envelope["ok"], .bool(false))
    XCTAssertEqual(envelope["command"], .string("workspace.patch"))
    XCTAssertNil(envelope["result"], "a refused submit never produced a terminal Job result")
    guard case .object(let failure)? = envelope["error"],
      case .object(let details)? = failure["details"],
      case .object(let metadata)? = envelope["meta"]
    else { return XCTFail("the domain refusal must be one structured CLI envelope") }
    XCTAssertEqual(failure["code"], .string("invalidInput"))
    XCTAssertEqual(details["wireCode"], .string("invalidInput"))
    XCTAssertEqual(details["method"], .string("job.submit"))
    XCTAssertEqual(details["phase"], .string("preAdmission"))
    XCTAssertEqual(details["newDispatchCount"], .integer(0))
    XCTAssertEqual(
      metadata["controlProtocolVersion"],
      .string(ArkDeckControlProtocol.currentVersion))
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  func testCLIWaitFollowsProvedTrustTransitionsAndReturnsTheFinalGenerationWithoutAdopting() throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    port.setState("Unauthorized")
    let (targets, server, reference, initialGeneration) = try observationWaitStack(port)
    // The first wait poll still sees pending trust; the second proves the
    // state transition on the same independent physical attachment.
    port.onNextList { port.onNextList { port.setState("Connected") } }
    let (code, result) = try runObservationCLI(reference + ["--state", "connected", "--timeout", "3s"], server: server)
    XCTAssertEqual(code, 0)
    XCTAssertEqual(result["ok"], .bool(true))
    guard case .object(let receipt)? = result["result"],
      case .string(let generation)? = receipt["snapshotGeneration"], let number = Int64(generation),
      case .object(let row)? = receipt["observation"]
    else { return XCTFail("wait must return its final exact observation") }
    XCTAssertGreaterThan(number, initialGeneration)
    XCTAssertEqual(receipt["state"], .string("connected"))
    XCTAssertEqual(row["observationId"], .string(reference[5]))
    XCTAssertEqual(row["adoptedTargetId"], .null)
    port.onNextList { port.setState("Offline") }
    let (offlineCode, offline) = try runObservationCLI(reference + ["--state", "offline", "--timeout", "3s"], server: server)
    XCTAssertEqual(offlineCode, 0)
    guard case .object(let offlineReceipt)? = offline["result"] else { return XCTFail("missing offline receipt") }
    XCTAssertEqual(offlineReceipt["state"], .string("offline"))
    XCTAssertEqual(try targets.list().count, 0)
    XCTAssertTrue(try currentJobItems(AgentClient(socketPath: server.socketURL.path).request(method: "job.list")).isEmpty)
  }

  func testCLIWaitRejectsAReplacementEvenIfItsStateAlreadyMatches() throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    let (targets, server, reference, _) = try observationWaitStack(port)
    port.onNextList { port.setRelations([TargetObservationCoordinatorContractTests.Port.relation(id: 88)]) }
    let (code, result) = try runObservationCLI(reference + ["--state", "connected", "--timeout", "3s"], server: server)
    XCTAssertEqual(code, 65)
    guard case .object(let error)? = result["error"], case .object(let details)? = error["details"] else {
      return XCTFail("replacement must fail with an exact resource conflict")
    }
    XCTAssertEqual(error["code"], .string("resourceConflict"))
    XCTAssertEqual(details["newDispatchCount"], .integer(0))
    XCTAssertEqual(try targets.list().count, 0)
  }

  func testCLIWaitTimeoutDoesNotAdoptAndRetainsTheObservationReference() throws {
    let port = TargetObservationCoordinatorContractTests.Port()
    port.setState("Unauthorized")
    let (targets, server, reference, _) = try observationWaitStack(port)
    let (code, result) = try runObservationCLI(reference + ["--state", "connected", "--timeout", "200ms"], server: server)
    XCTAssertEqual(code, 75)
    guard case .object(let error)? = result["error"], case .object(let details)? = error["details"],
      case .object(let meta)? = result["meta"] else { return XCTFail("timeout must be one machine error") }
    XCTAssertEqual(error["code"], .string("clientTimeout"))
    XCTAssertEqual(details["observationId"], .string(reference[5]))
    XCTAssertEqual(details["requestedState"], .string("connected"))
    XCTAssertEqual(details["newDispatchCount"], .integer(0))
    XCTAssertEqual(meta["controlProtocolVersion"], .string(ArkDeckControlProtocol.currentVersion))
    XCTAssertEqual(try targets.list().count, 0)
    XCTAssertTrue(try currentJobItems(AgentClient(socketPath: server.socketURL.path).request(method: "job.list")).isEmpty)
  }

  func testOldDaemonCannotPassIdentityCheckBeforeMutation() throws {
    for index in 0..<2 {
      let socketURL = stateDirectory.appending(path: "old-\(index).sock")
      try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
      let listener = socket(AF_UNIX, SOCK_STREAM, 0)
      XCTAssertGreaterThanOrEqual(listener, 0)
      defer { close(listener) }
      var address = sockaddr_un()
      address.sun_family = sa_family_t(AF_UNIX)
      withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        socketURL.path.utf8CString.withUnsafeBytes { source in
          buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source.prefix(buffer.count)))
        }
      }
      let bound = withUnsafePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
          Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      XCTAssertEqual(bound, 0)
      XCTAssertEqual(listen(listener, 1), 0)
      let served = expectation(description: "old daemon received health only")
      DispatchQueue.global().async {
        let connection = accept(listener, nil, nil)
        guard connection >= 0 else { return served.fulfill() }
        defer { close(connection) }
        var request = Data()
        var chunk = [UInt8](repeating: 0, count: 1024)
        while !request.contains(0x0A) {
          let count = read(connection, &chunk, chunk.count)
          guard count > 0 else { return served.fulfill() }
          request.append(contentsOf: chunk.prefix(count))
        }
        let object = try? JSONDecoder().decode([String: JSONValue].self, from: request)
        XCTAssertEqual(object?["method"], .string("health"))
        XCTAssertEqual(object?["protocolVersion"], .string("1.0.0"))
        let reply = Data(
          (#"{"id":"-","ok":false,"error":{"code":"malformedFrame","message":"undecodable request frame"}}"#
            + "\n").utf8)
        _ = reply.withUnsafeBytes { write(connection, $0.baseAddress!, $0.count) }
        served.fulfill()
      }
      let client = AgentClient(socketPath: socketURL.path)
      XCTAssertThrowsError(try client.request(method: "job.submit", timeoutSeconds: 1)) {
        guard case AgentClientError.structuredDaemonError(let code, _, let details) = $0 else {
          return XCTFail("old daemon must be refused before the business request")
        }
        XCTAssertEqual(code, "unsupportedProtocolVersion")
        XCTAssertEqual(details["phase"], .string("preAdmission"))
        XCTAssertEqual(details["newDispatchCount"], .integer(0))
      }
      wait(for: [served], timeout: 10)
    }
  }

  func testProtocolNegativesAreStructural() async throws {
    let (handler, _) = try makeStack()
    // Unknown major version.
    let wrongMajor = Data(
      """
      {"protocolVersion":"3.0.0","id":"1","method":"health"}
      """.utf8)
    let rejected = await handler.handleFrame(wrongMajor)
    XCTAssertFalse(rejected.ok)
    XCTAssertEqual(rejected.error?.code, "unsupportedProtocolVersion")
    // Unknown method.
    let unknownMethod = Data(
      """
      {"protocolVersion":"1.0.0","contractIdentity":"\(ArkDeckControlProtocol.contractIdentity)","id":"2","method":"shell.exec"}
      """.utf8)
    let unknown = await handler.handleFrame(unknownMethod)
    XCTAssertFalse(unknown.ok)
    XCTAssertEqual(unknown.error?.code, "unknownMethod")
    // Malformed frame answers structurally instead of crashing.
    let malformed = await handler.handleFrame(Data("{not json".utf8))
    XCTAssertFalse(malformed.ok)
    XCTAssertEqual(malformed.error?.code, "malformedFrame")
    // The single contract rejects patch and minor drift too.
    let minor = Data(
      """
      {"protocolVersion":"1.7.3","id":"3","method":"health"}
      """.utf8)
    let ok = await handler.handleFrame(minor)
    XCTAssertFalse(ok.ok)
    XCTAssertEqual(ok.error?.code, "unsupportedProtocolVersion")
  }

  func testPagedJobListReturnsNewestSummariesAndOldCurrentJobsWithoutTimelines() async throws {
    let (handler, engine) = try makeStack()
    var accepted: [RuntimeJobAcceptance] = []
    for index in 1...3 {
      let operation = Data(
        """
        {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
        "requestId":"req-paged-wire-\(index)",\
        "idempotencyKey":"idem-paged-wire-\(index)",\
        "target":{"targetId":"TGT-PAGED-WIRE","expectedBindingRevision":7},\
        "operation":{"id":"observe.device","version":1}}
        """.utf8)
      accepted.append(try await engine.submit(operation))
    }
    try await engine.requestCancel(jobID: accepted[2].jobID)

    let options: [String: JSONValue] = [
      "pageSize": .integer(1), "order": .string("createdAtDescJobIdAsc"),
      "includeTimeline": .bool(false), "includeCurrent": .bool(true),
    ]
    var params = options
    var rows: [[String: JSONValue]] = []
    repeat {
      let response = try await request(handler, method: "job.list", params: params)
      XCTAssertTrue(response.ok, response.error?.message ?? "-")
      guard case .object(let page)? = response.result,
        page["schemaVersion"] == .string("arkdeck.cli.page/1"),
        case .array(let items)? = page["items"] else { return XCTFail("expected current Job page") }
      XCTAssertEqual(items.count, 1, "current Jobs remain inside the same page size bound")
      for item in items {
        guard case .object(let row) = item else { return XCTFail("expected summary") }
        XCTAssertEqual(row["schemaVersion"], .string("arkdeck.job-summary/1"))
        XCTAssertEqual(row["timeline"], .null)
        XCTAssertEqual(row["workspaceKind"], .string(RuntimeWorkspaceKind.viewer.rawValue))
        rows.append(row)
      }
      params = options
      if page["hasMore"] == .bool(true) { params["cursor"] = page["nextCursor"] }
    } while params["cursor"] != nil
    XCTAssertEqual(rows.compactMap { row -> String? in
      guard case .string(let id)? = row["jobId"] else { return nil }; return id
    }, accepted.map(\.jobID).sorted(), "equal creation times use Job identity as the total order")
    XCTAssertEqual(Set(rows.filter { $0["current"] == .bool(true) }.compactMap { row -> String? in
      guard case .string(let id)? = row["jobId"] else { return nil }; return id
    }), Set(accepted.prefix(2).map(\.jobID)))
    for params in [
      ["pageSize": JSONValue.string("1")], ["order": JSONValue.string("latest")],
      ["includeTimeline": .string("false")], ["includeCurrent": .string("true")],
    ] {
      let invalid = try await request(handler, method: "job.list", params: params)
      XCTAssertFalse(invalid.ok)
      XCTAssertEqual(invalid.error?.code, "invalidInput")
    }
  }

  func testJobStatusPublishesTypedProgressWhileTheProcessStepIsActive() async throws {
    let dispatcher = ProgressGatedDispatcher()
    let (handler, engine) = try makeStack(dispatcher: dispatcher)
    let operation = Data(
      """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-typed-progress","idempotencyKey":"idem-typed-progress",\
      "target":{"targetId":"TGT-TYPED-PROGRESS","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """.utf8)
    let accepted = try await engine.submit(operation)
    let running = Task { try await engine.run(jobID: accepted.jobID) }

    let arrived = await waitForSemaphore(
      dispatcher.dispatchArrived, timeout: daemonRendezvousTimeout)
    XCTAssertEqual(arrived, .success)
    let response = try await request(
      handler, method: "job.status",
      params: ["jobId": .string(accepted.jobID)])
    guard case .object(let fields)? = response.result,
      case .object(let progress)? = fields["processProgress"]
    else {
      dispatcher.release()
      _ = try await running.value
      return XCTFail("active Runtime progress must keep its typed wire shape")
    }
    XCTAssertNotEqual(progress["stepId"], .string(""))
    XCTAssertEqual(progress["phase"], .string("writing"))
    XCTAssertEqual(progress["unitName"], .string("system"))
    XCTAssertEqual(progress["completedUnitCount"], .integer(4))
    XCTAssertEqual(progress["totalUnitCount"], .integer(9))
    XCTAssertEqual(progress["currentUnitPercent"], .integer(35))

    dispatcher.release()
    _ = try await running.value
    let terminal = try await request(
      handler, method: "job.status",
      params: ["jobId": .string(accepted.jobID)])
    guard case .object(let terminalFields)? = terminal.result else {
      return XCTFail("terminal Runtime status must remain available")
    }
    XCTAssertEqual(terminalFields["processProgress"], .null)
  }

  func testFailedJobPublishesStableTypedFailureWithoutUsingTimelineAsProtocol() async throws {
    let (handler, engine) = try makeStack(dispatcher: FailingDispatcher())
    let operation = Data(
      """
      {"documentType":"runtime-operation-request","schemaVersion":"1.0.0",\
      "requestId":"req-typed-failure","idempotencyKey":"idem-typed-failure",\
      "target":{"targetId":"TGT-TYPED-FAILURE","expectedBindingRevision":7},\
      "operation":{"id":"observe.device","version":1}}
      """.utf8)
    let accepted = try await engine.submit(operation)
    let terminal = try await engine.run(jobID: accepted.jobID)
    XCTAssertEqual(terminal.state, JobState.failed.rawValue)

    let response = try await request(
      handler, method: "job.status", params: ["jobId": .string(accepted.jobID)])
    guard case .object(let fields)? = response.result,
      case .object(let failure)? = fields["failure"]
    else { return XCTFail("failed Runtime status must carry typed failure facts") }
    XCTAssertEqual(failure["schemaVersion"], .string("1.0.0"))
    XCTAssertEqual(failure["code"], .string("executionFailed"))
    XCTAssertEqual(failure["category"], .string("execution"))
    XCTAssertEqual(failure["retryability"], .string("runtimeDecisionRequired"))
    XCTAssertEqual(failure["recovery"], .string("inspectJob"))
    XCTAssertNil(failure["summary"])
    XCTAssertNil(failure["diagnostic"])
  }

  func testOperationSurfaceComesFromCatalog() async throws {
    let (handler, _) = try makeStack()
    let list = await handler.handleFrame(
      Data("{\"protocolVersion\":\"1.0.0\",\"contractIdentity\":\"\(ArkDeckControlProtocol.contractIdentity)\",\"id\":\"l\",\"method\":\"operation.list\"}".utf8))
    guard case .array(let values)? = list.result else {
      return XCTFail("operation.list must return an array")
    }
    XCTAssertEqual(values.count, RuntimeOperationCatalog.operations.count)
    let rows = values.compactMap { value -> [String: JSONValue]? in
      guard case .object(let row) = value else { return nil }
      return row
    }
    XCTAssertEqual(rows.count, values.count, "every operation must carry runtime availability")
    let observe = rows.first { $0["reference"] == .string("observe.device@1") }
    XCTAssertEqual(observe?["availability"], .string("available"))
    XCTAssertEqual(observe?["reasons"], .array([]))
    let flash = rows.first { $0["reference"] == .string("flash.dayu200") }
    XCTAssertEqual(flash?["availability"], .string("unavailable"))
    guard case .array(let flashReasons)? = flash?["reasons"] else {
      return XCTFail("unavailable operation must explain why")
    }
    let flashReasonStrings = flashReasons.compactMap { value -> String? in
      guard case .string(let reason) = value else { return nil }
      return reason
    }
    XCTAssertEqual(flashReasonStrings.count, flashReasons.count)
    XCTAssertEqual(
      Set(flashReasonStrings).count, flashReasonStrings.count,
      "operation.list must not repeat an identical availability reason")
    XCTAssertTrue(
      flashReasons.contains { value in
        guard case .string(let reason) = value else { return false }
        return reason.contains("arkforge") && reason.contains("not registered")
      })
    let describe = try await request(
      handler, method: "operation.describe", params: ["reference": .string("flash.dayu200")])
    guard case .object(let fields)? = describe.result else {
      return XCTFail("describe must return an object")
    }
    XCTAssertEqual(fields["minimumEffect"], .string("destructive"))
    XCTAssertEqual(fields["provider"], .string("arkforge"))
    XCTAssertEqual(fields["availability"], .string("unavailable"))
    guard case .array(let reasons)? = fields["availabilityReasons"] else {
      return XCTFail("describe must include availability reasons")
    }
    XCTAssertFalse(reasons.isEmpty)
  }

  func testManagedHDCRuntimeStatusIsPathFreeReadOnlyAndClosed() async throws {
    let diagnostics = HDCManagedRuntimeDiagnostics(
      executableSHA256: String(repeating: "a", count: 64),
      clientVersion: "3.2.0f",
      serverVersion: "3.2.0f",
      endpoint: "127.0.0.1:8710",
      endpointSource: "default")
    let (handler, _) = try makeStack(hdcRuntimeDiagnostics: diagnostics)

    let response = try await request(handler, method: "runtime.hdc.status")
    guard case .object(let result)? = response.result else {
      return XCTFail("runtime.hdc.status must return an object")
    }
    XCTAssertTrue(response.ok)
    XCTAssertEqual(result["availability"], .string("unavailable"))
    XCTAssertEqual(result["schemaVersion"], .string("arkdeck.runtime-hdc-status/1"))
    XCTAssertEqual(result["executableSHA256"], .null)
    XCTAssertEqual(result["clientVersion"], .null)
    XCTAssertEqual(result["serverVersion"], .null)
    XCTAssertEqual(result["endpoint"], .null)
    XCTAssertEqual(result["serverHealth"], .string("unknown"))
    XCTAssertEqual(result["ownership"], .string("unknown"))
    XCTAssertNil(result["path"])
    XCTAssertNil(result["executable"])
    XCTAssertNil(result["arguments"])
    XCTAssertNil(result["argv"])

    let invalid = try await request(
      handler, method: "runtime.hdc.status", params: ["path": .string("/tmp/hdc")])
    XCTAssertFalse(invalid.ok)
    XCTAssertEqual(invalid.error?.code, "invalidParams")

    let (unconfigured, _) = try makeStack()
    let unavailable = try await request(unconfigured, method: "runtime.hdc.status")
    guard case .object(let unavailableResult)? = unavailable.result else {
      return XCTFail("unconfigured runtime status must still be structured")
    }
    XCTAssertEqual(unavailableResult["availability"], .string("unavailable"))
  }

  func testFlashPrerequisitesAreReadOnlyTargetBoundRuntimeFacts() async throws {
    struct Observer: RockchipFlashPrerequisiteObserving {
      func observePrerequisites(
        targetID _: String
      ) async throws -> [RockchipPrerequisiteObservation] {
        RockchipPrerequisiteIdentifier.allCases.map {
          RockchipPrerequisiteObservation(
            identifier: $0,
            status: $0 == .stablePower ? .unknown : .satisfied)
        }
      }
    }
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path:
          "targets-prerequisites", directoryHint: .isDirectory))
    let target = try targets.adopt(
      stableIdentitySHA256: String(repeating: "a", count: 64),
      connectKey: "150100424a544e4600", toolVersion: "3.2.0f",
      nowUTC: "2026-08-08T00:00:00Z"
    ).record
    let (handler, _) = try makeStack(
      targetStore: targets, flashPrerequisiteObserver: Observer())

    let response = try await request(
      handler, method: "flash.prerequisites",
      params: [
        "targetId": .string(target.targetID),
        "profileReference": .string("dayu200"),
      ])
    guard case .object(let result)? = response.result,
      case .array(let observations)? = result["observations"]
    else { return XCTFail("prerequisite read must return a bound result") }
    XCTAssertTrue(response.ok)
    XCTAssertEqual(result["targetId"], .string(target.targetID))
    XCTAssertEqual(result["bindingRevision"], .integer(Int64(target.bindingRevision)))
    XCTAssertEqual(observations.count, RockchipPrerequisiteIdentifier.allCases.count)

    let missing = try await request(
      handler, method: "flash.prerequisites",
      params: [
        "targetId": .string("target-missing"),
        "profileReference": .string("dayu200"),
      ])
    XCTAssertFalse(missing.ok)
    XCTAssertEqual(missing.error?.code, "notFound")
  }

  /// CHG-2026-068 LPP-AC-2/5: every preview state crosses the wire as itself,
  /// a runtime without a composed lane answers with an honest state rather
  /// than an error, and the parameter gate fails closed.
  func testLanePlanPreviewIsHonestPerStateAndFailsClosedOnParams() async throws {
    struct ScriptedPreviewer: FlashLanePlanPreviewing {
      let outcome: ArkForgeLanePlanPreviewOutcome
      func preview(
        targetID _: String, profileReference _: String, archiveSHA256: String
      ) async -> ArkForgeLanePlanPreviewOutcome {
        XCTAssertEqual(
          archiveSHA256, archiveSHA256.lowercased(),
          "the handler normalizes the digest before it reaches the lane")
        return outcome
      }
    }
    let targets = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path: "targets-lane-preview", directoryHint: .isDirectory))
    let target = try targets.adopt(
      stableIdentitySHA256: String(repeating: "a", count: 64),
      connectKey: "150100424a544e4600", toolVersion: "3.2.0f",
      nowUTC: "2026-08-08T00:00:00Z"
    ).record
    let digest = String(repeating: "E", count: 64)

    let (available, _) = try makeStack(
      targetStore: targets,
      flashLanePlanPreviewer: ScriptedPreviewer(
        outcome: .available(
          planID: "PLAN-preview", planSHA256: String(repeating: "d", count: 64),
          observationMode: "hdc-normal")))
    let response = try await request(
      available, method: "flash.lanePlanPreview",
      params: [
        "targetId": .string(target.targetID),
        "profileReference": .string("dayu200"),
        "archiveSha256": .string(digest),
      ])
    guard case .object(let result)? = response.result else {
      return XCTFail("an available preview must return a structured result")
    }
    XCTAssertTrue(response.ok)
    XCTAssertEqual(result["state"], .string("available"))
    XCTAssertEqual(result["planId"], .string("PLAN-preview"))
    XCTAssertEqual(result["planSha256"], .string(String(repeating: "d", count: 64)))
    XCTAssertEqual(result["observationMode"], .string("hdc-normal"))
    XCTAssertEqual(result["targetId"], .string(target.targetID))
    XCTAssertEqual(result["bindingRevision"], .integer(Int64(target.bindingRevision)))

    let (assessment, _) = try makeStack(
      targetStore: targets,
      flashLanePlanPreviewer: ScriptedPreviewer(
        outcome: .planNotExecutable(
          availability: "unavailable", reason: "maturity is hardwareGated",
          unknowns: ["RK-M02": "combination is hardwareGated"])))
    let gated = try await request(
      assessment, method: "flash.lanePlanPreview",
      params: [
        "targetId": .string(target.targetID),
        "profileReference": .string("dayu200"),
        "archiveSha256": .string(digest),
      ])
    guard case .object(let gatedResult)? = gated.result else {
      return XCTFail("an assessment preview must return a structured result")
    }
    XCTAssertEqual(gatedResult["state"], .string("planNotExecutable"))
    XCTAssertEqual(gatedResult["reason"], .string("maturity is hardwareGated"))
    XCTAssertEqual(
      gatedResult["unknowns"],
      .array([.string("RK-M02: combination is hardwareGated")]))

    let (bare, _) = try makeStack(targetStore: targets)
    let notComposed = try await request(
      bare, method: "flash.lanePlanPreview",
      params: [
        "targetId": .string(target.targetID),
        "profileReference": .string("dayu200"),
        "archiveSha256": .string(digest),
      ])
    guard case .object(let bareResult)? = notComposed.result else {
      return XCTFail("a runtime without a lane must still answer with a state")
    }
    XCTAssertTrue(notComposed.ok)
    XCTAssertEqual(bareResult["state"], .string("laneNotComposed"))

    let invalid = try await request(
      available, method: "flash.lanePlanPreview",
      params: [
        "targetId": .string(target.targetID),
        "profileReference": .string("dayu200"),
        "archiveSha256": .string("not-a-digest"),
      ])
    XCTAssertFalse(invalid.ok)
    XCTAssertEqual(invalid.error?.code, "invalidParams")

    let unknownTarget = try await request(
      available, method: "flash.lanePlanPreview",
      params: [
        "targetId": .string("target-missing"),
        "profileReference": .string("dayu200"),
        "archiveSha256": .string(digest),
      ])
    XCTAssertFalse(unknownTarget.ok)
    XCTAssertEqual(unknownTarget.error?.code, "notFound")
  }

  func testDeviceAccessDiscoveryIsReadOnlyRedactedAndRejectsCallerPaths() async throws {
    struct Observer: RockchipDeviceAccessObserving {
      let fails: Bool
      func observeDeviceAccess() throws -> [RockchipDeviceMode] {
        if fails { throw NSError(domain: "private-usb-identity", code: 1) }
        return [.loader, .maskrom]
      }
    }
    let (handler, engine) = try makeStack(rockchipDeviceAccessObserver: Observer(fails: false))
    let response = try await request(handler, method: "flash.device-access")
    XCTAssertTrue(response.ok)
    XCTAssertEqual(response.result, .object([
      "observationCount": .integer(2),
      "observedModes": .array([.string("Loader"), .string("Maskrom")]),
    ]))
    let refused = try await request(
      handler, method: "flash.device-access", params: ["socketPath": .string("/caller/path")])
    XCTAssertFalse(refused.ok)
    XCTAssertEqual(refused.error?.code, "invalidParams")
    let (failing, _) = try makeStack(rockchipDeviceAccessObserver: Observer(fails: true))
    let failure = try await request(failing, method: "flash.device-access")
    XCTAssertFalse(failure.ok)
    XCTAssertFalse((failure.error?.message ?? "").contains("private"))
    let (unconfigured, _) = try makeStack()
    let unavailable = try await request(unconfigured, method: "flash.device-access")
    XCTAssertFalse(unavailable.ok)
    let jobs = try await engine.listJobs()
    XCTAssertTrue(jobs.isEmpty)
  }

  /// #1786 shipped the `flash reconcile-alias` leaf with its handler, its CLI
  /// registry entry, its regenerated contract products and 44 passing tests,
  /// and the daemon never published the method: it was absent from
  /// `Contracts/control-protocol.json`, so on the reference host the call
  /// answered `controlMethodUnavailable` / `unknownMethod`. Nothing failed,
  /// because `ControlMethodReachabilityContractTests` only asks whether every
  /// published method dispatches, never whether a leaf that says it reaches the
  /// Runtime points at a published method.
  ///
  /// This exercises the method through the real handler, and records both wire
  /// shapes into the frame corpus the per-method schema is derived from.
  func testReconcileAliasDispatchesAndRedactsItsReceipt() async throws {
    struct Reconciler: RockchipPostFlashAliasReconciling {
      func reconcileReissuedAlias(
        targetID: String, expectedBindingRevision: Int
      ) throws -> RockchipPostFlashAliasReconciliationReceipt {
        guard expectedBindingRevision == 2 else {
          throw RockchipFlashExecutionError.admissionRejected(
            "selected target or binding revision is stale")
        }
        return RockchipPostFlashAliasReconciliationReceipt(
          targetID: targetID, reconciled: true, archivedBindingRevision: 4,
          bindingRevision: expectedBindingRevision,
          hdcIdentitySHA256: String(repeating: "9", count: 64))
      }
    }
    let (handler, _) = try makeStack(rockchipPostFlashAliasReconciler: Reconciler())

    let reconciled = try await request(
      handler, method: "flash.reconcile-alias",
      params: [
        "targetId": .string("TGT-SELECTED"),
        "expectedBindingRevision": .integer(2),
      ])
    guard case .object(let receipt)? = reconciled.result else {
      return XCTFail("reconciliation must return a receipt: \(reconciled.error?.message ?? "-")")
    }
    XCTAssertTrue(reconciled.ok, reconciled.error?.message ?? "-")
    XCTAssertEqual(receipt["targetId"], .string("TGT-SELECTED"))
    XCTAssertEqual(receipt["reconciled"], .bool(true))
    XCTAssertEqual(receipt["archivedBindingRevision"], .integer(4))
    XCTAssertEqual(receipt["bindingRevision"], .integer(2))
    XCTAssertEqual(
      Set(receipt.keys),
      [
        "targetId", "reconciled", "archivedBindingRevision", "bindingRevision",
        "hdcIdentitySha256",
      ])
    // The raw connect key never leaves the product boundary.
    XCTAssertNil(receipt["hdcConnectKey"])
    XCTAssertNil(receipt["serial"])
    XCTAssertNil(receipt["usbTopology"])

    let refused = try await request(
      handler, method: "flash.reconcile-alias",
      params: [
        "targetId": .string("TGT-SELECTED"),
        "expectedBindingRevision": .integer(9),
      ])
    XCTAssertFalse(refused.ok)
    XCTAssertNil(refused.result)
    XCTAssertEqual(refused.error?.code, "rejected")
  }

  func testBootloaderStatusAndClosedLoaderBindingHaveRedactedWireShapes() async throws {
    struct StatusObserver: RockchipBootloaderStatusObserving {
      func observeBootloaderStatus() throws -> RockchipBootloaderStatus {
        RockchipBootloaderStatus(
          disposition: .unbound,
          observationCount: 1,
          mode: "loader",
          targetID: nil,
          bindingRevision: nil)
      }
    }
    struct BindingCoordinator: RockchipLoaderBindingCoordinating {
      func bindCurrentLoader(
        targetID: String,
        expectedBindingRevision: Int
      ) throws -> RockchipLoaderBindingReceipt {
        RockchipLoaderBindingReceipt(
          targetID: targetID,
          previousRevision: expectedBindingRevision,
          currentRevision: expectedBindingRevision,
          updated: true,
          selectionEvidenceSHA256: String(repeating: "c", count: 64))
      }
    }
    let (handler, _) = try makeStack(
      rockchipBootloaderStatusObserver: StatusObserver(),
      rockchipLoaderBindingCoordinator: BindingCoordinator())

    let observed = try await request(handler, method: "flash.bootloader-status")
    guard case .object(let status)? = observed.result else {
      return XCTFail("bootloader status must be an object")
    }
    XCTAssertTrue(observed.ok)
    XCTAssertEqual(status["disposition"], .string("unbound"))
    XCTAssertEqual(status["observationCount"], .integer(1))
    XCTAssertEqual(status["mode"], .string("loader"))
    XCTAssertEqual(status["targetId"], .null)
    XCTAssertEqual(
      Set(status.keys),
      ["disposition", "observationCount", "mode", "targetId", "bindingRevision"])

    let bound = try await request(
      handler,
      method: "flash.bind-current-loader",
      params: [
        "targetId": .string("TGT-SELECTED"),
        "expectedBindingRevision": .integer(2),
      ])
    guard case .object(let receipt)? = bound.result else {
      return XCTFail("Loader binding must return a receipt")
    }
    XCTAssertTrue(bound.ok, bound.error?.message ?? "-")
    XCTAssertEqual(receipt["targetId"], .string("TGT-SELECTED"))
    XCTAssertEqual(receipt["previousBindingRevision"], .integer(2))
    XCTAssertEqual(receipt["bindingRevision"], .integer(2))
    XCTAssertEqual(receipt["settledJobId"], .null)
    XCTAssertNil(receipt["serial"])
    XCTAssertNil(receipt["usbTopology"])
  }

  func testPlanPreviewRemainsReadOnlyAndCapabilityAdministrationIsNotAgentFacing() async throws {
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { "2026-07-29T00:00:00Z" })
    let artifact = try await artifactStore.publish(
      RuntimeArtifactPublicationRequest(
        jobID: "input-hap-target-001", sessionID: "session-input-hap-target-001",
        stepID: "import-hap", name: "demo.hap",
        mediaType: "application/vnd.openharmony.hap",
        privacy: .standard, retentionClass: .pinnedUntilVerified,
        sourceOperation: "artifact.import-hap", providerID: "host",
        bindingSnapshot: ArtifactBindingSnapshot(
          targetID: "TGT-001", bindingRevision: 7,
          stableIdentitySHA256:
            "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1"),
        contents: Data("PK\u{03}\u{04}signed-hap".utf8)))
    let lease = try await artifactStore.leaseReference(
      jobID: artifact.jobID, artifactID: artifact.artifactID)
    let (handler, engine) = try makeStack(artifactStore: artifactStore)
    let operationRequest = try RuntimeOperationRequest(
      requestID: "agent-request-capability-draft-001",
      idempotencyKey: "agent-execution-capability-draft-001",
      target: DurableTargetReference(targetID: "TGT-001", expectedBindingRevision: 7),
      operation: RuntimeOperationReference(id: "debug.hap", version: 1),
      inputs: [
        "hapArtifactLease": .string(lease),
        "bundleName": .string("com.example.demo"),
        "abilityName": .string("EntryAbility"),
        "installPolicy": .string("installOrReplace"),
        "cleanupPolicy": .string("uninstall"),
        "captureDiagnostics": .bool(true),
        "diagnosticsDurationSeconds": .integer(5),
        "portForwardProfile": .string("none"),
      ])
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let operationData = try encoder.encode(operationRequest)
    let operationJSON = try XCTUnwrap(String(data: operationData, encoding: .utf8))
    let planned = try await request(
      handler, method: "job.plan",
      params: ["requestJson": .string(operationJSON)])
    XCTAssertTrue(planned.ok, planned.error?.message ?? "-")
    guard case .object(let plan)? = planned.result else {
      return XCTFail("job.plan must return a Runtime plan-only preview")
    }
    XCTAssertEqual(plan["executionMode"], .string("planOnly"))
    XCTAssertEqual(plan["jobAdmitted"], .bool(false))
    XCTAssertEqual(plan["dispatchDisposition"], .string("notDispatched"))
    XCTAssertNil(plan["capability"])
    let jobsAfterPlan = try await engine.listJobs()
    XCTAssertTrue(jobsAfterPlan.isEmpty)

    let drafted = try await request(
      handler, method: "capability.draft",
      params: [
        "requestJson": .string(operationJSON),
        "validitySeconds": .integer(3_600),
        "maximumUses": .integer(3),
      ])
    XCTAssertFalse(drafted.ok)
    XCTAssertEqual(drafted.error?.code, "unknownMethod")
    XCTAssertTrue((drafted.error?.message ?? "").contains("not published"))

    for method in ["capability.install", "capability.revoke"] {
      let rejected = try await request(handler, method: method, params: [:])
      XCTAssertFalse(rejected.ok, method)
      XCTAssertEqual(rejected.error?.code, "unknownMethod", method)
      XCTAssertTrue(
        (rejected.error?.message ?? "").contains("not published"), method)
    }
    let statuses = try await request(handler, method: "capability.list")
    XCTAssertEqual(statuses.result, .array([]))
    let jobsAfterRejections = try await engine.listJobs()
    XCTAssertTrue(jobsAfterRejections.isEmpty)
  }

  /// MU-3 (CHG-2026-048) implemented adoption; this composition still
  /// omits the bootstrap machine, so adoption must fail closed rather than
  /// silently succeed with no target store behind it.
  func testTargetAdoptFailsClosedWithoutBootstrapComposition() async throws {
    let (handler, _) = try makeStack()
    let adopt = await handler.handleFrame(
      Data("{\"protocolVersion\":\"1.0.0\",\"contractIdentity\":\"\(ArkDeckControlProtocol.contractIdentity)\",\"id\":\"a\",\"method\":\"target.adopt\"}".utf8))
    XCTAssertFalse(adopt.ok)
    XCTAssertEqual(adopt.error?.code, "unknownMethod")
    XCTAssertTrue(
      (adopt.error?.message ?? "").contains("observation owner"),
      "the refusal must name the missing composition: \(adopt.error?.message ?? "-")")
    // target.list is equally unavailable without a store - never an empty
    // list, which would read as "no devices adopted".
    let list = await handler.handleFrame(
      Data("{\"protocolVersion\":\"1.0.0\",\"contractIdentity\":\"\(ArkDeckControlProtocol.contractIdentity)\",\"id\":\"l\",\"method\":\"target.list\"}".utf8))
    XCTAssertFalse(list.ok)
    XCTAssertEqual(list.error?.code, "internalError")
  }
}
