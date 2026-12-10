import ArkDeckCore
import ArkDeckOpenHarmony
import ArkDeckStorage
import Foundation

/// Durable adapter from one tool-selection owner into the accepted HDC
/// Supervisor/executor audit contract. The actual executable and argv are
/// captured by the identity-bound executor; neither is caller input.
package final class RuntimeToolSelectionLifecycleAuditStore:
  HDCServerLifecycleAuditStore, HDCServerLifecycleDispatchAuthorizing,
  @unchecked Sendable
{
  private let store: RuntimeToolSelectionControlActionStore
  private let actionID: String
  private let now: @Sendable () -> Date
  private let finalImpactValidator: @Sendable () async throws -> Bool
  private let onLaunchWindowEntered: @Sendable () -> Void
  private let mutationLock = NSLock()
  private let signalLock = NSLock()
  private var enteredLaunchWindow = false

  package init(
    store: RuntimeToolSelectionControlActionStore, actionID: String,
    now: @escaping @Sendable () -> Date,
    finalImpactValidator: @escaping @Sendable () async throws -> Bool,
    onLaunchWindowEntered: @escaping @Sendable () -> Void
  ) {
    self.store = store
    self.actionID = actionID
    self.now = now
    self.finalImpactValidator = finalImpactValidator
    self.onLaunchWindowEntered = onLaunchWindowEntered
  }

  package func append(_ event: HDCServerLifecycleAuditEvent) async throws {
    let material = RuntimeHDCControlLifecycleAuditStore.auditEventMaterial(event)
    try append(kind: material.kind, auditID: material.auditID, payload: material.payload)
  }

  package nonisolated func appendTerminalReconciliation(
    _ reconciliation: HDCServerLifecycleReconciliation
  ) throws {
    try append(
      kind: "reconciliation", auditID: reconciliation.auditID,
      payload: RuntimeHDCControlLifecycleAuditStore.reconciliationPayload(reconciliation))
  }

  package func consumeDispatchAuthorization(
    of step: HDCServerLifecycleStep,
    actualCommand: HDCServerLifecycleActualCommand
  ) async throws -> Bool {
    guard try await finalImpactValidator(),
      step.action == .restartConfirmedGeneration,
      actualCommand.stepID == step.id, actualCommand.auditID == step.auditID,
      actualCommand.endpoint == step.endpoint,
      actualCommand.arguments == ["-s", step.endpoint.rawValue, "kill", "-r"],
      let record = try store.load(actionID: actionID),
      Self.lastAudit(record, kind: "intent")?.payload
        == RuntimeHDCControlLifecycleAuditStore.intent(step),
      !Self.hasAudit(record, kinds: ["actualCommand", "launchWindowEntered"])
    else { return false }
    try append(
      kind: "actualCommand", auditID: step.auditID,
      payload: RuntimeHDCControlLifecycleAuditStore.actualCommandPayload(
        step: step, actualCommand: actualCommand))
    return true
  }

  package func recordLaunchWindowEntry(
    of step: HDCServerLifecycleStep,
    actualCommand: HDCServerLifecycleActualCommand,
    executableIdentity: HDCServerLifecycleExecutableIdentityReceipt
  ) async throws -> Bool {
    guard actualCommand.stepID == step.id, actualCommand.auditID == step.auditID,
      actualCommand.endpoint == step.endpoint,
      executableIdentity.authorizedPath == actualCommand.executable.path,
      executableIdentity.inodeLaunchPath
        == "/.vol/\(executableIdentity.device)/\(executableIdentity.inode)",
      executableIdentity.fileSize >= 0, HDCControlValue.digest(executableIdentity.sha256),
      let record = try store.load(actionID: actionID), let preview = record.preview,
      preview.impact.newTool.value["executableSHA256"] == .string(executableIdentity.sha256),
      let actual = Self.lastAudit(record, kind: "actualCommand"),
      actual.payload["stepId"] == .string(step.id.uuidString.lowercased()),
      actual.payload["executable"] == .string(actualCommand.executable.path),
      actual.payload["argv"] == .array(actualCommand.arguments.map(JSONValue.string)),
      !Self.hasAudit(record, kinds: ["launchWindowEntered"])
    else { return false }
    try append(
      kind: "launchWindowEntered", auditID: step.auditID,
      payload: RuntimeHDCControlLifecycleAuditStore.launchWindowPayload(
        step: step, actualCommand: actualCommand, executableIdentity: executableIdentity))
    signalLock.withLock { enteredLaunchWindow = true }
    onLaunchWindowEntered()
    return true
  }

  package func launchWindowWasEntered() -> Bool {
    signalLock.withLock { enteredLaunchWindow }
  }

  package func record() throws -> RuntimeToolSelectionControlActionRecord {
    guard let record = try store.load(actionID: actionID) else {
      throw HDCControlValue.failure("recordUnreadable", "tool-selection control action disappeared")
    }
    return record
  }

  package func markSelectionPrepared() throws -> RuntimeToolSelectionControlActionRecord {
    mutationLock.lock()
    defer { mutationLock.unlock() }
    let current = try record()
    let next = try current.prepared(now: now())
    try store.replace(next, expectedGeneration: current.generation)
    return next
  }

  package func markFailedBeforeLaunch(
    reasonCode: String
  ) throws -> RuntimeToolSelectionControlActionRecord {
    mutationLock.lock()
    defer { mutationLock.unlock() }
    let current = try record()
    let next = try current.failedBeforeLaunch(reasonCode: reasonCode, now: now())
    try store.replace(next, expectedGeneration: current.generation)
    return next
  }

  private nonisolated func append(
    kind: String, auditID: UUID, payload: [String: JSONValue]
  ) throws {
    mutationLock.lock()
    defer { mutationLock.unlock() }
    let current = try record()
    let next = try current.appendingLifecycleAudit(
      kind: kind, auditID: auditID, payload: payload, now: now())
    try store.replace(next, expectedGeneration: current.generation)
  }

  private struct AuditRow {
    let kind: String
    let payload: [String: JSONValue]
  }

  private static func audit(_ record: RuntimeToolSelectionControlActionRecord) -> [AuditRow] {
    guard case .array(let rows)? = record.value["selectionAudit"] else { return [] }
    return rows.compactMap { row in
      guard case .object(let fields) = row,
        case .string(let kind)? = fields["kind"],
        case .object(let payload)? = fields["payload"]
      else { return nil }
      return AuditRow(kind: kind, payload: payload)
    }
  }

  private static func lastAudit(
    _ record: RuntimeToolSelectionControlActionRecord, kind: String
  ) -> AuditRow? {
    audit(record).last(where: { $0.kind == kind })
  }

  private static func hasAudit(
    _ record: RuntimeToolSelectionControlActionRecord, kinds: Set<String>
  ) -> Bool {
    audit(record).contains { kinds.contains($0.kind) }
  }
}
