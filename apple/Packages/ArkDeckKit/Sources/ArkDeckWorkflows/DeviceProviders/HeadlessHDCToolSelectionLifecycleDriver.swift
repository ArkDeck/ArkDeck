import ArkDeckCore
import ArkDeckOpenHarmony
import ArkDeckProcess
import Foundation

package struct HeadlessHDCToolSelectionLifecycleDriver:
  RuntimeToolSelectionLifecycleDriving
{
  private let oldExecutable: ResolvedExecutable
  private let endpoint: HDCServerEndpointSelection
  private let engine: RuntimeJobEngine
  private let supervisor: HDCServerSupervisor
  private let auditRouter: RuntimeHDCControlLifecycleAuditRouter
  private let expectConfirmedLifecycleExit: @Sendable () -> Void
  private let registry: any RuntimeToolSelectionRegistryControlling
  private let requestDaemonRecomposition: @Sendable () -> Void

  package init(
    oldExecutable: ResolvedExecutable,
    endpoint: HDCServerEndpointSelection,
    engine: RuntimeJobEngine,
    supervisor: HDCServerSupervisor,
    auditRouter: RuntimeHDCControlLifecycleAuditRouter,
    expectConfirmedLifecycleExit: @escaping @Sendable () -> Void,
    registry: any RuntimeToolSelectionRegistryControlling,
    requestDaemonRecomposition: @escaping @Sendable () -> Void
  ) {
    self.oldExecutable = oldExecutable
    self.endpoint = endpoint
    self.engine = engine
    self.supervisor = supervisor
    self.auditRouter = auditRouter
    self.expectConfirmedLifecycleExit = expectConfirmedLifecycleExit
    self.registry = registry
    self.requestDaemonRecomposition = requestDaemonRecomposition
  }

  package func acquireFinalInterlock() async throws -> any HDCControlLifecycleInterlock {
    RuntimeHDCLifecycleInterlockOwner(
      engine: engine, lease: try await engine.acquireHDCLifecycleInterlock())
  }

  package func noteLaunchWindowEntered() { expectConfirmedLifecycleExit() }

  package func restartWithSelectedTool(
    approved: RuntimeToolSelectionControlActionRecord,
    reading: RuntimeToolSelectionImpactReading,
    audit: RuntimeToolSelectionLifecycleAuditStore
  ) async throws {
    let newExecutable = try registry.prepare(
      actionID: approved.actionID, newToolRef: approved.intent.newToolRef,
      expectedActiveGeneration: approved.intent.expectedActiveGeneration)
    do {
      let expected = try expectedSnapshot(approved: approved, reading: reading)
      try await dispatch(
        expected: expected, newExecutable: newExecutable, audit: audit)
      requestDaemonRecomposition()
    } catch {
      if audit.launchWindowWasEntered() {
        // The accepted executor entered its launch window. The next daemon
        // must read back/publish or retain pending; replay is forbidden.
        requestDaemonRecomposition()
      } else {
        _ = try? registry.failPending(
          actionID: approved.actionID,
          reasonCode: "tool.lifecycleFailedBeforeLaunch")
      }
      throw error
    }
  }

  private func dispatch(
    expected: HDCServerImpactSnapshot,
    newExecutable: ResolvedExecutable,
    audit: RuntimeToolSelectionLifecycleAuditStore
  ) async throws {
    let binding = try auditRouter.bind(audit)
    defer { try? auditRouter.unbind(binding) }
    switch try await HeadlessHDCLifecycleDispatcher.dispatchRestart(
      expected: expected,
      endpoint: endpoint,
      observeExecutable: oldExecutable,
      dispatchExecutable: newExecutable,
      supervisor: supervisor,
      auditRouter: auditRouter,
      driftMessages: .init(
        participants: "final HDC participant inventory contains current Jobs",
        observed: "managed HDC differs from the approved old tool and generation",
        preview: "accepted HDC lifecycle scope differs from the tool-selection preview"))
    {
    case .completed: return
    case .blocked(let block):
      if try audit.record().state == "outcomeUnknown" { return }
      throw HDCControlValue.failure(
        "admissionDenied",
        "selected HDC lifecycle dispatch was blocked: \(String(describing: block))")
    }
  }

  private func expectedSnapshot(
    approved: RuntimeToolSelectionControlActionRecord,
    reading: RuntimeToolSelectionImpactReading
  ) throws -> HDCServerImpactSnapshot {
    guard let preview = approved.preview, preview.impact == reading.impact,
      approved.value["observationRelations"] == .array(reading.observationRelations),
      reading.impact.hdc.criticalGateIsClear,
      reading.blockerReasonCode == nil
    else {
      throw HDCControlValue.failure(
        "factsDrifted", "tool-selection impact cannot reproduce the accepted HDC scope")
    }
    return try HeadlessHDCLifecycleDispatcher.impactSnapshot(
      from: reading.impact.hdc.value,
      endpoint: endpoint.endpoint,
      expectedEndpointRef: "hdc-endpoint:"
        + SHA256Hex.string(of: Data(endpoint.endpoint.rawValue.utf8)),
      expectedGeneration: nil,
      requireNonEmptyStrings: false,
      driftMessage: "tool-selection impact cannot reproduce the accepted HDC scope")
  }
}
