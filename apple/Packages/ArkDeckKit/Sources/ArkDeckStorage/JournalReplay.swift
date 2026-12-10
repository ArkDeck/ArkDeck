import ArkDeckCore
import Darwin
import Foundation

public struct OutstandingJournalIntent: Equatable, Sendable {
  public let eventID: String
  public let stepID: String
  public let attempt: Int
  public let effect: WorkflowEffect
  public let bindingRevision: Int?
}

public struct UnknownJournalOutcome: Equatable, Sendable {
  public let eventID: String
  public let correlatedIntentEventID: String
  public let stepID: String
  public let attempt: Int
  public let effect: WorkflowEffect
  public let isCompensation: Bool
}

/// The same linkage checks guard both a new append and a cold replay. A
/// compensation is executable only because its successful source declared
/// these exact bytes before that source was dispatched.
private struct JournalCompensationValidationState {
  private var sources: [String: JournalEvent] = [:]
  private var descriptorSources: [String: String] = [:]
  private var intents: [String: JournalEvent] = [:]
  private var succeededSourceIntents: Set<String> = []
  private var attemptedDescriptors: Set<String> = []

  func validate(
    _ event: JournalEvent, state: JobState?, executionMode: String?,
    hasOutstandingIntents: Bool
  ) throws {
    switch event.kind {
    case .stepIntent:
      // `JournalEventValidator` has already decoded and validated `payload["step"]`
      // as a valid `WorkflowStep`; inspect the validated JSON object directly to
      // avoid decoding the entire step a second time on every replay event.
      guard case .object(let stepObj)? = event.payload["step"] else { return }
      if state == .finalizing,
        stepObj.string("kind") != WorkflowStepKind.finalizeSession.rawValue
      {
        throw DurableFileError.sequenceViolation(
          "finalizing rejects ordinary Workflow dispatch other than finalizeSession")
      }
      if let stepID = stepObj.string("id"),
        case .array(let descriptors)? = stepObj["compensationDescriptors"],
        !descriptors.isEmpty
      {
        var declared = Set<String>()
        for case .object(let descriptor) in descriptors {
          guard let descID = descriptor.string("id"),
            declared.insert(descID).inserted,
            descriptorSources[descID].map({ $0 == stepID }) ?? true
          else {
            throw DurableFileError.sequenceViolation("ambiguous compensation source declaration")
          }
        }
      }
    case .compensationIntent:
      guard executionMode != JobExecutionMode.planOnly.rawValue,
        !hasOutstandingIntents,
        let sourceID = event.payload.string("compensationOfStepId"),
        let source = sources[sourceID], succeededSourceIntents.contains(source.eventID),
        let descriptorID = event.stepID, event.attempt == 1,
        !attemptedDescriptors.contains(descriptorID),
        source.bindingRevision == event.bindingRevision,
        source.payload["target"] == event.payload["target"],
        case .object(let sourceStep)? = source.payload["step"],
        case .array(let declarations)? = sourceStep["compensationDescriptors"],
        let descriptor = event.payload["descriptor"], declarations.contains(descriptor)
      else {
        throw DurableFileError.sequenceViolation(
          "compensation requires its confirmed source, exact declaration/target/binding and one unused attempt")
      }
      if state == .finalizing {
        guard let mode = stateMachineMode(for: executionMode),
          JobStateMachine.permitsCompensationDispatch(from: .finalizing, mode: mode)
        else {
          throw DurableFileError.sequenceViolation("finalizing compensation dispatch is unavailable")
        }
      }
    case .stepOutcome, .compensationOutcome:
      guard let correlation = event.correlatedIntentEventID,
        let intent = intents[correlation]
      else { return } // The ordinary correlation validator reports absence.
      let compensating = intent.kind == .compensationIntent
      guard compensating == (event.kind == .compensationOutcome) else {
        throw DurableFileError.sequenceViolation("outcome event kind differs from its intent")
      }
      if compensating {
        guard event.payload["compensationOfStepId"] == intent.payload["compensationOfStepId"],
          event.payload.string("descriptorId") == intent.stepID
        else {
          throw DurableFileError.sequenceViolation("compensation outcome source differs from its intent")
        }
      }
    default:
      break
    }
  }

  mutating func accept(_ event: JournalEvent) {
    switch event.kind {
    case .stepIntent:
      intents[event.eventID] = event
      if let stepID = event.stepID {
        sources[stepID] = event
        if case .object(let step)? = event.payload["step"],
          case .array(let descriptors)? = step["compensationDescriptors"]
        {
          for case .object(let descriptor) in descriptors {
            if let id = descriptor.string("id") { descriptorSources[id] = stepID }
          }
        }
      }
    case .compensationIntent:
      intents[event.eventID] = event
      if let id = event.stepID { attemptedDescriptors.insert(id) }
    case .stepOutcome:
      if event.payload.string("result") == "succeeded",
        event.payload.string("outcomeCertainty") == JournalOutcomeCertainty.confirmed.rawValue,
        let correlation = event.correlatedIntentEventID
      {
        succeededSourceIntents.insert(correlation)
      }
    default:
      break
    }
  }
}

struct PendingReconcileTransition: Equatable, Sendable {
  let attemptID: String
  let outcomeEventID: String
  let nextState: JobState
}

package enum RecoveryAbandonmentPhase: String, CaseIterable, Equatable, Sendable {
  case intentDurable
  case requested
  case outcomeDurable
}

package struct PendingRecoveryAbandonment: Equatable, Sendable {
  public let intentEventID: String
  package let phase: RecoveryAbandonmentPhase
  package let outcomeEventID: String?
  package let releaseAuthorized: Bool?
  package let retainedRisk: Bool
  package let deviceHazards: [String]
  public let outcomeCertainty: JournalOutcomeCertainty
}

public struct JournalReplay: Equatable, Sendable {
  public let events: [JournalEvent]
  public let hasTornTail: Bool
  public let schemaVersion: String?
  public let executionMode: String?
  package let executionAuthority: String?
  public let currentState: JobState?
  package let lastDurableSequence: Int?
  public let outstandingIntents: [OutstandingJournalIntent]
  public let unknownOutcomes: [UnknownJournalOutcome]
  package let requiredAbandonmentHazards: [String]
  package let latestBindingRevision: Int?
  public let lastConfirmedStepID: String?
  package let lastReconcileOutcomeCertainty: JournalOutcomeCertainty?
  package let resourceReleaseAuthorized: Bool
  package let retainedRiskArchive: Bool
  package let requiresUnknownFinalizedOutcome: Bool
  package let pendingAbandonment: PendingRecoveryAbandonment?
  public let finalized: Bool
  let pendingReconcileTransition: PendingReconcileTransition?

  package var requiresRecovery: Bool {
    hasTornTail || !outstandingIntents.isEmpty || !unknownOutcomes.isEmpty
      || lastReconcileOutcomeCertainty == .outcomeUnknown
      || currentState == .waitingForRecovery || currentState == .reconciling
      || currentState == .userAbandonRequested
      || pendingReconcileTransition != nil
  }

  package var destructiveReplayCount: Int { 0 }
  package var guessCompensationCount: Int { 0 }
}

package enum DurableJournalRecovery {
  public static func inspect(url: URL) throws -> JournalReplay {
    let descriptor = Darwin.open(
      url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
      throw DurableFileError.openFailed(path: url.path, errno: errno)
    }
    defer { Darwin.close(descriptor) }
    return try inspect(openFileDescriptor: descriptor, path: url.path).replay
  }

  static func inspect(
    openFileDescriptor descriptor: Int32,
    path: String
  ) throws -> (replay: JournalReplay, metadata: stat) {
    var initialMetadata = stat()
    guard fstat(descriptor, &initialMetadata) == 0,
      initialMetadata.st_mode & S_IFMT == S_IFREG,
      initialMetadata.st_size >= 0,
      UInt64(initialMetadata.st_size) <= UInt64(Int.max)
    else {
      throw DurableFileError.sequenceViolation("journal snapshot must be a bounded regular file")
    }
    var data = Data(count: Int(initialMetadata.st_size))
    var offset = 0
    while offset < data.count {
      let count = data.withUnsafeMutableBytes { buffer in
        Darwin.pread(
          descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset,
          off_t(offset))
      }
      if count < 0, errno == EINTR { continue }
      guard count > 0 else {
        throw DurableFileError.openFailed(path: path, errno: count < 0 ? errno : EIO)
      }
      offset += count
    }
    var finalMetadata = stat()
    guard fstat(descriptor, &finalMetadata) == 0,
      sameJournalSnapshot(initialMetadata, finalMetadata)
    else {
      throw DurableFileError.sequenceViolation("journal changed while its snapshot was replayed")
    }
    return (try inspect(data: data), finalMetadata)
  }

  package static func inspect(data: Data) throws -> JournalReplay {
    guard !data.isEmpty else {
      return JournalReplay(
        events: [], hasTornTail: false, schemaVersion: nil, executionMode: nil,
        executionAuthority: nil,
        currentState: nil,
        lastDurableSequence: nil, outstandingIntents: [], unknownOutcomes: [],
        requiredAbandonmentHazards: [],
        latestBindingRevision: nil, lastConfirmedStepID: nil,
        lastReconcileOutcomeCertainty: nil, resourceReleaseAuthorized: false,
        retainedRiskArchive: false,
        requiresUnknownFinalizedOutcome: false,
        pendingAbandonment: nil, finalized: false, pendingReconcileTransition: nil)
    }

    let hasTerminatingNewline = data.last == 0x0A
    let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
    let completedLines = lines.dropLast()
    var events: [JournalEvent] = []
    events.reserveCapacity(completedLines.count)
    for (offset, line) in completedLines.enumerated() {
      guard !line.isEmpty else { throw DurableFileError.malformedCompletedRecord(line: offset + 1) }
      do {
        try autoreleasepool {
          events.append(try JournalEventCodec.decode(Data(line)))
        }
      } catch {
        throw DurableFileError.malformedCompletedRecord(line: offset + 1)
      }
    }
    return try validate(events: events, hasTornTail: !hasTerminatingNewline)
  }

  private static func sameJournalSnapshot(_ lhs: stat, _ rhs: stat) -> Bool {
    lhs.st_dev == rhs.st_dev && lhs.st_ino == rhs.st_ino && lhs.st_gen == rhs.st_gen
      && lhs.st_size == rhs.st_size && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
      && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
      && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
      && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
  }

  private static func validate(events: [JournalEvent], hasTornTail: Bool) throws -> JournalReplay {
    if let first = events.first {
      guard first.sequence == 0, first.kind == .jobCreated else {
        throw DurableFileError.sequenceViolation(
          "first durable event must be sequence 0 jobCreated")
      }
    }

    var previousSequence: Int?
    var sessionID: String?
    var jobID: String?
    var eventIDs: Set<String> = []
    var executionMode: String?
    var schemaVersion: String?
    var executionAuthority: String?
    var state: JobState?
    var latestBindingRevision: Int?
    var lastConfirmedStepID: String?
    var finalized = false
    var intents: [String: OutstandingJournalIntent] = [:]
    var activeIntentIDs: Set<String> = []
    var completedIntentIDs: Set<String> = []
    var unknownOutcomes: [UnknownJournalOutcome] = []
    var hasUnknownOutcome = false
    var abandonIntentIDs: Set<String> = []
    var completedAbandonIntentIDs: Set<String> = []
    var activeAbandonIntentID: String?
    var activeAbandonHazards: [String]?
    var activeAbandonOutcomeCertainty: JournalOutcomeCertainty?
    var pendingAbandonOutcomeID: String?
    var pendingAbandonNextState: JobState?
    var pendingAbandonRetainedRisk = false
    var resourceReleaseAuthorized = false
    var retainedRiskArchive = false
    var requiresUnknownFinalizedOutcome = false
    var recoveryAttemptIDs: Set<String> = []
    var completedRecoveryAttemptIDs: Set<String> = []
    var pendingReconcileTransition: PendingReconcileTransition?
    var lastReconcileOutcomeCertainty: JournalOutcomeCertainty?
    var compensationValidation = JournalCompensationValidationState()

    for event in events {
      if let schemaVersion, event.schemaVersion != schemaVersion {
        throw DurableFileError.sequenceViolation("mixed journal schemaVersion")
      }
      schemaVersion = event.schemaVersion
      if let previousSequence, event.sequence != previousSequence + 1 {
        throw DurableFileError.sequenceViolation(
          "sequence \(event.sequence) does not follow \(previousSequence)")
      }
      previousSequence = event.sequence
      if let sessionID, sessionID != event.sessionID {
        throw DurableFileError.sequenceViolation("sessionId changed within journal")
      }
      if let jobID, jobID != event.jobID {
        throw DurableFileError.sequenceViolation("jobId changed within journal")
      }
      sessionID = event.sessionID
      jobID = event.jobID
      guard eventIDs.insert(event.eventID).inserted else {
        throw DurableFileError.sequenceViolation("duplicate eventId \(event.eventID)")
      }
      guard !finalized else {
        throw DurableFileError.sequenceViolation("event follows finalized record")
      }
      if state?.isTerminal == true, event.kind != .finalized {
        throw DurableFileError.sequenceViolation("non-final event follows terminal state")
      }
      if pendingReconcileTransition != nil, event.kind != .stateTransition {
        throw DurableFileError.sequenceViolation(
          "reconcile outcome must be followed by its state transition")
      }
      if pendingAbandonOutcomeID != nil, event.kind != .stateTransition {
        throw DurableFileError.sequenceViolation(
          "abandon outcome must be followed by its state transition")
      }
      if hasUnknownOutcome {
        if event.kind == .stepIntent || event.kind == .compensationIntent {
          throw DurableFileError.sequenceViolation(
            "outcomeUnknown is followed by another external-effect intent")
        }
        let isAuthorizedAbandonTransition =
          event.kind == .stateTransition
          && state == .userAbandonRequested
          && event.stateTransition?.to == .interrupted
          && pendingAbandonNextState == .interrupted
          && event.payload.string("triggerEventId") == pendingAbandonOutcomeID
        if state != .waitingForRecovery, state != .reconciling,
          event.kind == .stateTransition,
          event.stateTransition?.to != .waitingForRecovery,
          !isAuthorizedAbandonTransition
        {
          throw DurableFileError.sequenceViolation(
            "outcomeUnknown is not followed by waitingForRecovery")
        }
      }

      try compensationValidation.validate(
        event, state: state, executionMode: executionMode,
        hasOutstandingIntents: !activeIntentIDs.isEmpty)
      compensationValidation.accept(event)

      switch event.kind {
      case .jobCreated:
        guard event.sequence == 0, executionMode == nil, state == nil else {
          throw DurableFileError.sequenceViolation("duplicate or late jobCreated")
        }
        executionMode = event.payload.string("executionMode")
        executionAuthority = event.payload.string("executionAuthority")
        state = .queued
      case .stateTransition:
        guard let transition = event.stateTransition else {
          throw DurableFileError.sequenceViolation("malformed transition")
        }
        guard let currentState = state else {
          throw DurableFileError.sequenceViolation("transition precedes jobCreated")
        }
        guard transition.from == currentState,
          let mode = stateMachineMode(for: executionMode),
          JobStateMachine.isAllowedTransition(
            from: transition.from, to: transition.to, mode: mode)
        else {
          throw DurableFileError.sequenceViolation(
            "transition is inconsistent with the current state or execution mode")
        }
        if let pending = pendingReconcileTransition {
          guard transition.from == .reconciling, transition.to == pending.nextState,
            event.payload.string("triggerEventId") == pending.outcomeEventID
          else {
            throw DurableFileError.sequenceViolation(
              "state transition does not persist reconcile outcome \(pending.attemptID)")
          }
          pendingReconcileTransition = nil
        }
        if let outcomeID = pendingAbandonOutcomeID, let nextState = pendingAbandonNextState {
          guard transition.from == .userAbandonRequested, transition.to == nextState,
            event.payload.string("triggerEventId") == outcomeID
          else {
            throw DurableFileError.sequenceViolation(
              "state transition does not persist abandon outcome")
          }
          if nextState == .interrupted {
            if pendingAbandonRetainedRisk {
              retainedRiskArchive = true
              requiresUnknownFinalizedOutcome = true
            } else {
              resourceReleaseAuthorized = true
              if activeAbandonOutcomeCertainty == .outcomeUnknown {
                requiresUnknownFinalizedOutcome = true
              }
            }
          }
          activeAbandonIntentID = nil
          activeAbandonHazards = nil
          activeAbandonOutcomeCertainty = nil
          pendingAbandonOutcomeID = nil
          pendingAbandonNextState = nil
          pendingAbandonRetainedRisk = false
        } else if transition.from == .userAbandonRequested {
          throw DurableFileError.sequenceViolation(
            "abandon transition has no durable correlated outcome")
        }
        if transition.to == .userAbandonRequested {
          guard transition.from == .waitingForRecovery,
            event.payload.string("triggerEventId") == activeAbandonIntentID
          else {
            throw DurableFileError.sequenceViolation(
              "userAbandonRequested transition has no active abandon intent")
          }
        } else if activeAbandonIntentID != nil, transition.from == .waitingForRecovery {
          throw DurableFileError.sequenceViolation(
            "durable abandon intent must transition to userAbandonRequested")
        }
        let hasOutstandingIntent = !activeIntentIDs.isEmpty
        if hasOutstandingIntent,
          transition.to == .finalizing || transition.to.isTerminal
        {
          guard transition.to == .interrupted, (resourceReleaseAuthorized || retainedRiskArchive) else {
            throw DurableFileError.sequenceViolation(
              "unresolved intent cannot enter finalization or terminal state")
          }
        }
        state = transition.to
      case .stepIntent:
        guard state?.permitsJournalIntent == true,
          let stepID = event.stepID, let attempt = event.attempt, let effect = event.stepEffect,
          executionMode != JobExecutionMode.planOnly.rawValue || effect < .deviceMutation
        else {
          throw DurableFileError.sequenceViolation(
            "intent is inconsistent with the current state or execution mode")
        }
        intents[event.eventID] = OutstandingJournalIntent(
          eventID: event.eventID, stepID: stepID, attempt: attempt, effect: effect,
          bindingRevision: event.bindingRevision)
        activeIntentIDs.insert(event.eventID)
      case .compensationIntent:
        guard state?.permitsJournalIntent == true,
          let stepID = event.stepID, let attempt = event.attempt,
          let effect = event.compensationEffect,
          executionMode != JobExecutionMode.planOnly.rawValue
        else {
          throw DurableFileError.sequenceViolation(
            "compensation intent is inconsistent with the current state or execution mode")
        }
        intents[event.eventID] = OutstandingJournalIntent(
          eventID: event.eventID, stepID: stepID, attempt: attempt, effect: effect,
          bindingRevision: event.bindingRevision)
        activeIntentIDs.insert(event.eventID)
      case .stepOutcome, .compensationOutcome:
        guard let correlation = event.correlatedIntentEventID, let intent = intents[correlation],
          !completedIntentIDs.contains(correlation),
          intent.stepID == event.stepID, intent.attempt == event.attempt
        else {
          throw DurableFileError.sequenceViolation("invalid or duplicate outcome correlation")
        }
        completedIntentIDs.insert(correlation)
        activeIntentIDs.remove(correlation)
        if event.payload.string("outcomeCertainty") == JournalOutcomeCertainty.confirmed.rawValue {
          lastConfirmedStepID = event.stepID
        } else {
          hasUnknownOutcome = true
          unknownOutcomes.append(
            UnknownJournalOutcome(
              eventID: event.eventID,
              correlatedIntentEventID: correlation,
              stepID: intent.stepID,
              attempt: intent.attempt,
              effect: intent.effect,
              isCompensation: event.kind == .compensationOutcome))
        }
      case .bindingConfirmed:
        guard let revision = event.bindingRevision,
          latestBindingRevision.map({ revision > $0 }) ?? true
        else { throw DurableFileError.sequenceViolation("binding revision did not increase") }
        latestBindingRevision = revision
      case .reconcileStarted:
        guard let attemptID = event.payload.string("recoveryAttemptId"),
          recoveryAttemptIDs.insert(attemptID).inserted,
          state == .reconciling,
          event.payload.string("sourceState") == JobState.waitingForRecovery.rawValue
        else { throw DurableFileError.sequenceViolation("duplicate recovery attempt") }
      case .reconcileOutcome:
        guard let attemptID = event.payload.string("recoveryAttemptId"),
          recoveryAttemptIDs.contains(attemptID),
          completedRecoveryAttemptIDs.insert(attemptID).inserted,
          state == .reconciling,
          let nextStateRaw = event.payload.string("nextState"),
          let nextState = JobState(rawValue: nextStateRaw),
          JobStateMachine.isAllowedTransition(
            from: .reconciling, to: nextState,
            mode: executionMode == JobExecutionMode.planOnly.rawValue ? .planOnly : .execute),
          let certaintyRaw = event.payload.string("outcomeCertainty"),
          let certainty = JournalOutcomeCertainty(rawValue: certaintyRaw)
        else { throw DurableFileError.sequenceViolation("orphan reconcile outcome") }
        pendingReconcileTransition = PendingReconcileTransition(
          attemptID: attemptID, outcomeEventID: event.eventID, nextState: nextState)
        lastReconcileOutcomeCertainty = certainty
        if let revision = event.bindingRevision {
          latestBindingRevision = max(latestBindingRevision ?? 0, revision)
        }
      case .abandonIntent:
        let requiresOutcomeUnknown =
          hasUnknownOutcome
          || lastReconcileOutcomeCertainty == .outcomeUnknown
          || !activeIntentIDs.isEmpty
        guard state == .waitingForRecovery, activeAbandonIntentID == nil,
          abandonIntentIDs.insert(event.eventID).inserted,
          let hazards = event.payload.journalStringArray("deviceHazards"),
          let certaintyRaw = event.payload.string("outcomeCertainty"),
          let certainty = JournalOutcomeCertainty(rawValue: certaintyRaw),
          !requiresOutcomeUnknown || certainty == .outcomeUnknown,
          Set(hazards).isSuperset(
            of: Set(
              derivedAbandonmentHazards(
                intents: activeIntentIDs.compactMap { intents[$0] },
                unknownOutcomes: unknownOutcomes)))
        else {
          throw DurableFileError.sequenceViolation(
            "abandon intent must start from waitingForRecovery and preserve device hazards")
        }
        activeAbandonIntentID = event.eventID
        activeAbandonHazards = hazards
        activeAbandonOutcomeCertainty = certainty
      case .abandonOutcome:
        guard let correlation = event.payload.string("correlatesToAbandonIntentEventId"),
          abandonIntentIDs.contains(correlation),
          completedAbandonIntentIDs.insert(correlation).inserted,
          correlation == activeAbandonIntentID,
          state == .userAbandonRequested,
          let result = event.payload.string("result"),
          let releaseAuthorized = event.payload.bool("releaseAuthorized"),
          let unresolvedHazards = event.payload.journalStringArray("unresolvedHazards"),
          let activeAbandonHazards,
          Set(unresolvedHazards).isSuperset(of: Set(activeAbandonHazards))
        else { throw DurableFileError.sequenceViolation("orphan abandon outcome") }
        let retained = result == "archivedWithHazards" && !releaseAuthorized
        pendingAbandonOutcomeID = event.eventID
        pendingAbandonRetainedRisk = retained
        pendingAbandonNextState = (releaseAuthorized || retained) ? .interrupted : .waitingForRecovery
      case .finalized:
        guard pendingReconcileTransition == nil, pendingAbandonOutcomeID == nil,
          let state, state.isTerminal
        else {
          throw DurableFileError.sequenceViolation(
            "finalized record does not match a completed terminal lifecycle")
        }
        guard event.payload.string("terminalStatus") == state.rawValue else {
          throw DurableFileError.sequenceViolation(
            "finalized terminalStatus does not match the durable Job state")
        }
        let hasOutstandingIntent = !activeIntentIDs.isEmpty
        guard
          !hasOutstandingIntent
            || (state == .interrupted && (resourceReleaseAuthorized || retainedRiskArchive))
        else {
          throw DurableFileError.sequenceViolation(
            "finalized record does not match a completed terminal lifecycle")
        }
        if hasOutstandingIntent || hasUnknownOutcome || requiresUnknownFinalizedOutcome {
          guard state == .interrupted,
            event.payload.string("outcomeCertainty") != "confirmed"
          else {
            throw DurableFileError.sequenceViolation(
              "finalized certainty cannot confirm an unresolved intent or unknown outcome")
          }
        }
        finalized = true
      default:
        break
      }
    }

    let outstanding = activeIntentIDs
      .compactMap { intents[$0] }
      .sorted { lhs, rhs in lhs.eventID < rhs.eventID }
    unknownOutcomes.sort { lhs, rhs in lhs.eventID < rhs.eventID }
    let requiredAbandonmentHazards = derivedAbandonmentHazards(
      intents: outstanding, unknownOutcomes: unknownOutcomes)
    let pendingAbandonment: PendingRecoveryAbandonment?
    if let intentEventID = activeAbandonIntentID {
      if let outcomeEventID = pendingAbandonOutcomeID {
        pendingAbandonment = PendingRecoveryAbandonment(
          intentEventID: intentEventID,
          phase: .outcomeDurable,
          outcomeEventID: outcomeEventID,
          releaseAuthorized: pendingAbandonNextState == .interrupted && !pendingAbandonRetainedRisk,
          retainedRisk: pendingAbandonRetainedRisk,
          deviceHazards: activeAbandonHazards ?? [],
          outcomeCertainty: activeAbandonOutcomeCertainty ?? .outcomeUnknown)
      } else {
        pendingAbandonment = PendingRecoveryAbandonment(
          intentEventID: intentEventID,
          phase: state == .userAbandonRequested ? .requested : .intentDurable,
          outcomeEventID: nil,
          releaseAuthorized: nil,
          retainedRisk: false,
          deviceHazards: activeAbandonHazards ?? [],
          outcomeCertainty: activeAbandonOutcomeCertainty ?? .outcomeUnknown)
      }
    } else {
      pendingAbandonment = nil
    }
    return JournalReplay(
      events: events,
      hasTornTail: hasTornTail,
      schemaVersion: schemaVersion,
      executionMode: executionMode,
      executionAuthority: executionAuthority,
      currentState: pendingReconcileTransition?.nextState ?? state,
      lastDurableSequence: previousSequence,
      outstandingIntents: outstanding,
      unknownOutcomes: unknownOutcomes,
      requiredAbandonmentHazards: requiredAbandonmentHazards,
      latestBindingRevision: latestBindingRevision,
      lastConfirmedStepID: lastConfirmedStepID,
      lastReconcileOutcomeCertainty: lastReconcileOutcomeCertainty,
      resourceReleaseAuthorized: resourceReleaseAuthorized,
      retainedRiskArchive: retainedRiskArchive,
      requiresUnknownFinalizedOutcome: requiresUnknownFinalizedOutcome,
      pendingAbandonment: pendingAbandonment,
      finalized: finalized,
      pendingReconcileTransition: pendingReconcileTransition
    )
  }
}

struct JournalAppendValidationState {
  private var compensationValidation: JournalCompensationValidationState
  private var lastSequence: Int?
  private var sessionID: String?
  private var jobID: String?
  private var executionMode: String?
  private var schemaVersion: String?
  private var executionAuthority: String?
  private var eventIDs: Set<String>
  private var currentState: JobState?
  private var outstanding: [String: OutstandingJournalIntent]
  private var unresolvedDeviceHazards: Set<String>
  private var hasUnknownOutcome: Bool
  private var latestBindingRevision: Int?
  private var recoveryAttempts: Set<String>
  private var completedRecoveryAttempts: Set<String>
  private var pendingReconcileTransition: PendingReconcileTransition?
  private var lastReconcileOutcomeCertainty: JournalOutcomeCertainty?
  private var abandonIntents: Set<String>
  private var completedAbandonIntents: Set<String>
  private var activeAbandonIntentID: String?
  private var activeAbandonHazards: [String]?
  private var activeAbandonOutcomeCertainty: JournalOutcomeCertainty?
  private var pendingAbandonOutcomeID: String?
  private var pendingAbandonNextState: JobState?
  private var pendingAbandonRetainedRisk: Bool
  private var resourceReleaseAuthorized: Bool
  private var retainedRiskArchive: Bool
  private var requiresUnknownFinalizedOutcome: Bool
  private var finalized: Bool

  init(replay: JournalReplay) throws {
    guard !replay.hasTornTail else {
      throw DurableFileError.sequenceViolation("cannot append after a torn tail")
    }
    compensationValidation = JournalCompensationValidationState()
    for event in replay.events { compensationValidation.accept(event) }
    lastSequence = replay.lastDurableSequence
    sessionID = replay.events.last?.sessionID
    jobID = replay.events.last?.jobID
    executionMode = replay.executionMode
    schemaVersion = replay.schemaVersion
    executionAuthority = replay.executionAuthority
    eventIDs = Set(replay.events.map(\.eventID))
    pendingReconcileTransition = replay.pendingReconcileTransition
    currentState = pendingReconcileTransition == nil ? replay.currentState : .reconciling
    outstanding = Dictionary(
      uniqueKeysWithValues: replay.outstandingIntents.map { ($0.eventID, $0) })
    unresolvedDeviceHazards = Set(replay.requiredAbandonmentHazards)
    hasUnknownOutcome = !replay.unknownOutcomes.isEmpty
    latestBindingRevision = replay.latestBindingRevision
    recoveryAttempts = Set(
      replay.events.filter { $0.kind == .reconcileStarted }
        .compactMap { $0.payload.string("recoveryAttemptId") })
    completedRecoveryAttempts = Set(
      replay.events.filter { $0.kind == .reconcileOutcome }
        .compactMap { $0.payload.string("recoveryAttemptId") })
    lastReconcileOutcomeCertainty = replay.lastReconcileOutcomeCertainty
    abandonIntents = Set(replay.events.filter { $0.kind == .abandonIntent }.map(\.eventID))
    completedAbandonIntents = Set(
      replay.events.filter { $0.kind == .abandonOutcome }
        .compactMap { $0.payload.string("correlatesToAbandonIntentEventId") })
    activeAbandonIntentID = replay.pendingAbandonment?.intentEventID
    activeAbandonHazards = replay.pendingAbandonment?.deviceHazards
    activeAbandonOutcomeCertainty = replay.pendingAbandonment?.outcomeCertainty
    if let pending = replay.pendingAbandonment, pending.phase == .outcomeDurable {
      pendingAbandonOutcomeID = pending.outcomeEventID
      pendingAbandonRetainedRisk = pending.retainedRisk
      pendingAbandonNextState =
        (pending.releaseAuthorized == true || pending.retainedRisk)
        ? .interrupted : .waitingForRecovery
    } else {
      pendingAbandonOutcomeID = nil
      pendingAbandonRetainedRisk = false
      pendingAbandonNextState = nil
    }
    resourceReleaseAuthorized = replay.resourceReleaseAuthorized
    retainedRiskArchive = replay.retainedRiskArchive
    requiresUnknownFinalizedOutcome = replay.requiresUnknownFinalizedOutcome
    finalized = replay.finalized
  }

  func validate(_ event: JournalEvent) throws {
    try compensationValidation.validate(
      event, state: currentState, executionMode: executionMode,
      hasOutstandingIntents: !outstanding.isEmpty)
    if let lastSequence {
      guard event.sequence == lastSequence + 1 else {
        throw DurableFileError.sequenceViolation("append sequence is not contiguous")
      }
      guard event.sessionID == sessionID, event.jobID == jobID else {
        throw DurableFileError.sequenceViolation("append identity changed")
      }
      guard event.schemaVersion == schemaVersion else {
        throw DurableFileError.sequenceViolation("mixed journal schemaVersion")
      }
    } else {
      guard event.sequence == 0, event.kind == .jobCreated else {
        throw DurableFileError.sequenceViolation(
          "first durable event must be sequence 0 jobCreated")
      }
    }
    guard !eventIDs.contains(event.eventID), !finalized else {
      throw DurableFileError.sequenceViolation("duplicate eventId or finalized journal")
    }
    if currentState?.isTerminal == true, event.kind != .finalized {
      throw DurableFileError.sequenceViolation("non-final event follows terminal state")
    }
    if pendingReconcileTransition != nil, event.kind != .stateTransition {
      throw DurableFileError.sequenceViolation(
        "reconcile outcome must be followed by its state transition")
    }
    if pendingAbandonOutcomeID != nil, event.kind != .stateTransition {
      throw DurableFileError.sequenceViolation(
        "abandon outcome must be followed by its state transition")
    }
    if hasUnknownOutcome {
      if event.kind == .stepIntent || event.kind == .compensationIntent {
        throw DurableFileError.sequenceViolation(
          "outcomeUnknown blocks subsequent external-effect intent")
      }
      let isAuthorizedAbandonTransition =
        event.kind == .stateTransition
        && currentState == .userAbandonRequested
        && event.stateTransition?.to == .interrupted
        && pendingAbandonNextState == .interrupted
        && event.payload.string("triggerEventId") == pendingAbandonOutcomeID
      if currentState != .waitingForRecovery, currentState != .reconciling,
        event.kind == .stateTransition,
        event.stateTransition?.to != .waitingForRecovery,
        !isAuthorizedAbandonTransition
      {
        throw DurableFileError.sequenceViolation(
          "outcomeUnknown requires transition to waitingForRecovery")
      }
    }

    switch event.kind {
    case .jobCreated:
      guard lastSequence == nil else {
        throw DurableFileError.sequenceViolation("jobCreated must be first")
      }
    case .stateTransition:
      guard let transition = event.stateTransition, let current = currentState,
        transition.from == current,
        let mode = stateMachineMode(for: executionMode),
        JobStateMachine.isAllowedTransition(
          from: transition.from, to: transition.to, mode: mode)
      else {
        throw DurableFileError.sequenceViolation(
          "transition is inconsistent with the current state or execution mode")
      }
      if let pending = pendingReconcileTransition {
        guard transition.from == .reconciling, transition.to == pending.nextState,
          event.payload.string("triggerEventId") == pending.outcomeEventID
        else {
          throw DurableFileError.sequenceViolation(
            "state transition does not persist reconcile outcome")
        }
      }
      if let outcomeID = pendingAbandonOutcomeID, let nextState = pendingAbandonNextState {
        guard transition.from == .userAbandonRequested, transition.to == nextState,
          event.payload.string("triggerEventId") == outcomeID
        else {
          throw DurableFileError.sequenceViolation(
            "state transition does not persist abandon outcome")
        }
      } else if transition.from == .userAbandonRequested {
        throw DurableFileError.sequenceViolation(
          "abandon transition has no durable correlated outcome")
      }
      if transition.to == .userAbandonRequested {
        guard transition.from == .waitingForRecovery,
          event.payload.string("triggerEventId") == activeAbandonIntentID
        else {
          throw DurableFileError.sequenceViolation(
            "userAbandonRequested transition has no active abandon intent")
        }
      } else if activeAbandonIntentID != nil, transition.from == .waitingForRecovery {
        throw DurableFileError.sequenceViolation(
          "durable abandon intent must transition to userAbandonRequested")
      }
      let hasOutstandingIntent = !outstanding.isEmpty
      if hasOutstandingIntent,
        transition.to == .finalizing || transition.to.isTerminal
      {
        let authorizesInterrupted =
          transition.to == .interrupted
          && pendingAbandonNextState == .interrupted
          && event.payload.string("triggerEventId") == pendingAbandonOutcomeID
        guard authorizesInterrupted else {
          throw DurableFileError.sequenceViolation(
            "unresolved intent cannot enter finalization or terminal state")
        }
      }
    case .stepIntent:
      guard currentState?.permitsJournalIntent == true else {
        throw DurableFileError.sequenceViolation(
          "current Job state does not permit external-effect intent")
      }
      if executionMode == JobExecutionMode.planOnly.rawValue,
        event.stepEffect.map({ $0 >= .deviceMutation }) != false
      {
        throw DurableFileError.sequenceViolation(
          "planOnly journal cannot contain device-mutating intent")
      }
    case .compensationIntent:
      guard currentState?.permitsJournalIntent == true,
        executionMode != JobExecutionMode.planOnly.rawValue,
        event.compensationEffect != nil
      else {
        throw DurableFileError.sequenceViolation(
          "planOnly journal cannot contain device-mutating compensation intent")
      }
    case .stepOutcome, .compensationOutcome:
      guard let correlation = event.correlatedIntentEventID,
        let intent = outstanding[correlation],
        intent.stepID == event.stepID, intent.attempt == event.attempt
      else { throw DurableFileError.sequenceViolation("outcome does not match outstanding intent") }
    case .bindingConfirmed:
      guard let revision = event.bindingRevision,
        latestBindingRevision.map({ revision > $0 }) ?? true
      else { throw DurableFileError.sequenceViolation("binding revision did not increase") }
    case .reconcileOutcome:
      guard let attempt = event.payload.string("recoveryAttemptId"),
        recoveryAttempts.contains(attempt),
        !completedRecoveryAttempts.contains(attempt),
        currentState == .reconciling,
        let nextStateRaw = event.payload.string("nextState"),
        let nextState = JobState(rawValue: nextStateRaw),
        JobStateMachine.isAllowedTransition(
          from: .reconciling, to: nextState,
          mode: executionMode == JobExecutionMode.planOnly.rawValue ? .planOnly : .execute),
        let certaintyRaw = event.payload.string("outcomeCertainty"),
        JournalOutcomeCertainty(rawValue: certaintyRaw) != nil
      else {
        throw DurableFileError.sequenceViolation("reconcile outcome has no durable start")
      }
    case .reconcileStarted:
      guard let attempt = event.payload.string("recoveryAttemptId"),
        !recoveryAttempts.contains(attempt), currentState == .reconciling,
        event.payload.string("sourceState") == JobState.waitingForRecovery.rawValue
      else {
        throw DurableFileError.sequenceViolation(
          "reconcile start must follow waitingForRecovery to reconciling")
      }
    case .abandonIntent:
      let requiresOutcomeUnknown =
        !outstanding.isEmpty || hasUnknownOutcome
        || lastReconcileOutcomeCertainty == .outcomeUnknown
      guard currentState == .waitingForRecovery, activeAbandonIntentID == nil,
        let hazards = event.payload.journalStringArray("deviceHazards"),
        let certaintyRaw = event.payload.string("outcomeCertainty"),
        let certainty = JournalOutcomeCertainty(rawValue: certaintyRaw),
        !requiresOutcomeUnknown || certainty == .outcomeUnknown,
        Set(hazards).isSuperset(of: unresolvedDeviceHazards)
      else {
        throw DurableFileError.sequenceViolation(
          "abandon intent must start from waitingForRecovery and preserve device hazards")
      }
    case .abandonOutcome:
      guard let correlation = event.payload.string("correlatesToAbandonIntentEventId"),
        abandonIntents.contains(correlation), !completedAbandonIntents.contains(correlation),
        correlation == activeAbandonIntentID,
        currentState == .userAbandonRequested,
        event.payload.string("result") != nil,
        event.payload.bool("releaseAuthorized") != nil,
        let unresolvedHazards = event.payload.journalStringArray("unresolvedHazards"),
        let activeAbandonHazards,
        Set(unresolvedHazards).isSuperset(of: Set(activeAbandonHazards))
      else { throw DurableFileError.sequenceViolation("abandon outcome has no durable intent") }
    case .finalized:
      guard let state = currentState, state.isTerminal else {
        throw DurableFileError.sequenceViolation("finalized requires a terminal Job state")
      }
      guard state.rawValue == event.payload.string("terminalStatus") else {
        throw DurableFileError.sequenceViolation("finalized status does not match Job state")
      }
      let hasOutstandingIntent = !outstanding.isEmpty
      guard
        !hasOutstandingIntent
          || (state == .interrupted && (resourceReleaseAuthorized || retainedRiskArchive))
      else {
        throw DurableFileError.sequenceViolation(
          "finalized cannot hide an unresolved external-effect intent")
      }
      if hasOutstandingIntent || hasUnknownOutcome || requiresUnknownFinalizedOutcome {
        guard state == .interrupted,
          event.payload.string("outcomeCertainty") != "confirmed"
        else {
          throw DurableFileError.sequenceViolation(
            "finalized certainty cannot confirm an unresolved intent or unknown outcome")
        }
      }
    default:
      break
    }
  }

  mutating func accept(_ event: JournalEvent) {
    compensationValidation.accept(event)
    lastSequence = event.sequence
    sessionID = event.sessionID
    jobID = event.jobID
    eventIDs.insert(event.eventID)
    switch event.kind {
    case .jobCreated:
      currentState = .queued
      schemaVersion = event.schemaVersion
      executionMode = event.payload.string("executionMode")
      executionAuthority = event.payload.string("executionAuthority")
    case .stateTransition:
      if event.stateTransition?.to == .interrupted,
        pendingAbandonNextState == .interrupted,
        event.payload.string("triggerEventId") == pendingAbandonOutcomeID
      {
        if pendingAbandonRetainedRisk {
          retainedRiskArchive = true
          requiresUnknownFinalizedOutcome = true
        } else {
          resourceReleaseAuthorized = true
          if activeAbandonOutcomeCertainty == .outcomeUnknown {
            requiresUnknownFinalizedOutcome = true
          }
        }
      }
      if event.stateTransition?.from == .userAbandonRequested {
        activeAbandonIntentID = nil
        activeAbandonHazards = nil
        activeAbandonOutcomeCertainty = nil
      }
      currentState = event.stateTransition?.to
      pendingReconcileTransition = nil
      pendingAbandonOutcomeID = nil
      pendingAbandonNextState = nil
      pendingAbandonRetainedRisk = false
    case .stepIntent:
      if let stepID = event.stepID, let attempt = event.attempt, let effect = event.stepEffect {
        let intent = OutstandingJournalIntent(
          eventID: event.eventID, stepID: stepID, attempt: attempt, effect: effect,
          bindingRevision: event.bindingRevision)
        outstanding[event.eventID] = intent
        if effect >= .deviceMutation {
          unresolvedDeviceHazards.insert(derivedAbandonmentHazard(for: intent))
        }
      }
    case .compensationIntent:
      if let stepID = event.stepID, let attempt = event.attempt,
        let effect = event.compensationEffect
      {
        let intent = OutstandingJournalIntent(
          eventID: event.eventID, stepID: stepID, attempt: attempt, effect: effect,
          bindingRevision: event.bindingRevision)
        outstanding[event.eventID] = intent
        unresolvedDeviceHazards.insert(derivedAbandonmentHazard(for: intent))
      }
    case .stepOutcome, .compensationOutcome:
      if let correlation = event.correlatedIntentEventID,
        let intent = outstanding[correlation]
      {
        if event.payload.string("outcomeCertainty")
          == JournalOutcomeCertainty.confirmed.rawValue
        {
          unresolvedDeviceHazards.remove(derivedAbandonmentHazard(for: intent))
        }
        outstanding.removeValue(forKey: correlation)
      }
      if event.payload.string("outcomeCertainty")
        == JournalOutcomeCertainty.outcomeUnknown.rawValue
      {
        hasUnknownOutcome = true
      }
    case .bindingConfirmed:
      latestBindingRevision = event.bindingRevision
    case .reconcileStarted:
      if let attempt = event.payload.string("recoveryAttemptId") {
        recoveryAttempts.insert(attempt)
      }
    case .reconcileOutcome:
      lastReconcileOutcomeCertainty = event.payload.string("outcomeCertainty")
        .flatMap { JournalOutcomeCertainty(rawValue: $0) }
      if let attempt = event.payload.string("recoveryAttemptId"),
        let nextStateRaw = event.payload.string("nextState"),
        let nextState = JobState(rawValue: nextStateRaw)
      {
        completedRecoveryAttempts.insert(attempt)
        pendingReconcileTransition = PendingReconcileTransition(
          attemptID: attempt, outcomeEventID: event.eventID, nextState: nextState)
      }
      if let revision = event.bindingRevision {
        latestBindingRevision = max(latestBindingRevision ?? 0, revision)
      }
    case .abandonIntent:
      abandonIntents.insert(event.eventID)
      activeAbandonIntentID = event.eventID
      activeAbandonHazards = event.payload.journalStringArray("deviceHazards")
      activeAbandonOutcomeCertainty = event.payload.string("outcomeCertainty")
        .flatMap { JournalOutcomeCertainty(rawValue: $0) }
    case .abandonOutcome:
      if let correlation = event.payload.string("correlatesToAbandonIntentEventId") {
        completedAbandonIntents.insert(correlation)
      }
      let retained =
        event.payload.string("result") == "archivedWithHazards"
        && event.payload.bool("releaseAuthorized") == false
      pendingAbandonOutcomeID = event.eventID
      pendingAbandonRetainedRisk = retained
      pendingAbandonNextState =
        (event.payload.bool("releaseAuthorized") == true || retained)
        ? .interrupted : .waitingForRecovery
    case .finalized:
      finalized = true
    default:
      break
    }
  }
}

private func stateMachineMode(for executionMode: String?) -> JobExecutionMode? {
  switch executionMode {
  case JobExecutionMode.execute.rawValue, "simulated":
    .execute
  case JobExecutionMode.planOnly.rawValue:
    .planOnly
  default:
    nil
  }
}

extension JobState {
  fileprivate var permitsJournalIntent: Bool {
    switch self {
    case .queued, .waitingForRecovery, .reconciling, .resumeAtConfirmedSafeBoundary,
      .userAbandonRequested, .planned, .succeeded, .recovered, .failed, .cancelled,
      .interrupted:
      false
    default:
      true
    }
  }
}

private func derivedAbandonmentHazard(for intent: OutstandingJournalIntent) -> String {
  derivedAbandonmentHazard(
    eventID: intent.eventID, stepID: intent.stepID, effect: intent.effect)
}

private func derivedAbandonmentHazard(
  eventID: String,
  stepID: String,
  effect: WorkflowEffect
) -> String {
  "unresolved-\(effect.rawValue)-intent:\(stepID):\(eventID)"
}

private func derivedAbandonmentHazards(
  intents: [OutstandingJournalIntent],
  unknownOutcomes: [UnknownJournalOutcome]
) -> [String] {
  var hazards = Set(
    intents.filter { $0.effect >= .deviceMutation }.map {
      derivedAbandonmentHazard(for: $0)
    })
  hazards.formUnion(
    unknownOutcomes.filter { $0.effect >= .deviceMutation }.map {
      derivedAbandonmentHazard(
        eventID: $0.correlatedIntentEventID,
        stepID: $0.stepID,
        effect: $0.effect)
    })
  return hazards.sorted()
}

extension Dictionary where Key == String, Value == JSONValue {
  fileprivate func journalStringArray(_ key: String) -> [String]? {
    guard case .array(let values)? = self[key] else { return nil }
    var result: [String] = []
    result.reserveCapacity(values.count)
    for value in values {
      guard case .string(let string) = value else { return nil }
      result.append(string)
    }
    return result
  }
}
