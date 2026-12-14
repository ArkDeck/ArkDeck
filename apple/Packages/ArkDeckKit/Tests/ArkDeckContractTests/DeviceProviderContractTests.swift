import XCTest

@testable import ArkDeckCore
@testable import ArkDeckOpenHarmony
@testable import ArkDeckWorkflows

final class DeviceProviderContractTests: XCTestCase {
  private struct FactsPort: HDCObservationFactsPort {
    func currentFacts(targetID: String) async throws -> ProviderFacts {
      ProviderFacts(
        providerID: "hdc", toolVersion: "3.2.0f",
        toolSHA256: String(repeating: "a", count: 64),
        serverFacts: ["endpoint": "127.0.0.1:8710"],
        deviceIdentitySHA256: String(repeating: "b", count: 64),
        deviceMode: "hdc", buildFingerprint: "fixture-build",
        profileID: "openharmony-standard@1", collectedAtUTC: "2026-07-29T00:00:00Z")
    }
  }

  private struct RockchipFactsPort: RockchipRuntimeFactsPort {
    func currentFacts(targetID: String) async throws -> ProviderFacts {
      ProviderFacts(
        providerID: "rockchip", toolVersion: "arkforged native RockUSB",
        toolSHA256: String(repeating: "c", count: 64),
        serverFacts: [
          TargetStoreRockchipRuntimeFactsPort.crossModeBindingServerFactKey:
            TargetStoreRockchipRuntimeFactsPort.crossModeBindingSatisfied,
          TargetStoreRockchipRuntimeFactsPort.hdcAliasIdentityServerFactKey:
            "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
          TargetStoreRockchipRuntimeFactsPort.hdcAliasTopologyServerFactKey: "42",
        ],
        targetID: targetID, bindingRevision: 1,
        deviceIdentitySHA256:
          "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
        executionConnectKey: "150100424a544e4600",
        deviceMode: "hdc", buildFingerprint: nil,
        profileID: "dayu200", collectedAtUTC: "2026-07-30T00:00:00Z")
    }
  }

  private var hdc: HDCObservationProviderAdapter {
    HDCObservationProviderAdapter(factsPort: FactsPort())
  }

  private var context: ProviderExecutionContext {
    ProviderExecutionContext(
      jobID: "job-1", stepID: "step-1", targetID: "TGT-1", bindingRevision: 1,
      connectKey: "150100424a544e4600",
      expectedIdentitySHA256:
        "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
      toolVersion: "3.2.0f", toolSHA256: String(repeating: "a", count: 64),
      nowUTC: "2026-07-29T00:00:00Z")
  }

  func testRegistryHoldsBothProviders() {
    let registry = DeviceProviderRegistry(providers: [
      hdc, ArkForgeFlashProviderAdapter(factsPort: RockchipFactsPort()),
    ])
    XCTAssertEqual(registry.registeredProviderIDs, ["arkforge", "hdc"])
    XCTAssertNotNil(registry.provider(id: "hdc"))
    XCTAssertNotNil(registry.provider(id: "arkforge"))
    XCTAssertNotNil(
      registry.provider(id: "rockchip"),
      "legacy durable provider identities must resolve through the ArkForge adapter")
    XCTAssertNil(registry.provider(id: "adb"))
  }

  func testRockchipExecutionAdmissionRequiresCrossModeBindingFact() async throws {
    let operation = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let provider = ArkForgeFlashProviderAdapter(
      factsPort: RockchipFactsPort(), availability: .available)
    let ready = try await provider.resolveFacts(targetID: "TGT-1")
    XCTAssertNil(provider.executionAdmissionBlocker(for: operation, facts: ready))

    let missingPostflightRoute = ProviderFacts(
      providerID: ready.providerID, toolVersion: ready.toolVersion,
      toolSHA256: ready.toolSHA256,
      serverFacts: [
        TargetStoreRockchipRuntimeFactsPort.crossModeBindingServerFactKey:
          TargetStoreRockchipRuntimeFactsPort.crossModeBindingSatisfied
      ], targetID: ready.targetID, bindingRevision: ready.bindingRevision,
      deviceIdentitySHA256: ready.deviceIdentitySHA256,
      executionConnectKey: ready.executionConnectKey,
      deviceMode: ready.deviceMode, buildFingerprint: ready.buildFingerprint,
      profileID: ready.profileID, collectedAtUTC: ready.collectedAtUTC)
    XCTAssertEqual(
      provider.executionAdmissionBlocker(
        for: operation, facts: missingPostflightRoute),
      "flash.postFlashHDCBindingUnprepared: target TGT-1 has no trusted HDC identity "
        + "and USB topology for postflight")

    let unprepared = ProviderFacts(
      providerID: ready.providerID, toolVersion: ready.toolVersion,
      toolSHA256: ready.toolSHA256,
      serverFacts: [
        TargetStoreRockchipRuntimeFactsPort.crossModeBindingServerFactKey:
          TargetStoreRockchipRuntimeFactsPort.crossModeBindingUnprepared
      ], targetID: ready.targetID, bindingRevision: ready.bindingRevision,
      deviceIdentitySHA256: ready.deviceIdentitySHA256,
      executionConnectKey: ready.executionConnectKey,
      deviceMode: ready.deviceMode, buildFingerprint: ready.buildFingerprint,
      profileID: ready.profileID, collectedAtUTC: ready.collectedAtUTC)
    XCTAssertEqual(
      provider.executionAdmissionBlocker(for: operation, facts: unprepared),
      "flash.crossModeBindingUnprepared: target TGT-1 is not covered by the durable "
        + "DAYU200 cross-mode binding")
  }

  func testHDCActionMappingIsClosedAndFailClosed() throws {
    let observe = try XCTUnwrap(RuntimeOperationCatalog.descriptor(reference: "observe.device@1"))
    let probeTool = observe.steps.first { $0.kind == .probeHostTool }!
    XCTAssertEqual(
      try hdc.action(for: probeTool, operation: observe, inputs: [:]), .hdc(.observeTool))
    let probeDevice = observe.steps.first { $0.kind == .probeDevice }!
    if case .hdc(.observeDevice) = try hdc.action(for: probeDevice, operation: observe, inputs: [:])
    {
    } else {
      XCTFail("probeDevice must map to observeDevice")
    }
    let model = observe.steps.first { $0.stepID == "read-evidence-model" }!
    XCTAssertEqual(
      try hdc.action(for: model, operation: observe, inputs: [:]),
      .hdc(.queryProperty(.productName)),
      "the published deviceModel read must use the branded HDC product name, not generic ohos")
    // T13 (CHG-2026-049) implemented the mutation family, so the failure
    // mode moved rather than disappeared: an install without its declared
    // inputs is still refused, never guessed at.
    let debug = try XCTUnwrap(RuntimeOperationCatalog.descriptor(reference: "debug.hap@1"))
    let install = debug.steps.first { $0.kind == .installPackage }!
    XCTAssertThrowsError(try hdc.action(for: install, operation: debug, inputs: [:])) { error in
      guard case DeviceProviderError.unsupportedAction(let detail) = error else {
        return XCTFail("expected unsupportedAction, got \(error)")
      }
      XCTAssertTrue(detail.contains("bundleName"), detail)
    }
    // A kind with no registered action at all still fails closed.
    let flash = try XCTUnwrap(RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let flashStep = flash.steps.first { $0.kind == .flashPartition }!
    XCTAssertThrowsError(try hdc.action(for: flashStep, operation: flash, inputs: [:])) { error in
      guard case DeviceProviderError.unsupportedStepKind = error else {
        return XCTFail("expected unsupportedStepKind, got \(error)")
      }
    }
  }

  func testVerifyIsSemanticNeverExitCode() throws {
    // Exit 0 with unparseable stdout must NOT verify.
    let garbage = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data("something else entirely".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.1)
    let outcome = try hdc.verify(receipt: garbage, action: .hdc(.observeTool), context: context)
    guard case .unknown = outcome else {
      return XCTFail("exit 0 + garbage must be unknown, got \(outcome)")
    }
    // A parsed registered version verifies.
    let good = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data("Ver: 3.2.0f\n".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .verified(let summary) = try hdc.verify(
        receipt: good, action: .hdc(.observeTool), context: context)
    else {
      return XCTFail("registered version must verify")
    }
    XCTAssertEqual(summary["toolVersion"], "3.2.0f")
    // Unregistered version: unsupported, fail closed.
    let unknownVersion = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data("Ver: 9.9.9x\n".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .unsupported = try hdc.verify(
        receipt: unknownVersion, action: .hdc(.observeTool), context: context)
    else {
      return XCTFail("unregistered version must be unsupported")
    }
  }

  func testInstallSurfacesBoundedPackageManagerRejectionButStillRequiresReadbackForSuccess()
    throws
  {
    let artifactID = "ART-0123456789abcdef0123456789abcdef"
    let staged = try hdc.mintStagedArtifact(
      jobID: "job-1", stepID: "send-hap",
      artifactLeaseID: "lease-v1:job-input:\(artifactID)",
      expectedSHA256: String(repeating: "c", count: 64))
    let bundle = try HDCBundleReference(bundleName: "com.example.demo")
    let action = TypedProviderAction.hdc(.installPackage(staged, bundle: bundle))

    let rejected = ProviderProcessReceipt(
      exitStatus: 0,
      stdout: Data("error: install failed: incompatible api".utf8),
      stderr: Data(), stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .failed(let code, let detail) = try hdc.verify(
        receipt: rejected, action: action, context: context)
    else {
      return XCTFail("package-manager rejection must fail before readback")
    }
    XCTAssertEqual(code, "installRejected")
    XCTAssertTrue(detail.contains("outBytes=39"), detail)
    XCTAssertTrue(detail.contains("outHex=6572726f723a"), detail)
    XCTAssertFalse(detail.contains("incompatible api"), detail)

    let unauthorized = ProviderProcessReceipt(
      exitStatus: 0,
      stdout: Data(
        "error: failed to install bundle.\ncode:9568423\n"
          .appending("error: the device is unauthorized\n").utf8),
      stderr: Data(), stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .failed(let authorizationCode, let authorizationDetail) = try hdc.verify(
        receipt: unauthorized, action: action, context: context)
    else {
      return XCTFail("the registered device authorization rejection must be named")
    }
    XCTAssertEqual(authorizationCode, "deviceUDIDUnauthorized")
    XCTAssertEqual(
      authorizationDetail,
      "package signing profile does not authorize the connected device (bm code 9568423)")

    let accepted = ProviderProcessReceipt(
      exitStatus: 0,
      stdout: Data("install bundle successfully.".utf8),
      stderr: Data(), stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .unknown = try hdc.verify(
        receipt: accepted, action: action, context: context)
    else {
      return XCTFail("package-manager success still requires package readback")
    }

    let legacyEmpty = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data(), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .unknown = try hdc.verify(
        receipt: legacyEmpty, action: action, context: context)
    else {
      return XCTFail("registered empty-output shape must remain unknown")
    }
  }

  func testObserveServerUsesItsOwnShapeNotTheVersionShape() throws {
    // The `-v` output must NOT verify a server check: that conflation is
    // exactly what reached hardware and produced outcomeUnknown.
    let versionShape = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data("Ver: 3.2.0f\n".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .unknown = try hdc.verify(
        receipt: versionShape, action: .hdc(.observeServer), context: context)
    else {
      return XCTFail("the -v shape must not satisfy a server check")
    }
    let serverShape = ProviderProcessReceipt(
      exitStatus: 0,
      stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n".utf8),
      stderr: Data(), stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .verified(let summary) = try hdc.verify(
        receipt: serverShape, action: .hdc(.observeServer), context: context)
    else {
      return XCTFail("the real checkserver shape must verify")
    }
    XCTAssertEqual(summary["clientVersion"], "3.2.0f")
    XCTAssertEqual(summary["serverVersion"], "3.2.0f")

    // Client/server disagreement is a named failure, never success.
    let mismatch = ProviderProcessReceipt(
      exitStatus: 0,
      stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0d\n".utf8),
      stderr: Data(), stdoutTruncated: false, durationSeconds: 0.1)
    guard
      case .failed(let code, _) = try hdc.verify(
        receipt: mismatch, action: .hdc(.observeServer), context: context)
    else {
      return XCTFail("a version mismatch must fail, not pass")
    }
    XCTAssertEqual(code, "serverVersionMismatch")
  }

  func testRockchipVerifyRequiresDurableRecordReference() throws {
    let rockchip = ArkForgeFlashProviderAdapter(factsPort: RockchipFactsPort())
    let action = TypedProviderAction.rockchip(
      .enterLoader(connectKey: "150100424a544e4600"))
    let withoutRecord = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data(), stderr: Data(), stdoutTruncated: false, durationSeconds: 1)
    guard
      case .unknown = try rockchip.verify(
        receipt: withoutRecord, action: action, context: context)
    else {
      return XCTFail("flash without a durable manifest reference can never verify")
    }
    let withRecord = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data(), stderr: Data(), stdoutTruncated: false, durationSeconds: 1,
      hostManagedRecordID: "manifest-1",
      hostManagedSummary: ["firmware": "OpenHarmony-7.0.0.37"])
    guard
      case .verified(let summary) = try rockchip.verify(
        receipt: withRecord, action: action, context: context)
    else {
      return XCTFail("host-managed record must verify")
    }
    XCTAssertEqual(summary["recordId"], "manifest-1")
    XCTAssertEqual(summary["firmware"], "OpenHarmony-7.0.0.37")
  }

  func testReconcileSemantics() async throws {
    let reference = ProviderDurableIntentReference(
      jobID: "job-1", stepID: "s", intentEventID: "i", action: .hdc(.observeTool))
    let outcome = try await hdc.reconcile(intent: reference, context: context)
    XCTAssertEqual(outcome, .confirmedNotExecuted, "read-only re-observation is always safe")

    // The destructive Rockchip reconcile asserted here went with its action
    // (CHG-2026-059). ArkDeck can no longer observe what a Rockchip write left
    // behind, so it no longer claims to; the legacy-journal path is covered by
    // `testALegacyRockchipWriteIntentDecodesToANamedRefusal`.
  }

  func testLoweredPlansCarryNoRawCommandSurface() throws {
    let plan = try hdc.lower(action: .hdc(.observeTool), context: context)
    guard case .process(_, let summary, let timeout) = plan.kind else {
      return XCTFail("observation lowers to a process plan")
    }
    XCTAssertEqual(summary, ["-v"])
    XCTAssertNotNil(timeout)
    // Mismatched provider/action pairs fail closed.
    XCTAssertThrowsError(
      try hdc.lower(
        action: .rockchip(.enterLoader(connectKey: "150100424a544e4600")),
        context: context))
  }

  func testPortForwardLoweringUsesTheCanonicalFullHDCTaskTuple() throws {
    let forward = try HDCPortForwardSpec(
      direction: .forward, localPort: 23_451, remotePort: 34_561)
    let reverse = try HDCPortForwardSpec(
      direction: .reverse, localPort: 23_452, remotePort: 34_562)

    func arguments(_ action: TypedProviderAction) throws -> [String] {
      let plan = try hdc.lower(action: action, context: context)
      guard case .process(_, let arguments, let timeout) = plan.kind else {
        throw DeviceProviderError.unsupportedAction("port forwarding must use one process")
      }
      XCTAssertEqual(timeout, 30)
      return arguments
    }

    XCTAssertEqual(
      try arguments(.hdc(.createPortForward(forward))),
      ["-t", "150100424a544e4600", "fport", "tcp:23451", "tcp:34561"])
    XCTAssertEqual(
      try arguments(.hdc(.createPortForward(reverse))),
      ["-t", "150100424a544e4600", "rport", "tcp:34562", "tcp:23452"])
    XCTAssertEqual(
      try arguments(.hdc(.removePortForward(forward))),
      ["-t", "150100424a544e4600", "fport", "rm", "tcp:23451", "tcp:34561"])
    XCTAssertEqual(
      try arguments(.hdc(.removePortForward(reverse))),
      ["-t", "150100424a544e4600", "fport", "rm", "tcp:34562", "tcp:23452"])
    for spec in [forward, reverse] {
      XCTAssertEqual(
        try arguments(.hdc(.readPortForwardPresence(spec))),
        ["-t", "150100424a544e4600", "fport", "ls"])
    }
  }

  func testPortForwardReadbackMatchesTupleOrderAndDirection() throws {
    let forward = try HDCPortForwardSpec(
      direction: .forward, localPort: 23_451, remotePort: 34_561)
    let reverse = try HDCPortForwardSpec(
      direction: .reverse, localPort: 23_451, remotePort: 34_561)

    func presence(_ text: String, spec: HDCPortForwardSpec) throws -> String? {
      let receipt = ProviderProcessReceipt(
        exitStatus: 0, stdout: Data(text.utf8), stderr: Data(),
        stdoutTruncated: false, durationSeconds: 0.1)
      guard case .verified(let summary) = try hdc.verify(
        receipt: receipt, action: .hdc(.readPortForwardPresence(spec)), context: context)
      else { return nil }
      return summary["present"]
    }

    let rows = """
      tcp:23451 tcp:34561 [Forward]
      tcp:34561 tcp:23451 [Reverse]
      """
    XCTAssertEqual(try presence(rows, spec: forward), "true")
    XCTAssertEqual(try presence(rows, spec: reverse), "true")
    XCTAssertEqual(
      try presence("tcp:34561 tcp:23451 [Forward]\n", spec: forward), "false",
      "swapped endpoints are a different task")
    XCTAssertEqual(
      try presence("tcp:23451 tcp:34561 [Reverse]\n", spec: forward), "false",
      "the same endpoints in the other direction are a different task")
  }

  func testRockchipMaterializesEveryPublishedRuntimeStepWithoutLegacyAuthorization() throws {
    let descriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let provider = ArkForgeFlashProviderAdapter(
      factsPort: RockchipFactsPort(), availability: .available)
    let inputs: [String: JSONValue] = [
      "deviceProfile": .string("dayu200"),
      "imageBundleLease": .string("lease:flash-artifact"),
      "partitionPlan": .array(
        RockchipFlashProfile.dayu200.mappedPartitions.map {
          .string($0.partitionName)
        }),
      "postFlashVerification": .string("full"),
    ]
    let engineSteps = Set([
      "verify-image-bundle", "hash-images", "confirm-flash-intent", "finalize-session",
    ])
    // The write and its readback are no longer ArkDeck actions: arkforged
    // dispatches them under a StepPermit (CHG-2026-059). This loop therefore
    // covers the steps this authority still materializes itself.
    let arkforgeSteps = Set(["flash-partitions", "verify-flash-readback"])
    for step in descriptor.steps
    where !engineSteps.contains(step.stepID) && !arkforgeSteps.contains(step.stepID) {
      let stepContext = ProviderExecutionContext(
        jobID: flashContext.jobID,
        stepID: step.stepID,
        targetID: flashContext.targetID,
        bindingRevision: flashContext.bindingRevision,
        connectKey: flashContext.connectKey,
        expectedIdentitySHA256: flashContext.expectedIdentitySHA256,
        toolVersion: flashContext.toolVersion,
        toolSHA256: flashContext.toolSHA256,
        serverFacts: flashContext.serverFacts,
        nowUTC: flashContext.nowUTC,
        resolvedInputArtifact: flashContext.resolvedInputArtifact,
        // The version the resolved bundle declares is a fact the Runtime reads
        // when it resolves the lease, and post-flash verification is
        // materialized against it. Supplying it here is what lets every step
        // materialize without touching a file — which is the property this
        // test exists to hold.
        expectedRuntimeBuildVersion: "OpenHarmony-7.0.0.36")
      let action = try provider.action(
        for: step, operation: descriptor, inputs: inputs, context: stepContext)
      XCTAssertEqual(action.effect, step.effect, step.stepID)
      let plan = try provider.lower(action: action, context: stepContext)
      XCTAssertEqual(plan.action, action, step.stepID)
      XCTAssertEqual(
        try PersistedTypedProviderAction(action).materialize(), action,
        "\(step.stepID) did not survive exact-action persistence")
      _ = try RuntimeJobEngine.journalStep(
        for: step, jobID: flashContext.jobID, inputs: inputs, action: action,
        resolvedInputArtifact: flashContext.resolvedInputArtifact)
      guard case .hostManaged(let runtimeDescriptor) = plan.kind else {
        return XCTFail("\(step.stepID) did not produce a host-managed typed plan")
      }
      if ["flash-partitions", "verify-flash-readback"].contains(step.stepID) {
        XCTAssertFalse(
          runtimeDescriptor.identifier.contains(".v1"), runtimeDescriptor.identifier)
      } else {
        // One current label for every Rockchip host-managed action. The bound
        // reconnect and build verification are no longer spelled `.v2`; their
        // names, not a second label, distinguish them from the retired
        // unbound verification.
        XCTAssertTrue(
          runtimeDescriptor.identifier.hasSuffix(".v1")
            || runtimeDescriptor.identifier.contains(".v1:"), runtimeDescriptor.identifier)
        XCTAssertFalse(runtimeDescriptor.identifier.contains(".v2"), runtimeDescriptor.identifier)
      }
      if step.stepID == "wait-for-hdc" {
        XCTAssertEqual(runtimeDescriptor.identifier, "rockchip.hdc.wait-bound-reconnect.v1")
      } else if step.stepID == "rebind-and-verify-build" {
        XCTAssertEqual(runtimeDescriptor.identifier, "rockchip.hdc.verify-bound-build.v1")
      }
      XCTAssertEqual(runtimeDescriptor.jobID, stepContext.jobID)
      XCTAssertEqual(runtimeDescriptor.stepID, step.stepID)
      XCTAssertEqual(runtimeDescriptor.targetID, stepContext.targetID)
      XCTAssertEqual(runtimeDescriptor.bindingRevision, stepContext.bindingRevision)
      XCTAssertEqual(runtimeDescriptor.connectKey, stepContext.connectKey)
      XCTAssertEqual(
        runtimeDescriptor.expectedIdentitySHA256,
        stepContext.expectedIdentitySHA256)
      XCTAssertEqual(runtimeDescriptor.providerExecutableSHA256, stepContext.toolSHA256)
      XCTAssertEqual(runtimeDescriptor.actionSHA256.count, 64)
    }
  }

  func testRockchipRejectsPartitionDriftBeforeAuthorization() throws {
    let descriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let provider = ArkForgeFlashProviderAdapter(
      factsPort: RockchipFactsPort(), availability: .available)
    let flashStep = try XCTUnwrap(
      descriptor.steps.first { $0.stepID == "flash-partitions" })
    XCTAssertThrowsError(
      try provider.action(
        for: flashStep, operation: descriptor,
        inputs: [
          "deviceProfile": .string("dayu200"),
          "partitionPlan": .array([.string("userdata")]),
        ],
        context: flashContext))
  }

  /// The interim contract, asserted live while the executor is absent.
  ///
  /// A flash that cannot be performed must be refused *before* authorization,
  /// and the refusal must name where the capability went. The failure mode this
  /// guards is a plan that authorizes a destructive write and only then finds
  /// it has nobody to perform it — by then a capability has been consumed and a
  /// job has to be reconciled rather than simply not started.
  ///
  /// The end-to-end recovery tests that used to cover this path are skipped
  /// until TASK-AFA-001 step 5; this keeps the boundary itself live.
  func testFlashStepsAreRefusedBeforeAuthorization() throws {
    let descriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let provider = ArkForgeFlashProviderAdapter(
      factsPort: RockchipFactsPort(), availability: .available)
    let legacyInputs: [String: JSONValue] = [
      "imageBundleLease": .string("lease-v1:input-flash:ART-0123456789abcdef0123456789abcdef"),
      "deviceProfile": .string("dayu200"),
      "partitionPlan": .array(
        RockchipFlashProfile.dayu200.mappedPartitions.map {
          .string($0.partitionName)
        }),
      "postFlashVerification": .string("full"),
    ]
    for stepID in ["flash-partitions", "verify-flash-readback"] {
      let step = try XCTUnwrap(descriptor.steps.first { $0.stepID == stepID })
      XCTAssertThrowsError(
        try provider.action(
          for: step, operation: descriptor, inputs: legacyInputs, context: flashContext),
        stepID
      ) { error in
        guard case DeviceProviderError.unsupportedAction(let detail) = error else {
          return XCTFail("\(stepID) must refuse by type, got \(error)")
        }
        XCTAssertTrue(detail.contains("arkforged"), detail)
        XCTAssertTrue(detail.contains("StepPermit"), detail)
      }
    }
  }

  /// A journal written before CHG-2026-059 still decodes — to a refusal that
  /// says what it is.
  ///
  /// This replaces a test that fed a non-canonical artifact path through the
  /// persisted flash action. That action no longer exists, and the property
  /// worth guarding now is the one the removal created: an intact legacy
  /// record whose outcome is unknown must not read as a journal nobody can
  /// parse. One answer sends a person to reconcile a device; the other sends
  /// them looking for corruption that is not there.
  func testALegacyRockchipWriteIntentDecodesToANamedRefusal() throws {
    for kind in ["rockchip.flashPartitions", "rockchip.verifyFlashReadback"] {
      let legacy = try JSONDecoder().decode(
        PersistedTypedProviderAction.self,
        from: Data(#"{"kind":"\#(kind)","arguments":{}}"#.utf8))
      XCTAssertThrowsError(try legacy.materialize()) { error in
        guard case DeviceProviderError.legacyRockchipLoweringIntent(let named) = error else {
          return XCTFail("\(kind) must be refused by name, got \(error)")
        }
        XCTAssertEqual(named, kind)
        XCTAssertTrue("\(error)".contains("not replayable"), "\(error)")
      }
    }

    // An actually-unknown kind still reads as unknown, so the two answers stay
    // distinguishable.
    let unknown = try JSONDecoder().decode(
      PersistedTypedProviderAction.self,
      from: Data(#"{"kind":"rockchip.notAThing","arguments":{}}"#.utf8))
    XCTAssertThrowsError(try unknown.materialize()) { error in
      guard case DeviceProviderError.unsupportedAction = error else {
        return XCTFail("an unknown kind must stay unsupportedAction, got \(error)")
      }
    }
  }

  /// The retired unbound post-flash verification cannot be revived from a
  /// journal.
  ///
  /// `rockchip.verifyBuild` read the model and build back over whatever device
  /// answered a connect key and stamped its receipt `exact-published-profile`.
  /// `verifyBoundBuild` proves the device is the same device first, then reads
  /// it, then publishes the durable binding. Both were `readOnly` under evidence
  /// policy `postFlashBuild`, so no step-level fact distinguished the two
  /// claims — the difference lived entirely inside the action.
  ///
  /// Nothing constructs the retired action any more, which left the decoder as
  /// its only door: these exact bytes materialized into a live action that
  /// lowered to `rockchip.hdc.verify-build.v1` and executed to a success
  /// receipt. The door is now shut, and the action it opened onto is gone from
  /// the type, so the second half of that chain no longer compiles.
  func testARetiredUnboundBuildVerificationIsRefusedByName() throws {
    let retired = try JSONDecoder().decode(
      PersistedTypedProviderAction.self,
      from: Data(
        #"""
        {"kind":"rockchip.verifyBuild","arguments":{
          "connectKey":"device-1",
          "expectedProductModel":"\#(RockchipFlashProfile.dayu200.runtimeProductModel)",
          "expectedBuildVersion":"\#(RockchipFlashProfile.dayu200.runtimeBuildVersion)"}}
        """#.utf8))
    XCTAssertThrowsError(try retired.materialize()) { error in
      guard case DeviceProviderError.unsupportedAction(let detail) = error else {
        return XCTFail("the retired verification must be refused, got \(error)")
      }
      // Named, so the detail says "intact record, retired step" rather than
      // leaving an operator hunting for a corrupt journal that is not there.
      XCTAssertTrue(detail.contains("rockchip.verifyBuild"), detail)
      XCTAssertTrue(detail.contains("does not prove device identity"), detail)
      XCTAssertTrue(detail.contains("rockchip.verifyBoundBuild"), detail)
    }

    // The empty-argument form decoded too: the `string()` helper only checked
    // presence and type, so a record naming no device at all still produced an
    // action. It has to be refused on the kind alone, before any argument is read.
    let bare = try JSONDecoder().decode(
      PersistedTypedProviderAction.self,
      from: Data(#"{"kind":"rockchip.verifyBuild","arguments":{}}"#.utf8))
    XCTAssertThrowsError(try bare.materialize()) { error in
      guard case DeviceProviderError.unsupportedAction(let detail) = error else {
        return XCTFail("the retired verification must be refused, got \(error)")
      }
      XCTAssertTrue(detail.contains("rockchip.verifyBuild"), detail)
    }

    // And the flash operation still materializes a post-flash verification —
    // the bound one. Retiring the weak claim must not have retired the step.
    let descriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "flash.dayu200"))
    let step = try XCTUnwrap(
      descriptor.steps.first { $0.stepID == "rebind-and-verify-build" })
    let context = ProviderExecutionContext(
      jobID: flashContext.jobID, stepID: step.stepID,
      targetID: flashContext.targetID,
      bindingRevision: flashContext.bindingRevision,
      connectKey: flashContext.connectKey,
      expectedIdentitySHA256: flashContext.expectedIdentitySHA256,
      toolVersion: flashContext.toolVersion,
      toolSHA256: flashContext.toolSHA256,
      serverFacts: flashContext.serverFacts,
      nowUTC: flashContext.nowUTC,
      resolvedInputArtifact: flashContext.resolvedInputArtifact,
      expectedRuntimeBuildVersion: "OpenHarmony-7.0.0.36")
    let action = try ArkForgeFlashProviderAdapter(
      factsPort: RockchipFactsPort(), availability: .available
    ).action(
      for: step, operation: descriptor,
      inputs: [
        "deviceProfile": .string("dayu200"),
        "imageBundleLease": .string("lease:flash-artifact"),
        "partitionPlan": .array(
          RockchipFlashProfile.dayu200.mappedPartitions.map {
            .string($0.partitionName)
          }),
        "postFlashVerification": .string("full"),
      ],
      context: context)
    guard case .rockchip(.verifyBoundBuild) = action else {
      return XCTFail("post-flash verification must be the bound one, got \(action)")
    }
    XCTAssertNotEqual(
      try PersistedTypedProviderAction(action).kind,
      PersistedTypedProviderAction.retiredUnboundBuildVerificationKind)
  }

  private var flashBundle: RockchipRuntimeFlashBundle {
    RockchipRuntimeFlashBundle(
      artifactLeaseID: "lease:flash-artifact",
      artifactID: "flash-artifact",
      fileURL: URL(filePath: "/private/tmp/images.tar.gz"),
      sha256: RockchipFlashProfile.dayu200.archiveSHA256,
      byteCount: Int(RockchipFlashProfile.dayu200.archiveSizeBytes),
      partitionNames: RockchipFlashProfile.dayu200.mappedPartitions.map(\.partitionName))
  }

  private var flashContext: ProviderExecutionContext {
    ProviderExecutionContext(
      jobID: "job-flash", stepID: "flash", targetID: "TGT-1", bindingRevision: 1,
      connectKey: "150100424a544e4600",
      expectedIdentitySHA256:
        "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
      toolVersion: "arkforged native RockUSB",
      toolSHA256: String(repeating: "c", count: 64),
      serverFacts: [
        TargetStoreRockchipRuntimeFactsPort.hdcAliasIdentityServerFactKey:
          "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
        TargetStoreRockchipRuntimeFactsPort.hdcAliasTopologyServerFactKey: "42",
      ],
      nowUTC: "2026-07-30T00:00:00Z",
      resolvedInputArtifact: ProviderResolvedInputArtifact(
        artifactID: "flash-artifact",
        fileURL: URL(filePath: "/private/tmp/images.tar.gz"),
        sha256: RockchipFlashProfile.dayu200.archiveSHA256,
        byteCount: Int(RockchipFlashProfile.dayu200.archiveSizeBytes)))
  }

  func testEvidencePropertyReadsUseExactDescriptorBoundTarget() throws {
    let name = try hdc.lower(
      action: .hdc(.queryProperty(.productName)), context: context)
    let model = try hdc.lower(
      action: .hdc(.queryProperty(.productModel)), context: context)
    let firmware = try hdc.lower(
      action: .hdc(.queryProperty(.fullBuildVersion)), context: context)
    guard case .process(_, let nameArgv, _) = name.kind,
      case .process(_, let modelArgv, _) = model.kind,
      case .process(_, let firmwareArgv, _) = firmware.kind
    else {
      return XCTFail("property reads must lower to descriptor-bound process plans")
    }
    XCTAssertEqual(
      nameArgv,
      ["-t", "150100424a544e4600", "shell", "param", "get", "const.product.name"])
    XCTAssertEqual(
      modelArgv,
      ["-t", "150100424a544e4600", "shell", "param", "get", "const.product.model"])
    XCTAssertEqual(
      firmwareArgv,
      ["-t", "150100424a544e4600", "shell", "param", "get", "const.ohos.fullname"])
    let missingTarget = ProviderExecutionContext(
      jobID: "job-1", stepID: "read-evidence-model", targetID: "TGT-1",
      bindingRevision: 1, nowUTC: "2026-07-29T00:00:00Z")
    XCTAssertThrowsError(
      try hdc.lower(action: .hdc(.queryProperty(.productModel)), context: missingTarget))
  }

  // MARK: - D2: stop/uninstall are judged by their readback

  private func mutationReceipt(
    mutation: String, mutationExit: Int32, probe: String, probeExit: Int32
  ) -> ProviderProcessReceipt {
    func sub(_ stdout: String, exit: Int32) -> ProviderSubprocessReceipt {
      ProviderSubprocessReceipt(
        exitStatus: exit, stdout: Data(stdout.utf8), stderr: Data(),
        stdoutTruncated: false, durationSeconds: 0.01)
    }
    return ProviderProcessReceipt(
      exitStatus: probeExit, stdout: Data(), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.02,
      subprocesses: [sub(mutation, exit: mutationExit), sub(probe, exit: probeExit)])
  }

  /// The exact "exit 0 but nothing happened" shape D2 was filed for: `aa
  /// force-stop` reports success while the process is still there.
  func testCleanForceStopWithALiveProcessCannotVerify() throws {
    let ability = try HDCAbilityReference(
      bundle: try HDCBundleReference(bundleName: "com.example.demo"),
      abilityName: "EntryAbility")
    let outcome = try hdc.verify(
      receipt: mutationReceipt(
        mutation: "force-stop ok", mutationExit: 0, probe: "3421\n", probeExit: 0),
      action: .hdc(.stopAbility(ability)), context: context)
    guard case .failed(let code, _) = outcome else {
      return XCTFail("a surviving process must fail the stop, got \(outcome)")
    }
    XCTAssertEqual(code, "stopIneffective")
  }

  /// And the converse: a non-zero force-stop whose process is gone is a
  /// success, because the exit status was never the evidence.
  func testStopVerifiesOnAnAbsentProcessEvenWhenForceStopReportsFailure() throws {
    let ability = try HDCAbilityReference(
      bundle: try HDCBundleReference(bundleName: "com.example.demo"),
      abilityName: "EntryAbility")
    let outcome = try hdc.verify(
      receipt: mutationReceipt(
        mutation: "error: no such ability", mutationExit: 1, probe: "", probeExit: 1),
      action: .hdc(.stopAbility(ability)), context: context)
    guard case .verified(let summary) = outcome else {
      return XCTFail("an absent process is a stopped process, got \(outcome)")
    }
    XCTAssertEqual(summary["stopped"], "com.example.demo")
  }

  /// Only unreadable output is ambiguous. Empty output is absence and a pid
  /// list is presence — the exit status decides nothing, because `hdc shell`
  /// reports the client's status and the device window measured exit 0 for
  /// every `pidof` shape including "not found".
  func testOnlyUnreadableStopProbeOutputStaysUnknown() throws {
    let ability = try HDCAbilityReference(
      bundle: try HDCBundleReference(bundleName: "com.example.demo"),
      abilityName: "EntryAbility")
    for (probe, exit) in [("error 404\n", Int32(0)), ("pid 3421\n", Int32(0))] {
      let outcome = try hdc.verify(
        receipt: mutationReceipt(
          mutation: "", mutationExit: 0, probe: probe, probeExit: exit),
        action: .hdc(.stopAbility(ability)), context: context)
      guard case .unknown = outcome else {
        return XCTFail("probe \(probe.debugDescription)/\(exit) gave \(outcome)")
      }
    }
  }

  /// The exact shape the real device returns after a successful stop —
  /// exit 0 with no output. The first implementation demanded exit 1 here,
  /// which `hdc shell` never produces, so every real stop went `.unknown`
  /// and blocked the target's automatic-E1 lineage (2026-07-31 window,
  /// `job-5e666e27…`).
  func testStopProbeMatchesTheDeviceShapeForAStoppedProcess() throws {
    let ability = try HDCAbilityReference(
      bundle: try HDCBundleReference(bundleName: "com.example.demo"),
      abilityName: "EntryAbility")
    let outcome = try hdc.verify(
      receipt: mutationReceipt(mutation: "", mutationExit: 0, probe: "", probeExit: 0),
      action: .hdc(.stopAbility(ability)), context: context)
    guard case .verified(let summary) = outcome else {
      return XCTFail("exit 0 with no pid is a stopped process, got \(outcome)")
    }
    XCTAssertEqual(summary["stopped"], "com.example.demo")

    // And the running shape the same device returns, through the same probe.
    let running = try hdc.verify(
      receipt: mutationReceipt(mutation: "", mutationExit: 0, probe: "443\n", probeExit: 0),
      action: .hdc(.stopAbility(ability)), context: context)
    guard case .failed(let code, _) = running else {
      return XCTFail("a live pid must fail the stop, got \(running)")
    }
    XCTAssertEqual(code, "stopIneffective")
  }

  /// `bm uninstall` answers `uninstall missing installed bundle` on a clean
  /// exit when the bundle was never there. The dump decides instead.
  func testCleanUninstallWithASurvivingPackageCannotVerify() throws {
    let bundle = try HDCBundleReference(bundleName: "com.example.demo")
    let outcome = try hdc.verify(
      receipt: mutationReceipt(
        mutation: "uninstall missing installed bundle", mutationExit: 0,
        probe: "bundleName: com.example.demo\n", probeExit: 0),
      action: .hdc(.uninstallPackage(bundle)), context: context)
    guard case .failed(let code, _) = outcome else {
      return XCTFail("a surviving package must fail the uninstall, got \(outcome)")
    }
    XCTAssertEqual(code, "uninstallIneffective")
  }

  func testUninstallVerifiesOnlyWhenTheDumpNoLongerNamesTheBundle() throws {
    let bundle = try HDCBundleReference(bundleName: "com.example.demo")
    guard
      case .verified = try hdc.verify(
        receipt: mutationReceipt(
          mutation: "uninstall bundle successfully", mutationExit: 0,
          probe: "", probeExit: 0),
        action: .hdc(.uninstallPackage(bundle)), context: context)
    else {
      return XCTFail("an absent bundle is an uninstalled bundle")
    }
    // A neighbouring bundle name must not read as this one surviving.
    guard
      case .verified = try hdc.verify(
        receipt: mutationReceipt(
          mutation: "", mutationExit: 0,
          probe: "bundleName: com.example.demo.helper\n", probeExit: 0),
        action: .hdc(.uninstallPackage(bundle)), context: context)
    else {
      return XCTFail("a longer neighbouring bundle name is not this bundle")
    }
    guard
      case .unknown = try hdc.verify(
        receipt: mutationReceipt(
          mutation: "", mutationExit: 0, probe: "", probeExit: 1),
        action: .hdc(.uninstallPackage(bundle)), context: context)
    else {
      return XCTFail("an unreadable dump is not proof of removal")
    }
  }

  /// Neither verdict may be reached from a bare single-process receipt: a
  /// mutation with no readback leg has produced no evidence at all.
  func testStopAndUninstallWithoutTheirReadbackLegStayUnknown() throws {
    let bundle = try HDCBundleReference(bundleName: "com.example.demo")
    let ability = try HDCAbilityReference(bundle: bundle, abilityName: "EntryAbility")
    let bare = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data(), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.01)
    for action in [
      TypedProviderAction.hdc(.stopAbility(ability)),
      TypedProviderAction.hdc(.uninstallPackage(bundle)),
    ] {
      guard case .unknown = try hdc.verify(receipt: bare, action: action, context: context)
      else {
        return XCTFail("\(action) must not verify without its readback")
      }
    }
  }

  func testEveryDeviceScopedHDCPlanUsesDescriptorBoundTarget() throws {
    let artifactID = "ART-0123456789abcdef0123456789abcdef"
    let artifact = ProviderResolvedInputArtifact(
      artifactID: artifactID,
      fileURL: URL(filePath: "/private/tmp/input.hap"),
      sha256: String(repeating: "c", count: 64),
      byteCount: 128)
    let boundContext = ProviderExecutionContext(
      jobID: "job-1", stepID: "device-step", targetID: "TGT-1",
      bindingRevision: 1, connectKey: "150100424a544e4600",
      expectedIdentitySHA256: String(repeating: "b", count: 64),
      toolVersion: "3.2.0f", toolSHA256: String(repeating: "a", count: 64),
      nowUTC: "2026-07-29T00:00:00Z", resolvedInputArtifact: artifact)
    let missingBinding = ProviderExecutionContext(
      jobID: "job-1", stepID: "device-step", targetID: "TGT-1",
      bindingRevision: 1, nowUTC: "2026-07-29T00:00:00Z",
      resolvedInputArtifact: artifact)
    let ownedPath = try hdc.mintOwnedRemotePath(jobID: "job-1", stepID: "device-step")
    let ownedArtifact = HDCOwnedRemoteArtifact(
      path: ownedPath, expectedSHA256: nil, maximumBytes: 1024)
    let staged = try hdc.mintStagedArtifact(
      jobID: "job-1", stepID: "send-hap",
      artifactLeaseID: "lease-v1:job-input:\(artifactID)",
      expectedSHA256: artifact.sha256)
    let bundle = try HDCBundleReference(bundleName: "com.example.demo")
    let ability = try HDCAbilityReference(bundle: bundle, abilityName: "EntryAbility")
    let applicationLiveness = try HDCApplicationLivenessRequest(
      bundle: bundle, abilityName: "EntryAbility",
      expectedDeployedArtifactDigest: String(repeating: "d", count: 64))
    let port = try HDCPortForwardSpec(localPort: 2345, remotePort: 3456)
    let actions: [TypedProviderAction] = [
      .hdc(.queryProperty(.productModel)),
      .hdc(.observeStorage(try HDCStoragePreflightRequest(requiredBytes: 1024))),
      .hdc(.captureHilog(try HDCHilogCaptureRequest(durationSeconds: 1))),
      // windowList is the only scope with a published honest lowering
      // (CHG-2026-053); componentTree's fail-closed path is pinned in
      // DeviceProviderArgvContractTests.
      .hdc(.captureUIDump(try HDCUIDumpRequest(scope: .windowList))),
      .hdc(
        .captureTrace(
          try HDCTraceCaptureRequest(durationSeconds: 1, categories: ["ohos"]),
          into: ownedPath)),
      .hdc(.receiveOwnedArtifact(ownedArtifact)),
      .hdc(.cleanupOwnedRemotePath(ownedPath)),
      .hdc(.sendArtifactToStaging(staged)),
      .hdc(.installPackage(staged, bundle: bundle)),
      .hdc(.queryPackageReadback(bundle)),
      .hdc(.startAbility(ability)),
      .hdc(.verifyProcessState(bundle)),
      .hdc(.observeApplicationLiveness(applicationLiveness)),
      .hdc(.stopAbility(ability)),
      .hdc(.uninstallPackage(bundle)),
      .hdc(.createPortForward(port)),
      .hdc(.removePortForward(port)),
      .hdc(
        .injectPointerInput(
          try HDCPointerInputSpec(
            gesture: .tap, x: 1, y: 2, displayWidth: 1280, displayHeight: 2832))),
      .hdc(.readPackagePresence(bundle)),
      .hdc(.readProcessPresence(bundle)),
      .hdc(.readOwnedPathPresence(ownedPath)),
      .hdc(.readPortForwardPresence(port)),
    ]

    for action in actions {
      let plan = try hdc.lower(action: action, context: boundContext)
      // A readback-carrying action lowers to a sequence; every invocation in
      // it reaches the device, so every one of them must be target-bound.
      let invocations: [[String]]
      switch plan.kind {
      case .process(_, let argv, _):
        invocations = [argv]
      case .processSequence(_, let sequence):
        invocations = sequence.map(\.arguments)
      case .hostManaged, .hostWorkspace:
        return XCTFail("\(action) must lower to a process plan")
      }
      for argv in invocations {
        XCTAssertEqual(
          Array(argv.prefix(2)), ["-t", "150100424a544e4600"],
          "\(action) must not depend on HDC's default device")
      }
      XCTAssertThrowsError(
        try hdc.lower(action: action, context: missingBinding),
        "\(action) must fail before process launch when no descriptor-bound connect key exists")
    }
  }

  func testExactTargetConfirmationRejectsZeroMultipleAndUnknownRows() throws {
    func receipt(_ rows: String) -> ProviderProcessReceipt {
      ProviderProcessReceipt(
        exitStatus: 0, stdout: Data(rows.utf8), stderr: Data(),
        stdoutTruncated: false, durationSeconds: 0.1)
    }
    let action = TypedProviderAction.hdc(.observeDevice(connectKey: "resolved-by-binding"))
    guard
      case .verified(let summary) = try hdc.verify(
        receipt: receipt("150100424a544e4600\t\tUSB\tConnected\tlocalhost\n"),
        action: action, context: context)
    else {
      return XCTFail("the one exact registered target row must verify")
    }
    XCTAssertEqual(summary["transport"], "usb")
    XCTAssertEqual(
      summary["deviceIdentitySHA256"],
      "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1")
    XCTAssertNil(summary["connectKeys"], "runtime target confirmation must not expose raw keys")

    guard
      case .failed(let zeroCode, _) = try hdc.verify(
        receipt: receipt("different\t\tUSB\tConnected\tlocalhost\n"),
        action: action, context: context)
    else { return XCTFail("zero exact matches must fail") }
    XCTAssertEqual(zeroCode, "targetConfirmationMismatch")

    let duplicate =
      "150100424a544e4600\t\tUSB\tConnected\tlocalhost\n"
      + "150100424a544e4600\t\tUSB\tConnected\tlocalhost\n"
    guard
      case .failed(let duplicateCode, _) = try hdc.verify(
        receipt: receipt(duplicate), action: action, context: context)
    else { return XCTFail("multiple exact matches must fail") }
    XCTAssertEqual(duplicateCode, "targetConfirmationMismatch")

    guard
      case .unknown = try hdc.verify(
        receipt: receipt("150100424a544e4600\t\tBLUETOOTH\tConnected\tlocalhost\n"),
        action: action, context: context)
    else { return XCTFail("an unregistered transport row must fail closed") }
  }

  func testHDCIdentityIsDerivedFromTheConnectKeyNotTheCampaignIdentity() throws {
    // The facts port and confirm-evidence-target must share one derivation:
    // the connect key. After a Loader-mode flash the target store's
    // `stablePhysicalIdentitySHA256` advances to the Loader-mode (campaign)
    // identity while the connect key stays normal-mode — publishing that
    // campaign identity on the HDC facts made every device-bound operation
    // fail `targetIdentityMismatch` from binding revision 2 onward
    // (GJ-1 re-run, 2026-08-05).
    XCTAssertEqual(
      HDCObservationProviderAdapter.stableIdentitySHA256(
        connectKey: "150100424A544E4600"),
      "83405c84ff74eab0b5652d35a03b094891b08e27d9d24164f57f95e1a4937ea1",
      "derivation is case-insensitive over the connect key")
    // The production DAYU200 anchor: the adopted target ID prefix is this
    // exact derivation of its normal-mode connect key.
    XCTAssertTrue(
      HDCObservationProviderAdapter.stableIdentitySHA256(
        connectKey: "150100424a544434520325874bbf4900"
      ).hasPrefix("958780b2ffb7"))

    func receipt(_ rows: String) -> ProviderProcessReceipt {
      ProviderProcessReceipt(
        exitStatus: 0, stdout: Data(rows.utf8), stderr: Data(),
        stdoutTruncated: false, durationSeconds: 0.1)
    }
    let action = TypedProviderAction.hdc(.observeDevice(connectKey: "resolved-by-binding"))
    let campaignIdentityContext = ProviderExecutionContext(
      jobID: "job-1", stepID: "step-1", targetID: "TGT-1", bindingRevision: 1,
      connectKey: "150100424a544e4600",
      expectedIdentitySHA256: String(repeating: "a", count: 64),
      toolVersion: "3.2.0f", toolSHA256: String(repeating: "a", count: 64),
      nowUTC: "2026-07-29T00:00:00Z")
    guard
      case .failed(let code, _) = try hdc.verify(
        receipt: receipt("150100424a544e4600\t\tUSB\tConnected\tlocalhost\n"),
        action: action, context: campaignIdentityContext)
    else {
      return XCTFail("an expected identity that is not the connect-key derivation must fail")
    }
    XCTAssertEqual(code, "targetIdentityMismatch")
  }

  // MARK: - Pointer input (TASK-IDC-002)

  private func pointerReceipt(_ stdout: String, exit: Int32 = 0) -> ProviderProcessReceipt {
    ProviderProcessReceipt(
      exitStatus: exit, stdout: Data(stdout.utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.3)
  }

  func testPointerInputArgvIsTargetBoundAndPositional() throws {
    let tap = try HDCPointerInputSpec(
      gesture: .tap, x: 640, y: 1500, displayWidth: 1280, displayHeight: 2832)
    let long = try HDCPointerInputSpec(
      gesture: .longPress, x: 12, y: 0, displayWidth: 1280, displayHeight: 2832,
      displayID: 2)
    // The caller's real 500 ms press-to-release time reaches the device
    // command unchanged: nothing is converted into a velocity and back.
    let swipe = try HDCPointerInputSpec(
      gesture: .swipe, x: 100, y: 200, displayWidth: 1280, displayHeight: 2832,
      toX: 100, toY: 1200, durationMs: 500)
    let cases: [(HDCPointerInputSpec, [String])] = [
      (tap, ["shell", "uinput", "-T", "-c", "640", "1500"]),
      (
        long,
        // The display selector precedes the device option, and a long press is
        // press, hold, release at the same point.
        ["shell", "uinput", "-D", "2", "-T", "-d", "12", "0", "-i", "800", "-u", "12", "0"]
      ),
      (swipe, ["shell", "uinput", "-T", "-m", "100", "200", "100", "1200", "500"]),
    ]
    for (spec, expectedTail) in cases {
      let plan = try hdc.lower(action: .hdc(.injectPointerInput(spec)), context: context)
      guard case .process(_, let argv, let timeout) = plan.kind else {
        return XCTFail("\(spec.gesture) must lower to one process invocation")
      }
      XCTAssertEqual(argv, ["-t", "150100424a544e4600"] + expectedTail)
      XCTAssertEqual(timeout, 30)
    }
  }

  func testALongPressUsesTheCallersOwnHoldWhenItReportedOne() throws {
    let reported = try HDCPointerInputSpec(
      gesture: .longPress, x: 5, y: 6, displayWidth: 1280, displayHeight: 2832,
      durationMs: 1_500)
    XCTAssertEqual(reported.loweredHoldMs, 1_500)
    let plan = try hdc.lower(action: .hdc(.injectPointerInput(reported)), context: context)
    guard case .process(_, let argv, _) = plan.kind else {
      return XCTFail("a long press must lower to one process invocation")
    }
    XCTAssertEqual(
      argv,
      [
        "-t", "150100424a544e4600", "shell", "uinput", "-T", "-d", "5", "6", "-i",
        "1500", "-u", "5", "6",
      ])
  }

  func testPointerInputVerdictComesFromTheInjectorsAcknowledgement() throws {
    let tap = TypedProviderAction.hdc(
      .injectPointerInput(
        try HDCPointerInputSpec(
          gesture: .tap, x: 640, y: 1500, displayWidth: 1280, displayHeight: 2832)))
    // Verbatim device output (OpenHarmony-7.0.0.39, 2026-08-25). The closing
    // line is printed on every accepted run, so it carries no verdict.
    let acceptedTap =
      "   click coordinate: (640, 1500)\nclick interval time: 100ms\n"
      + "If the command does not work as expected, check whether the specified "
      + "coordinates exceed the screen boundary\n"
    guard
      case .verified(let summary) = try hdc.verify(
        receipt: pointerReceipt(acceptedTap), action: tap, context: context)
    else { return XCTFail("an acknowledged tap must verify") }
    XCTAssertEqual(summary["gesture"], "tap")
    XCTAssertEqual(
      summary["frame"], "1280x2832",
      "the frame the gesture was bounded against belongs in the evidence")

    // `hdc shell` reports its own success, not the remote command's: it
    // returns 0 even for a command that exits 42. A verdict that trusted the
    // exit status would call this rejection a success.
    guard
      case .failed(let code, let detail) = try hdc.verify(
        receipt: pointerReceipt("parameter error, unable to run\n", exit: 0),
        action: tap, context: context)
    else {
      return XCTFail("a rejection must fail even though hdc reports exit 0")
    }
    XCTAssertEqual(code, "pointerInputRejected")
    XCTAssertTrue(detail.contains("parameter error"))

    // Silence, or an acknowledgement for some other gesture, leaves the
    // outcome unknown rather than assumed either way.
    guard
      case .unknown = try hdc.verify(
        receipt: pointerReceipt(""), action: tap, context: context)
    else { return XCTFail("an unacknowledged gesture must stay unknown") }
    guard
      case .unknown = try hdc.verify(
        receipt: pointerReceipt("startX:100, startY:200, endX:100, endY:1200\n"),
        action: tap, context: context)
    else {
      return XCTFail("another gesture's acknowledgement must not verify this one")
    }

    let long = TypedProviderAction.hdc(
      .injectPointerInput(
        try HDCPointerInputSpec(
          gesture: .longPress, x: 12, y: 700, displayWidth: 1280, displayHeight: 2832)))
    guard
      case .unknown = try hdc.verify(
        receipt: pointerReceipt("touch down 12 700\n"), action: long, context: context)
    else {
      return XCTFail("a press with no release acknowledged is not a completed long press")
    }
    guard
      case .verified(let longSummary) = try hdc.verify(
        receipt: pointerReceipt("touch down 12 700\ntouch up 12 700\n"),
        action: long, context: context)
    else { return XCTFail("press and release together must verify") }
    XCTAssertEqual(
      longSummary["loweredHoldMs"], "800",
      "a caller that reported no hold time gets the runtime's bounded default")

    let swipe = TypedProviderAction.hdc(
      .injectPointerInput(
        try HDCPointerInputSpec(
          gesture: .swipe, x: 100, y: 200, displayWidth: 1280, displayHeight: 2832,
          toX: 100, toY: 1200, durationMs: 500)))
    guard
      case .verified(let swipeSummary) = try hdc.verify(
        receipt: pointerReceipt(
          "startX:100, startY:200, endX:100, endY:1200\nfingerCount:1\n"
            + "keepTimeMs:0\nsmoothTimeMs:500\n"),
        action: swipe, context: context)
    else { return XCTFail("an acknowledged swipe must verify") }
    XCTAssertEqual(
      swipeSummary["loweredHoldMs"], "500",
      "the caller's real hold time must reach the device unchanged")
  }

  func testPointerInputSpecHoldsClosedBounds() {
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .tap, x: -1, y: 0, displayWidth: 1280, displayHeight: 2832))
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .swipe, x: 0, y: 0, displayWidth: 1280, displayHeight: 2832,
        toX: 10, toY: 10),
      "a swipe without its real hold duration must be rejected")
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .tap, x: 0, y: 0, displayWidth: 1280, displayHeight: 2832,
        durationMs: 300),
      "a tap carrying a hold time must be rejected, not silently ignored")
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .swipe, x: 0, y: 0, displayWidth: 1280, displayHeight: 2832,
        toX: 10, toY: 10, durationMs: 79))
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .tap, x: 0, y: 0, displayWidth: 1280, displayHeight: 2832,
        displayID: 65))
    XCTAssertThrowsError(
      try HDCPointerInputSpec(
        gesture: .tap, x: 1300, y: 10, displayWidth: 1280, displayHeight: 2832),
      "the frame bound is the only guard once uinput injects unchecked")
  }

  /// Publishing an operation in the catalog does not make it runnable: the
  /// provider answers availability separately, and a reference missing from
  /// that answer is reported `operation_not_supported` at describe time and
  /// refused at submit. The gap is invisible to every other test here —
  /// lowering, verdict and persistence all pass while the operation cannot be
  /// run at all — so the two lists are compared directly. Found exactly that
  /// way on a real device, 2026-08-25.
  func testEveryHDCCatalogOperationAnswersAvailability() throws {
    let hdcOperations = RuntimeOperationCatalog.operations
      .filter { $0.provider == .hdc }
      .map(\.reference)
    XCTAssertFalse(hdcOperations.isEmpty)
    for reference in hdcOperations {
      let descriptor = try XCTUnwrap(RuntimeOperationCatalog.descriptor(reference: reference))
      guard case .available = hdc.runtimeAvailability(for: descriptor) else {
        return XCTFail(
          "\(reference) is published for the hdc provider but the provider does not "
            + "report it available, so it can never be submitted")
      }
    }
  }

  func testPointerGestureIsTheOperationIdentityNotAnInput() throws {
    let tapDescriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "input.tap@1"))
    let swipeDescriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "input.swipe@1"))
    let longDescriptor = try XCTUnwrap(
      RuntimeOperationCatalog.descriptor(reference: "input.long-press@1"))
    let inject = try XCTUnwrap(
      tapDescriptor.steps.first(where: { $0.kind == .injectPointerInput }))

    let tapAction = try hdc.action(
      for: inject, operation: tapDescriptor,
      inputs: [
        "x": .integer(640), "y": .integer(1500),
        "displayWidth": .integer(1280), "displayHeight": .integer(2832),
      ], context: context)
    guard case .hdc(.injectPointerInput(let tapSpec)) = tapAction else {
      return XCTFail("input.tap@1 must map to a pointer-input action")
    }
    XCTAssertEqual(tapSpec.gesture, .tap)

    let longAction = try hdc.action(
      for: inject, operation: longDescriptor,
      inputs: [
        "x": .integer(1), "y": .integer(2),
        "displayWidth": .integer(1280), "displayHeight": .integer(2832),
      ], context: context)
    guard case .hdc(.injectPointerInput(let longSpec)) = longAction else {
      return XCTFail("input.long-press@1 must map to a pointer-input action")
    }
    XCTAssertEqual(longSpec.gesture, .longPress)

    let swipeAction = try hdc.action(
      for: inject, operation: swipeDescriptor,
      inputs: [
        "fromX": .integer(100), "fromY": .integer(200),
        "toX": .integer(100), "toY": .integer(1200), "durationMs": .integer(500),
        "displayWidth": .integer(1280), "displayHeight": .integer(2832),
      ], context: context)
    guard case .hdc(.injectPointerInput(let swipeSpec)) = swipeAction else {
      return XCTFail("input.swipe@1 must map to a pointer-input action")
    }
    XCTAssertEqual(swipeSpec.gesture, .swipe)
    XCTAssertEqual(swipeSpec.durationMs, 500)

    XCTAssertThrowsError(
      try hdc.action(
        for: inject, operation: tapDescriptor,
        inputs: [
          "x": .integer(1), "displayWidth": .integer(1280),
          "displayHeight": .integer(2832),
        ], context: context),
      "a missing coordinate must fail before any device dispatch")
  }

  func testPointerInputSurvivesExactActionPersistence() throws {
    let actions: [TypedProviderAction] = [
      .hdc(
        .injectPointerInput(
          try HDCPointerInputSpec(
            gesture: .tap, x: 640, y: 1500, displayWidth: 1280, displayHeight: 2832))),
      .hdc(
        .injectPointerInput(
          try HDCPointerInputSpec(
            gesture: .longPress, x: 12, y: 0, displayWidth: 1280, displayHeight: 2832,
            displayID: 2))),
      .hdc(
        .injectPointerInput(
          try HDCPointerInputSpec(
            gesture: .swipe, x: 100, y: 200, displayWidth: 1280, displayHeight: 2832,
            toX: 100, toY: 1200, durationMs: 500))),
    ]
    for action in actions {
      XCTAssertEqual(
        try PersistedTypedProviderAction(action).materialize(), action,
        "\(action) did not survive exact-action persistence")
    }
  }

  func testQueryPropertyRejectsNonZeroExitAndZeroExitErrorProse() throws {
    let action: TypedProviderAction = .hdc(.queryProperty(.productName))
    let valid = ProviderProcessReceipt(
      exitStatus: 0, stdout: Data("DAYU200\n".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.01)
    guard case .verified(let facts) = try hdc.verify(receipt: valid, action: action, context: context)
    else {
      return XCTFail("expected clean property readback to verify")
    }
    XCTAssertEqual(facts["value"], "DAYU200")

    let missingExit = ProviderProcessReceipt(
      exitStatus: nil, stdout: Data("DAYU200\n".utf8), stderr: Data(),
      stdoutTruncated: false, durationSeconds: 0.01)
    guard case .unknown = try hdc.verify(receipt: missingExit, action: action, context: context)
    else {
      return XCTFail("missing exit status must stay unknown")
    }

    for (exit, stdout, stderr, expectedCode) in [
      (Int32(1), "DAYU200\n", "", "propertyExitStatus"),
      (0, "Get parameter \"const.product.name\" fail! errNum is:106!\n", "", "propertyReadFailed"),
      (0, "[Fail] Offline\n", "", "propertyReadFailed"),
      (0, "DAYU200\n", "[Fail] Unauthorized device\n", "propertyReadFailed"),
    ] {
      let receipt = ProviderProcessReceipt(
        exitStatus: exit, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8),
        stdoutTruncated: false, durationSeconds: 0.01)
      guard case .failed(let code, _) = try hdc.verify(receipt: receipt, action: action, context: context)
      else {
        return XCTFail("expected \(expectedCode) for exit=\(exit) stdout=\(stdout) stderr=\(stderr)")
      }
      XCTAssertEqual(code, expectedCode)
    }
  }
}

final class HDCCompatibilityProfileTests: XCTestCase {
  private let profile = HDCCompatibilityProfile.openHarmony320Family

  func testWhitespaceAndDiagnosticNoiseDoNotChangeParsing() {
    let clean = Data("Ver: 3.2.0f\n".utf8)
    let noisy = Data("[I] server starting\n\n   Ver: 3.2.0f   \n[W] something benign\n".utf8)
    let parsedClean = HDCObservationSemanticParser.parseClientVersion(
      stdout: clean, profile: profile, truncated: false)
    let parsedNoisy = HDCObservationSemanticParser.parseClientVersion(
      stdout: noisy, profile: profile, truncated: false)
    XCTAssertEqual(parsedClean, parsedNoisy)
    XCTAssertEqual(parsedClean, .parsed(HDCParsedClientVersion(version: "3.2.0f")))
  }

  func testVersionProbesKeepDiagnosticFilteringAndLFBoundaries() {
    let client = "Ver: 3.2.0f\n"
    let server = "Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n"
    for noise in ["[I] starting\r\n", "  [W] warning\r", "[D] trace\u{0085}",
      "* daemon starting\u{2028}", "Connect server failed\r\n"]
    {
      XCTAssertEqual(
        HDCObservationSemanticParser.parseClientVersion(
          stdout: Data(noise.utf8), profile: profile, truncated: false), .empty)
      XCTAssertEqual(
        HDCObservationSemanticParser.parseServerCheck(
          stdout: Data(noise.utf8), profile: profile, truncated: false), .empty)
      // Two LF characters leave a separate meaningful line even after bare CR.
      XCTAssertEqual(
        HDCObservationSemanticParser.parseClientVersion(
          stdout: Data((noise + "\n\n" + client).utf8), profile: profile, truncated: false),
        .parsed(HDCParsedClientVersion(version: "3.2.0f")))
      XCTAssertEqual(
        HDCObservationSemanticParser.parseServerCheck(
          stdout: Data((noise + "\n\n" + server).utf8), profile: profile, truncated: false),
        .parsed(HDCParsedServerCheck(clientVersion: "3.2.0f", serverVersion: "3.2.0f")))
    }
    for (output, isServer) in [("Ver: 3.2.0f\r\n", false),
      ("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\r\n", true)]
    {
      if isServer {
        XCTAssertEqual(
          HDCObservationSemanticParser.parseServerCheck(
            stdout: Data(output.utf8), profile: profile, truncated: false),
          .unsupportedVersion("3.2.0f\r\n"))
      } else {
        XCTAssertEqual(
          HDCObservationSemanticParser.parseClientVersion(
            stdout: Data(output.utf8), profile: profile, truncated: false),
          .unsupportedVersion("3.2.0f\r\n"))
      }
    }
  }

  func testBothRegisteredVersionsParse() {
    for version in ["3.2.0d", "3.2.0f"] {
      let outcome = HDCObservationSemanticParser.parseClientVersion(
        stdout: Data("Ver: \(version)\n".utf8), profile: profile, truncated: false)
      XCTAssertEqual(outcome, .parsed(HDCParsedClientVersion(version: version)))
    }
  }

  func testExplicitOutcomesForDegenerateInputs() {
    XCTAssertEqual(
      HDCObservationSemanticParser.parseClientVersion(
        stdout: Data("Ver: 1.0.0a\n".utf8), profile: profile, truncated: false),
      .unsupportedVersion("1.0.0a"))
    XCTAssertEqual(
      HDCObservationSemanticParser.parseClientVersion(
        stdout: Data(), profile: profile, truncated: false),
      .empty)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseClientVersion(
        stdout: Data("Ver: 3.2.0f\n".utf8), profile: profile, truncated: true),
      .truncated)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseClientVersion(
        stdout: Data([0xFF, 0xFE, 0x00]), profile: profile, truncated: false),
      .invalidEncoding)
    if case .malformed = HDCObservationSemanticParser.parseClientVersion(
      stdout: Data("Ver: 3.2.0f\nVer: 3.2.0d\n".utf8), profile: profile, truncated: false)
    {
    } else {
      XCTFail("two Ver: lines must be malformed")
    }
  }

  /// Regression for the first device window: `hdc checkserver` answers
  /// `Client version:Ver: X, server version:Ver: Y`, which the `-v` parser
  /// read as zero "Ver:" lines and turned into outcomeUnknown on real
  /// hardware. These are the exact shapes the fixture and the device emit.
  func testServerCheckParsing() {
    let healthy = HDCObservationSemanticParser.parseServerCheck(
      stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n".utf8),
      profile: profile, truncated: false)
    XCTAssertEqual(
      healthy,
      .parsed(HDCParsedServerCheck(clientVersion: "3.2.0f", serverVersion: "3.2.0f")))
    if case .parsed(let check) = healthy { XCTAssertTrue(check.versionsAgree) }

    // Both registered versions, and the disagreement the probe exists for.
    let mismatch = HDCObservationSemanticParser.parseServerCheck(
      stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 3.2.0d\n".utf8),
      profile: profile, truncated: false)
    guard case .parsed(let mismatched) = mismatch else {
      return XCTFail("a version disagreement still parses, then fails semantically")
    }
    XCTAssertFalse(mismatched.versionsAgree)

    // An unregistered version on either side is unsupported, not a pass.
    XCTAssertEqual(
      HDCObservationSemanticParser.parseServerCheck(
        stdout: Data("Client version:Ver: 3.2.0f, server version:Ver: 9.9.9z\n".utf8),
        profile: profile, truncated: false),
      .unsupportedVersion("9.9.9z"))

    // Degenerate shapes stay explicit.
    XCTAssertEqual(
      HDCObservationSemanticParser.parseServerCheck(
        stdout: Data(), profile: profile, truncated: false),
      .empty)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseServerCheck(
        stdout: Data("Ver: 3.2.0f\n".utf8), profile: profile, truncated: false),
      .malformed(reason: "no client/server version line in checkserver output"))
    if case .malformed(let reason) = HDCObservationSemanticParser.parseServerCheck(
      stdout: Data("[Fail] Offline after transfer\n".utf8), profile: profile, truncated: false)
    {
      XCTAssertTrue(reason.contains("Offline"), "a device-side failure must be legible: \(reason)")
    } else {
      XCTFail("a [Fail] line must surface as a named malformed outcome")
    }
  }

  func testTargetListParsing() {
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: Data("[Empty]\n".utf8), profile: profile, toolVersion: "3.2.0f",
        truncated: false),
      .parsed(HDCParsedTargetList(targets: [])))
    let listed = HDCObservationSemanticParser.parseTargetList(
      stdout: Data("150100424a544e4600\t\tUSB\tConnected\tlocalhost\n".utf8), profile: profile,
      toolVersion: "3.2.0f", truncated: false)
    guard case .parsed(let list) = listed, list.targets.count == 1 else {
      return XCTFail("one target line must parse, got \(listed)")
    }
    XCTAssertEqual(list.targets[0].state, "Connected")
    XCTAssertEqual(list.targets[0].transport, "usb")
    if case .malformed = HDCObservationSemanticParser.parseTargetList(
      stdout: Data("150100424a544e4600\tConnected\n".utf8), profile: profile,
      toolVersion: "3.2.0f", truncated: false)
    {
    } else {
      XCTFail("the legacy two-column guess must no longer parse")
    }
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: Data("[Empty]\n".utf8), profile: profile, toolVersion: "9.9.9z",
        truncated: false),
      .unsupportedVersion("9.9.9z"))
  }

  func testVerboseSDKLoopbackRowsPreserveTransportStateAndOrder() throws {
    let key = "127.0.0.1:55555"
    for version in ["3.2.0d", "3.2.0f"] {
      for state in ["Connected", "Offline", "Unauthorized"] {
        let text = "usb-device\t\tUSB\tConnected\tlocalhost\r\n"
          + "\(key)\t\tTCP\t\(state)\tlocalhost\thdc\n"
        XCTAssertEqual(
          HDCObservationSemanticParser.parseTargetList(
            stdout: Data(text.utf8), profile: profile, toolVersion: version, truncated: false),
          .parsed(HDCParsedTargetList(targets: [
            .init(connectKey: "usb-device", transport: "usb", state: "Connected"),
            .init(connectKey: key, transport: "tcp", state: state),
          ])))
      }
    }
  }

  func testVerboseSDKLoopbackDoesNotWidenOtherFamilies() throws {
    let valid = "127.0.0.1:55555\t\tTCP\tConnected\tlocalhost\thdc"
    for value in [
      "192.0.2.1:55555", "127.0.0.1:0", "127.0.0.1:65536", "127.0.0.1:01",
      "localhost:55555", "127.0.0.1:+1", "127.0.0.1:abc",
    ] {
      _ = try targetFailure(valid.replacingOccurrences(of: "127.0.0.1:55555", with: value))
    }
    for (old, new) in [
      ("TCP", "USB"), ("TCP", "UART"), ("Connected", "ConnectedX"),
      ("localhost", "remote"), ("\t\t", "\tx\t"), ("hdc", "other"), ("hdc", "hdc\tmore"),
    ] {
      _ = try targetFailure(valid.replacingOccurrences(of: old, with: new))
    }
    XCTAssertEqual(HDCObservationSemanticParser.parseTargetList(
      stdout: Data(valid.utf8), profile: profile, toolVersion: "3.2.0g", truncated: false),
      .unsupportedVersion("3.2.0g"))
    XCTAssertEqual(HDCObservationSemanticParser.parseTargetList(
      stdout: Data(valid.utf8), profile: profile, toolVersion: "3.2.0f", truncated: true), .truncated)
  }

  func testTargetListConsumesRegisteredCRLFMarkerAndOrdinaryRows() throws {
    let probes = try XCTUnwrap(Bundle.module.url(forResource: "Probes", withExtension: nil))
    let vectors = probes.appending(path: "DeviceObservation/1.0.0/vectors")
    let marker = try Data(contentsOf: vectors.appending(path: "empty-marker.bin"))
    XCTAssertEqual(Array(marker), Array("[Empty]".utf8) + [0x0D, 0x0A])
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: marker, profile: profile, toolVersion: "3.2.0f", truncated: false),
      .parsed(HDCParsedTargetList(targets: [])))

    // OpenHarmony 7.0-Release OpenAtom macOS hdc 3.2.0f (CHG-2026-090) emits
    // the exact 13-byte verbose empty sentinel `[Empty]\r\thdc\n`.
    let openAtomEmpty = Data("[Empty]\r\thdc\n".utf8)
    XCTAssertEqual(openAtomEmpty.count, 13)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: openAtomEmpty, profile: profile, toolVersion: "3.2.0f", truncated: false),
      .parsed(HDCParsedTargetList(targets: [])))
    if case .malformed = HDCObservationSemanticParser.parseTargetList(
      stdout: Data("[Empty]\r\thdc\nextra\n".utf8), profile: profile, toolVersion: "3.2.0f",
      truncated: false)
    {
    } else {
      XCTFail("trailing bytes after OpenAtom verbose empty sentinel must stay malformed")
    }

    let connected = HDCParsedTargetLine(
      connectKey: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1", transport: "usb", state: "Connected")
    for name in ["single-connected.bin", "rows-crlf.bin"] {
      XCTAssertEqual(
        HDCObservationSemanticParser.parseTargetList(
          stdout: try Data(contentsOf: vectors.appending(path: name)),
          profile: profile, toolVersion: "3.2.0f", truncated: false),
        .parsed(HDCParsedTargetList(targets: [connected])), name)
    }

    // Mixed terminators and multiple CRLF rows share the same physical-line
    // parser as the marker; accepting only its exact byte string is insufficient.
    let mixed = "[I] ignored\r\n\nfirst\t\tUSB\tConnected\tlocalhost\r\n"
      + "second\t\tUSB\tOffline\tlocalhost\nthird\t\tUSB\tConnected\tlocalhost\r\n"
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: Data(mixed.utf8), profile: profile, toolVersion: "3.2.0f", truncated: false),
      .parsed(HDCParsedTargetList(targets: [
        .init(connectKey: "first", transport: "usb", state: "Connected"),
        .init(connectKey: "second", transport: "usb", state: "Offline"),
        .init(connectKey: "third", transport: "usb", state: "Connected"),
      ])))
  }

  func testTargetListRejectsLiteralEscapesAndResidualCarriageReturns() throws {
    for output in [
      #"[Empty]\r\n"#, "[Empty]\r", "[Empty]\r\r\n", "[Empty]\u{0085}",
      "[Empty]\r\nkey\t\tUSB\tConnected\tlocalhost\n",
      "key\t\tUSB\tConnected\tlocalhost\r\r\n",
      "[I] malformed\r\n[Empty]\r\n[W] residual\r",
      "[Empty]\r\n[W] residual\u{0085}", "[Empty]\r\n\u{2028}",
    ] {
      _ = try targetFailure(output)
    }
    let literal = try targetFailure(#"[Empty]\r\n"#)
    XCTAssertTrue(literal.contains(#"preview "[Empty]\\r\\n""#), literal)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: Data(), profile: profile, toolVersion: "3.2.0f", truncated: false),
      .empty, "zero-byte stdout must not become a verified zero-candidate list")
  }

  func testTargetFailureNamesThePhysicalLineAndEscapesItsRejectedBytes() throws {
    let reason = try targetFailure("[I] ignored\n\nkey\tConnected\r\n")
    XCTAssertEqual(
      reason,
      #"target output line 3: target line is not the registered 5-column family; saw 2 columns; preview "key\tConnected\r\n""#)
    XCTAssertTrue(reason.utf8.allSatisfy { (0x20...0x7E).contains($0) })

    let mixed = try targetFailure("[I] ignored\r\n\nvalid\t\tUSB\tConnected\tlocalhost\r\nbad\tConnected\n")
    XCTAssertEqual(
      mixed,
      #"target output line 4: target line is not the registered 5-column family; saw 2 columns; preview "bad\tConnected\n""#,
      "a valid CRLF row must not hide or renumber the following malformed row")

    let hostile = try targetFailure("key\t\u{1B}[2J\u{00}\u{7F}\u{202E}é\"\\\n")
    for escaped in [#"\t"#, #"\x1B"#, #"\x00"#, #"\x7F"#, #"\xE2\x80\xAE"#,
      #"\xC3\xA9"#, #"\""#, #"\\"#]
    {
      XCTAssertTrue(hostile.contains(escaped), "missing escaped bytes \(escaped): \(hostile)")
    }
    XCTAssertTrue(hostile.utf8.allSatisfy { (0x20...0x7E).contains($0) })
  }

  func testEveryMalformedTargetBranchHasABoundedPreview() throws {
    let longState = String(repeating: "\u{1B}", count: 10_000)
    for (row, expectedCause) in [
      ("key\tnonempty\tUSB\tConnected\tlocalhost", "registered 5-column family"),
      ("key\t\tUSB\tConnected\tunexpected-host", "registered 5-column family"),
      (String(repeating: "a", count: 129) + "\t\tUSB\tConnected\tlocalhost", "connect key length"),
      ("key\t\tunknown-transport\tConnected\tlocalhost", "unregistered target transport"),
      ("key\t\tUSB\t" + longState + "\tlocalhost", "unregistered target state"),
    ] {
      let output = row + "\n"
      let reason = try targetFailure(output)
      XCTAssertTrue(reason.contains(expectedCause), reason)
      XCTAssertTrue(reason.contains("saw 5 columns"), reason)
      XCTAssertLessThanOrEqual(reason.utf8.count, 1_536)
      XCTAssertTrue(reason.utf8.allSatisfy { (0x20...0x7E).contains($0) })
      if row.utf8.count > 256 {
        XCTAssertTrue(reason.contains("preview truncated to 256 of \(output.utf8.count) bytes"))
        XCTAssertFalse(reason.contains(longState))
      }
    }
  }

  func testTargetPreviewOmitsApparentSecretsBeforeTheyEnterDurableReasons() throws {
    for row in ["password=fixture-secret-value", "authorization: Bearer fixture-token-value",
      "access_token=fixture-access-value", "client_secret=fixture-client-value",
      #"{"access_token":"fixture-json-value"}"#, "clientSecret: fixture-camel-value",
      "AWS_SECRET_ACCESS_KEY=fixture-value", "SecretAccessKey: fixture-value",
      "API_KEY_ID=fixture-value", "refreshTokenMetadata: fixture-value",
      "-----BEGIN PRIVATE KEY-----"]
    {
      let reason = try targetFailure(row)
      XCTAssertTrue(reason.contains("<sensitive text omitted>"))
      XCTAssertFalse(reason.contains(row))
    }
  }

  func testTargetDiagnosticsDoNotChangeEncodingBudgetOrVersionRefusals() {
    let invalid = Data([0xFF, 0xFE, 0x00])
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: invalid, profile: profile, toolVersion: "3.2.0f", truncated: false),
      .invalidEncoding)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: invalid, profile: profile, toolVersion: "3.2.0f", truncated: true),
      .truncated)
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: invalid, profile: profile, toolVersion: "unregistered", truncated: false),
      .unsupportedVersion("unregistered"))
    XCTAssertEqual(
      HDCObservationSemanticParser.parseTargetList(
        stdout: Data("[W] ignored\n\n".utf8), profile: profile, toolVersion: "3.2.0f", truncated: false),
      .empty)
  }

  private func targetFailure(_ output: String) throws -> String {
    let outcome = HDCObservationSemanticParser.parseTargetList(
      stdout: Data(output.utf8), profile: profile, toolVersion: "3.2.0f", truncated: false)
    guard case .malformed(let reason) = outcome else {
      XCTFail("malformed target output must stay rejected: \(outcome)")
      throw BootstrapError.observationFailed("fixture was accepted")
    }
    return reason
  }

}
