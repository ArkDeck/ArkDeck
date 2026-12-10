import ArkDeckCore
import Foundation

extension RuntimeToolSelectionControlActionRecord: RuntimeControlActionStorable {
  package var actionRequestID: String { intent.actionRequestID }

  private static func audit(_ record: Self) -> [JSONValue] {
    guard case .array(let values)? = record.value["selectionAudit"] else { return [] }
    return values
  }

  package func preservesDomainImmutability(from previous: Self) -> Bool {
    let oldAudit = Self.audit(previous)
    let newAudit = Self.audit(self)
    return (previous.preview == nil || previous.preview == preview)
      && (previous.preview == nil || previous.value["observationRelations"] == value["observationRelations"])
      && (interactionReceipt == nil || previous.interactionChallenge == interactionChallenge)
      && (previous.interactionReceipt == nil || previous.interactionReceipt == interactionReceipt)
      && newAudit.starts(with: oldAudit)
      && newAudit.count <= oldAudit.count + 1
  }

  package static func permitsTransition(from: String, to: String) -> Bool {
    switch from {
    case "observing": ["previewReady", "blocked", "expired", "previewDrifted"].contains(to)
    case "previewReady": ["awaitingImpactApproval", "expired", "previewDrifted"].contains(to)
    case "awaitingImpactApproval": ["awaitingImpactApproval", "approvalRecorded", "expired", "previewDrifted"].contains(to)
    case "approvalRecorded": ["approvalRecorded", "dispatchPrepared", "expired", "previewDrifted"].contains(to)
    case "dispatchPrepared": ["dispatchPrepared", "outcomeUnknown", "failed"].contains(to)
    case "outcomeUnknown": ["outcomeUnknown", "succeeded", "failed"].contains(to)
    case "blocked": ["expired", "previewDrifted"].contains(to)
    default: false
    }
  }
}

package typealias RuntimeToolSelectionControlActionStore =
  RuntimeControlActionDirectoryStore<RuntimeToolSelectionControlActionRecord>
