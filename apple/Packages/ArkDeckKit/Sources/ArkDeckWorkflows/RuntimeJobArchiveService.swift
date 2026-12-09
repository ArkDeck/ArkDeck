// Durable user archive decision for interrupted Jobs.
//
// A user archive is a durable abandonment decision, never recovery authority.
// Quiescent host/read-only Jobs can release their resources. An expired,
// unknown DAYU200 Flash can only archive with every risk and resource hold
// retained. This owner holds no transport or capability-store reference.

import ArkDeckCore
import ArkDeckRuntime
import ArkDeckStorage
import Foundation

package struct RuntimeJobArchiveError: Error, Equatable, Sendable {
  package let code: String
  package let message: String

  package init(code: String, message: String) {
    self.code = code
    self.message = message
  }

  static func invalidParams(_ message: String) -> Self {
    Self(code: "invalidParams", message: message)
  }

  static func rejected(_ message: String) -> Self {
    Self(code: "rejected", message: message)
  }

  static func internalError() -> Self {
    Self(
      code: "internalError",
      message: "the Runtime could not durably complete the archive decision")
  }
}

package enum RuntimeJobArchiveService {
  private static let fourHoursSeconds: TimeInterval = 4 * 60 * 60

  /// No child can remain from these synchronous, fully journaled steps once
  /// their outcomes are confirmed. Do not widen this list for detached work,
  /// build/signing processes, or a remote process starter without a new proof.
  private static let closedSteps: Set<String> = [
    "probeTool",
    "probeHostTool",
    "probeDevice",
    "probeHDCServer",
    "assertIdentity",
    "preflightStorage",
    "preflightDeviceStorage",
    "verifyArtifact",
    "verifyLocalHash",
    "receiveFile",
    "postprocessArtifact",
    "runDeterministicAnalyzer",
    "inspectWorkspaceSource",
    "readWorkspaceSourceRange",
    "finalizeSession",
  ]

  private static let quiescentOperations: Set<String> = [
    "observe.device@1",
    "capture.diagnostics@1",
    "analyzer.extract-crash-signature@1",
    "analyzer.summarize-hilog@1",
    "analyzer.summarize-trace@1",
    "analyzer.analyze-trace@1",
  ]

  /// Archival uses the exact recovery clock anchor and never rewrites it.
  /// Expiry permits only a retained-risk terminal audit, not another epoch.
  package static func expiredForRetainedArchive(
    record: RuntimeJobRecord,
    at nowUTC: String
  ) -> Bool {
    let observedText = record.finishedAtUTC ?? record.createdAtUTC
    guard let observed = ISO8601Timestamps.parse(observedText),
      let now = ISO8601Timestamps.parse(nowUTC),
      let created = ISO8601Timestamps.parse(record.createdAtUTC)
    else { return false }
    return created <= observed && now.timeIntervalSince(observed) >= fourHoursSeconds
  }

  package static func retainsRisk(record: RuntimeJobRecord, replay: JournalReplay) -> Bool {
    ArkForgeFlashOperation.containsDurableRecordReference(record.operationReference)
      && record.actualEffect == "destructive"
      && record.outcomeUnknown
      && !replay.requiredAbandonmentHazards.isEmpty
  }

  package static func retainedHazards(record: RuntimeJobRecord, replay: JournalReplay) -> [String] {
    guard retainsRisk(record: record, replay: replay) else { return [] }
    var hazards = Set(replay.requiredAbandonmentHazards)
    hazards.insert("runtimeCapabilityLineageRetained")
    hazards.insert("managedHostProcessStateUnknown")
    if (record.outstandingResidueCount ?? 0) > 0 {
      hazards.insert("cleanupResiduesRetained")
    }
    return hazards.sorted()
  }

  private static func processClosed(_ step: [String: JSONValue]) -> Bool {
    guard case .string(let kind)? = step["kind"] else { return false }
    if closedSteps.contains(kind) { return true }
    guard case .object(let arguments)? = step["arguments"],
      case .string(let actionID)? = arguments["actionId"]
    else { return false }
    if kind == "captureRemoteStdout" {
      return actionID == "windowInventory" || actionID == "boundedHilog"
    }
    if kind == "runApprovedRemoteRead" {
      return actionID == "deviceModel" || actionID == "firmwareBuild"
    }
    return false
  }

  /// Shared by the live decision and restart completion. A missing fact is a
  /// blocker; absence of a writer lock alone is never process-lifetime proof.
  package static func proofBlockers(
    record: RuntimeJobRecord,
    replay: JournalReplay,
    at nowUTC: String
  ) -> [String] {
    var blockers: [String] = []
    if replay.hasTornTail {
      blockers.append("journalNeedsRecovery")
    }
    if retainsRisk(record: record, replay: replay) {
      if !expiredForRetainedArchive(record: record, at: nowUTC) {
        blockers.append("retainedArchiveRequiresExpiredRecoveryBudget")
      }
      if !RuntimeSessionManifestComposer.retainedArchiveLineageValid(
        record: record, events: replay.events)
      {
        blockers.append("retainedArchiveLineageUnavailable")
      }
      if replay.events.contains(where: { event in
        if event.kind == .compensationIntent { return true }
        guard event.kind == .stepIntent,
          case .object(let step)? = event.payload["step"]
        else { return false }
        guard case .array(let items)? = step["compensationDescriptors"] else { return true }
        return !items.isEmpty
      }) {
        blockers.append("compensationArchiveProofUnavailable")
      }
      return blockers
    }
    if !quiescentOperations.contains(record.operationReference) {
      blockers.append("managedProcessOrCompensationProofUnavailable")
    }
    if record.actualEffect != "hostOnly" && record.actualEffect != "readOnly" {
      blockers.append("mutationArchiveProofUnavailable")
    }
    if let evidence = record.admissionEvidence,
      evidence.kind == .runtimeCapability || evidence.runtimeCapabilityCorrelation != nil
    {
      blockers.append("capabilityLineageMustRemainHeld")
    }
    if record.outcomeUnknown
      || !replay.outstandingIntents.isEmpty
      || !replay.unknownOutcomes.isEmpty
      || replay.lastReconcileOutcomeCertainty == .outcomeUnknown
      || replay.requiresUnknownFinalizedOutcome
    {
      blockers.append("outcomeNotConfirmed")
    }
    if (record.outstandingResidueCount ?? 0) != 0 || !replay.requiredAbandonmentHazards.isEmpty {
      blockers.append("unresolvedHazardsMustRemainHeld")
    }
    if replay.events.contains(where: { event in
      if event.kind == .compensationIntent { return true }
      guard event.kind == .stepIntent,
        case .object(let step)? = event.payload["step"]
      else { return false }
      guard case .string(let effect)? = step["effect"],
        effect == "hostOnly" || effect == "readOnly",
        processClosed(step),
        case .array(let items)? = step["compensationDescriptors"],
        items.isEmpty
      else { return true }
      return false
    }) {
      blockers.append("managedProcessOrCompensationProofUnavailable")
    }
    return blockers
  }

  private static func archiveIntent(in replay: JournalReplay) -> JournalEvent? {
    if let pending = replay.pendingAbandonment {
      return replay.events.first { $0.eventID == pending.intentEventID }
    }
    guard
      let outcome = replay.events.last(where: { event in
        guard event.kind == .abandonOutcome,
          case .string(let result)? = event.payload["result"],
          case .bool(let release)? = event.payload["releaseAuthorized"]
        else { return false }
        return (result == "archivedInterrupted" && release)
          || (result == "archivedWithHazards" && !release)
      }),
      case .string(let intentID)? = outcome.payload["correlatesToAbandonIntentEventId"]
    else { return nil }
    return replay.events.first { $0.kind == .abandonIntent && $0.eventID == intentID }
  }

  private static func validIntent(
    _ intent: JournalEvent, record: RuntimeJobRecord, replay: JournalReplay
  ) -> Bool {
    guard intent.kind == .abandonIntent,
      case .string(let confirmationID)? = intent.payload["userConfirmationId"],
      !confirmationID.isEmpty,
      case .string(let certainty)? = intent.payload["outcomeCertainty"],
      case .string(let processState)? = intent.payload["managedProcessState"],
      case .array(let hazards)? = intent.payload["deviceHazards"]
    else { return false }
    if retainsRisk(record: record, replay: replay) {
      return certainty == "outcomeUnknown"
        && processState == "unknown"
        && hazards == retainedHazards(record: record, replay: replay).map(JSONValue.string)
    }
    return certainty == "confirmed" && processState == "notRunning" && hazards.isEmpty
  }

  /// This historical decision preserves capability lineage. Startup may finish
  /// its journal projection without recording a new capability use or outcome.
  package static func retainsCapabilityLineage(
    record: RuntimeJobRecord,
    replay: JournalReplay,
    at nowUTC: String
  ) -> Bool {
    retainsRisk(record: record, replay: replay)
      && (replay.pendingAbandonment != nil || replay.retainedRiskArchive)
      && proofBlockers(record: record, replay: replay, at: nowUTC).isEmpty
      && archiveIntent(in: replay).map({ validIntent($0, record: record, replay: replay) }) == true
  }

  private static func freshEventID() -> String {
    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    return "archive-\(hex)"
  }

  /// Completes only the existing user decision, with no provider calls. A
  /// failed append leaves the durable prefix and its resource hold in place.
  /// Restart invokes this before its normal reconcile/park projection.
  package static func completePending(
    record: inout RuntimeJobRecord,
    journal: FileDurableJournal,
    journalURL: URL,
    at nowUTC: String
  ) throws -> Bool {
    var replay = try DurableJournalRecovery.inspect(url: journalURL)
    if replay.pendingAbandonment == nil && !replay.resourceReleaseAuthorized
      && !replay.retainedRiskArchive
    {
      return false
    }
    guard proofBlockers(record: record, replay: replay, at: nowUTC).isEmpty,
      let intent = archiveIntent(in: replay),
      validIntent(intent, record: record, replay: replay)
    else {
      throw RuntimeJobArchiveError.rejected(
        "the durable archive decision lacks its required safety proof")
    }
    let retained = retainsRisk(record: record, replay: replay)
    for _ in 0..<3 {
      guard let pending = replay.pendingAbandonment else { break }
      let sequence = (replay.lastDurableSequence ?? -1) + 1
      let event: JournalEvent
      switch pending.phase {
      case .intentDurable:
        event = try JournalEvent.stateTransition(
          eventID: freshEventID(), sequence: sequence,
          sessionID: record.sessionID, jobID: record.jobID, timestamp: nowUTC,
          from: .waitingForRecovery, to: .userAbandonRequested,
          reason: retained
            ? "user requested terminal archive with all risks and holds retained"
            : "user requested archive of a confirmed quiescent Job",
          triggerEventID: pending.intentEventID)
      case .requested:
        event = try JournalEvent.abandonOutcome(
          eventID: freshEventID(), sequence: sequence,
          sessionID: record.sessionID, jobID: record.jobID, timestamp: nowUTC,
          correlatesToAbandonIntentEventID: pending.intentEventID,
          result: retained ? "archivedWithHazards" : "archivedInterrupted",
          releaseAuthorized: !retained,
          unresolvedHazards: retained ? pending.deviceHazards : [])
      case .outcomeDurable:
        let authorizesTerminal =
          pending.releaseAuthorized == true
          || (retained && pending.retainedRisk && pending.releaseAuthorized == false)
        guard authorizesTerminal, let outcomeEventID = pending.outcomeEventID else {
          throw RuntimeJobArchiveError.rejected(
            "the durable archive outcome does not authorize release")
        }
        event = try JournalEvent.stateTransition(
          eventID: freshEventID(), sequence: sequence,
          sessionID: record.sessionID, jobID: record.jobID, timestamp: nowUTC,
          from: .userAbandonRequested, to: .interrupted,
          reason: retained
            ? "durable archive closes the task; all device risks and resource holds remain"
            : "durable archive outcome authorizes resource release",
          triggerEventID: outcomeEventID)
      }
      do {
        try journal.appendAndSynchronize(event)
      } catch {
        throw RuntimeJobArchiveError.internalError()
      }
      replay = try DurableJournalRecovery.inspect(url: journalURL)
    }
    guard replay.currentState == .interrupted,
      replay.resourceReleaseAuthorized || (retained && replay.retainedRiskArchive)
    else {
      throw RuntimeJobArchiveError.rejected("the archive decision is not durably terminal")
    }
    record.state = JobState.interrupted.rawValue
    // The original finished/created timestamp anchors the shared recovery
    // budget. Archival must not move that clock, even if it was absent.
    if !retained && record.finishedAtUTC == nil {
      record.finishedAtUTC = nowUTC
    }
    let message =
      retained
      ? "archived with risks retained: original unknown, budget, capability lineage and all resource holds unchanged"
      : "archived: user decision; no recovery or device cleanup performed"
    if record.timeline.last != message {
      record.timeline.append(message)
    }
    return true
  }

  struct Snapshot {
    let record: RuntimeJobRecord
    let replay: JournalReplay
    let hash: String
    let blockers: [String]
    let confirmationID: String?
  }

  static func validatedText(
    _ params: [String: JSONValue], key: String
  ) throws -> String {
    guard case .string(let value)? = params[key],
      !value.isEmpty, value.utf8.count <= 128,
      !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else {
      throw RuntimeJobArchiveError.invalidParams("\(key) must be a bounded nonempty string")
    }
    return value
  }

  static func makeSnapshot(
    record: RuntimeJobRecord,
    recordBytes: Data,
    journalBytes: Data,
    holdsResident: Bool,
    sessionPublisherAvailable: Bool,
    at nowUTC: String
  ) throws -> Snapshot {
    let replay: JournalReplay
    do {
      replay = try DurableJournalRecovery.inspect(data: journalBytes)
    } catch {
      throw RuntimeJobArchiveError.internalError()
    }
    var blockers = proofBlockers(record: record, replay: replay, at: nowUTC)
    if !sessionPublisherAvailable {
      blockers.append("sessionPublicationUnavailable")
    }
    if holdsResident {
      blockers.append("jobHeldByActiveRuntime")
    }
    do {
      var validator = StrictJSONDuplicateValidator(data: recordBytes)
      try validator.validate()
      let durable = try JSONDecoder().decode(RuntimeJobRecord.self, from: recordBytes)
      if durable != record {
        blockers.append("recordProjectionNotDurable")
      }
    } catch {
      throw RuntimeJobArchiveError.internalError()
    }
    let intent = archiveIntent(in: replay)
    let continuing =
      intent.map({ validIntent($0, record: record, replay: replay) }) == true
      && (replay.pendingAbandonment != nil
        || (replay.currentState == .interrupted
          && (replay.resourceReleaseAuthorized || replay.retainedRiskArchive)))
    if !continuing
      && (record.state != JobState.waitingForRecovery.rawValue
        || replay.currentState != .waitingForRecovery
        || replay.finalized)
    {
      blockers.append("jobNotWaitingForRecovery")
    }
    if let intent, !validIntent(intent, record: record, replay: replay) {
      blockers.append("archiveDecisionNotProven")
    }
    let confirmationID: String?
    if let intent, case .string(let id)? = intent.payload["userConfirmationId"] {
      confirmationID = id
    } else {
      confirmationID = nil
    }
    let reviewDocument: JSONValue = .object([
      "version": .integer(1),
      "recordSha256": .string(SHA256Hex.string(of: recordBytes)),
      "journalSha256": .string(SHA256Hex.string(of: journalBytes)),
      "blockers": .array(blockers.map(JSONValue.string)),
      "sessionPublisherAvailable": .bool(sessionPublisherAvailable),
    ])
    let hashData: Data
    do {
      hashData = try CanonicalJSONEncoders.canonical().encode(reviewDocument)
    } catch {
      throw RuntimeJobArchiveError.internalError()
    }
    return Snapshot(
      record: record,
      replay: replay,
      hash: SHA256Hex.string(of: hashData),
      blockers: blockers,
      confirmationID: confirmationID)
  }

  static func previewJSON(from snapshot: Snapshot) -> JSONValue {
    let mode: String
    if !snapshot.blockers.isEmpty {
      mode = "unavailable"
    } else if snapshot.replay.pendingAbandonment != nil {
      mode = "finishAudit"
    } else if snapshot.replay.resourceReleaseAuthorized || snapshot.replay.retainedRiskArchive {
      mode = "finishPublication"
    } else if retainsRisk(record: snapshot.record, replay: snapshot.replay) {
      mode = "archiveWithHazards"
    } else {
      mode = "archive"
    }
    return .object([
      "jobId": .string(snapshot.record.jobID),
      "operation": .string(snapshot.record.operationReference),
      "state": .string(snapshot.record.state),
      "targetId": .string(snapshot.record.request.target.targetID),
      "outcomeUnknown": .bool(snapshot.record.outcomeUnknown),
      "reviewSha256": .string(snapshot.hash),
      "canArchive": .bool(snapshot.blockers.isEmpty),
      "mode": .string(mode),
      "blockers": .array(snapshot.blockers.map(JSONValue.string)),
      "retainedHazards": .array(
        retainedHazards(record: snapshot.record, replay: snapshot.replay).map(JSONValue.string)),
      "resourceReleaseAuthorized": .bool(snapshot.replay.resourceReleaseAuthorized),
      "userConfirmationId": snapshot.confirmationID.map(JSONValue.string) ?? .null,
      "sessionId": .string(snapshot.record.sessionID),
      "lastConfirmedStepId": snapshot.replay.lastConfirmedStepID.map(JSONValue.string) ?? .null,
    ])
  }

  static func archiveIntentEvent(
    record: RuntimeJobRecord,
    replay: JournalReplay,
    confirmationID: String,
    at nowUTC: String
  ) throws -> JournalEvent {
    let sequence = (replay.lastDurableSequence ?? -1) + 1
    let retained = retainsRisk(record: record, replay: replay)
    return try JournalEvent.abandonIntent(
      eventID: freshEventID(),
      sequence: sequence,
      sessionID: record.sessionID,
      jobID: record.jobID,
      timestamp: nowUTC,
      userConfirmationID: confirmationID,
      lastConfirmedStep: replay.lastConfirmedStepID,
      outcomeCertainty: retained ? .outcomeUnknown : .confirmed,
      managedProcessState: retained ? "unknown" : "notRunning",
      deviceHazards: retained ? retainedHazards(record: record, replay: replay) : [])
  }

  static func archiveResultJSON(
    record: RuntimeJobRecord,
    replay: JournalReplay,
    publication: RuntimeSessionPublicationRecord,
    confirmationID: String
  ) -> JSONValue {
    .object([
      "jobId": .string(record.jobID),
      "state": .string("interrupted"),
      "outcomeUnknown": .bool(record.outcomeUnknown),
      "retainedHazards": .array(
        retainedHazards(record: record, replay: replay).map(JSONValue.string)),
      "resourceReleaseAuthorized": .bool(replay.resourceReleaseAuthorized),
      "sessionId": .string(record.sessionID),
      "sessionPublished": .bool(publication.phase == .catalogPublished),
      "publication": .object([
        "phase": .string(publication.phase.rawValue),
        "failureCode": publication.failure.map { .string($0.code) } ?? .null,
        "manifestSha256": publication.receipt.map { .string($0.manifestSHA256) } ?? .null,
      ]),
      "userConfirmationId": .string(confirmationID),
    ])
  }
}
