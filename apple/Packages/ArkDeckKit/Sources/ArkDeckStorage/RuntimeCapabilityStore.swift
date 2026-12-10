// Durable Runtime Capability store (CHG-2026-046, T03).
//
// A capability is installed once as a bounded authorization envelope.
// Every use appends a hash-linked execution node. Device envelopes may admit
// a newly materialized plan while operation, effect, target, binding and typed
// inputs stay identical. A maintainer-issued E1 workspace standing grant may
// instead authorize different typed operations and inputs inside its bounded
// target, operation and input-constraint envelope. Every node still binds its
// exact query and plan digest. A different reservation may consume the next
// use only after the preceding node has a confirmed outcome. A pending or
// outcomeUnknown node therefore fails closed, while retrying the same
// reservation remains idempotent.
//
// All writes are atomic (temp + fsync + rename + directory sync) under an
// exclusive flock, so a crash between any two syscalls leaves either the
// old or the new document, never a torn one.

import ArkDeckCore
import CryptoKit
import Darwin
import Foundation

public enum RuntimeCapabilityStoreError: Error, Equatable, Sendable {
  case ioFailure(String)
  case storeCorrupted(String)
  case capabilityNotFound(String)
  case capabilityAlreadyInstalled(String)
  case reservationConflict(String)
  case lineageBlocked(String)
  case outcomeConflict(String)
  case denied(RuntimeCapabilityDenial)
}

public enum RuntimeCapabilityUseOutcome: String, Equatable, Sendable, Codable {
  /// The use was durably reserved but the owning Job has not reached a
  /// confirmed terminal outcome.
  case pending
  /// The owning Job reached a known terminal outcome. Success is not
  /// required; certainty is.
  case confirmed
  /// Complete provider outcome/readback proves no mutation occurred. This is
  /// the only failed terminal that may open the next bounded destructive use.
  case safeToReflash
  /// Dispatch may have happened and dedicated readback has not resolved it.
  case outcomeUnknown
}

package struct RuntimeCapabilityOutcomeRecord: Equatable, Sendable, Codable {
  public let jobID: String
  public let outcome: RuntimeCapabilityUseOutcome
  public let terminalState: String
  public let recordedAtUTC: String
  package let previousRecordSHA256: String
  package let recordSHA256: String
}

public struct RuntimeCapabilityLineageEntry: Equatable, Sendable, Codable {
  public let ordinal: Int
  public let reservationID: String
  public let jobID: String
  package let consumedAtUTC: String
  public let operationReference: String
  public let effect: String
  public let targetStableIdentitySHA256: String?
  public let bindingRevision: Int?
  public let materializedPlanDigest: String?
  package let authorizationScopeFingerprintSHA256: String
  package let queryFingerprintSHA256: String
  package let remainingUsesAfter: Int
  package let previousLineageSHA256: String?
  package let receiptSHA256: String
  package let outcomeHistory: [RuntimeCapabilityOutcomeRecord]

  public var outcome: RuntimeCapabilityUseOutcome {
    outcomeHistory.last?.outcome ?? .pending
  }

  package var lineageTipSHA256: String {
    outcomeHistory.last?.recordSHA256 ?? receiptSHA256
  }
}

public struct RuntimeCapabilityStatus: Equatable, Sendable, Codable {
  public let capability: RuntimeCapability
  public let remainingUses: Int
  public let consumptionCount: Int
  public let lineageAllowsNewExecution: Bool
  public let lineageBlocker: String?
  public let lineage: [RuntimeCapabilityLineageEntry]
}

public struct RuntimeCapabilityConsumptionReceipt: Equatable, Sendable, Codable {
  public let capabilityID: String
  public let ordinal: Int
  public let reservationID: String
  public let jobID: String
  public let consumedAtUTC: String
  public let operationReference: String
  public let queryFingerprintSHA256: String
  public let remainingUsesAfter: Int
  public let previousLineageSHA256: String?
  public let receiptSHA256: String
}

private struct StoredOutcomeRecord: Equatable, Codable {
  let jobID: String
  let outcome: RuntimeCapabilityUseOutcome
  let terminalState: String
  let recordedAtUTC: String
  let previousRecordSHA256: String
  let recordSHA256: String
}

private struct StoredConsumption: Equatable, Codable {
  let ordinal: Int
  let reservationID: String
  let jobID: String
  let consumedAtUTC: String
  let operationReference: String
  let effect: String
  let targetStableIdentitySHA256: String?
  let bindingRevision: Int?
  let materializedPlanDigest: String?
  let authorizationScopeFingerprintSHA256: String
  let queryFingerprintSHA256: String
  let remainingUsesAfter: Int
  let previousLineageSHA256: String?
  let receiptSHA256: String
  var outcomes: [StoredOutcomeRecord]

  var currentOutcome: RuntimeCapabilityUseOutcome {
    outcomes.last?.outcome ?? .pending
  }

  var lineageTipSHA256: String {
    outcomes.last?.recordSHA256 ?? receiptSHA256
  }
}

private struct StoredRecord: Equatable, Codable {
  var capability: RuntimeCapability
  var remainingUses: Int
  var consumptions: [StoredConsumption]
}

private struct StoreDocument: Equatable, Codable {
  static let currentSchemaVersion = "1.0.0"
  var schemaVersion: String
  var records: [StoredRecord]
}

/// One durable change to a capability's use lineage.
///
/// A use used to be recorded by rewriting the whole store document, so the
/// cost of taking one use grew with how many uses that capability had already
/// taken. Measured on a session-scoped input capability: 36 ms at use 50,
/// 146 ms at use 250 and 441 ms at use 450 — one authorization alone past the
/// whole interaction budget, purely because the document it lives in got
/// longer. Appending the change instead keeps the cost of a use independent
/// of how many came before it.
private struct StoredLedgerEvent: Equatable, Codable {
  /// `consumed` reserves a use; `outcome` settles one already reserved.
  let kind: String
  let capabilityID: String
  let consumption: StoredConsumption?
  let reservationID: String?
  let outcome: StoredOutcomeRecord?

  static func consumed(
    capabilityID: String, consumption: StoredConsumption
  ) -> StoredLedgerEvent {
    StoredLedgerEvent(
      kind: "consumed", capabilityID: capabilityID, consumption: consumption,
      reservationID: nil, outcome: nil)
  }

  static func settled(
    capabilityID: String, reservationID: String, outcome: StoredOutcomeRecord
  ) -> StoredLedgerEvent {
    StoredLedgerEvent(
      kind: "outcome", capabilityID: capabilityID, consumption: nil,
      reservationID: reservationID, outcome: outcome)
  }
}

/// What the in-memory document was built from. A cached document may be
/// reused only while both files are byte-for-byte the ones it was read from,
/// so another writer's change is never served from this process's memory.
private struct StoreFileIdentity: Equatable {
  let device: dev_t
  let inode: ino_t
  let size: off_t
  let modifiedSeconds: Int
  let modifiedNanoseconds: Int

  init(_ metadata: stat) {
    device = metadata.st_dev
    inode = metadata.st_ino
    size = metadata.st_size
    modifiedSeconds = Int(metadata.st_mtimespec.tv_sec)
    modifiedNanoseconds = Int(metadata.st_mtimespec.tv_nsec)
  }

  static func of(_ url: URL) -> StoreFileIdentity? {
    var metadata = stat()
    guard stat(url.path, &metadata) == 0 else { return nil }
    return StoreFileIdentity(metadata)
  }
}

public actor RuntimeCapabilityStore {
  private let directoryURL: URL
  private let documentURL: URL
  private let ledgerURL: URL
  private let lockURL: URL

  /// How many appended events may accumulate before the document is written
  /// out whole again. The rewrite is what bounds replay on the next open; it
  /// is paid once per this many uses rather than on every use.
  package static let checkpointEveryEvents = 128

  private var cachedDocument: StoreDocument?
  private var cachedCheckpointIdentity: StoreFileIdentity?
  private var cachedLedgerIdentity: StoreFileIdentity?
  private var appendedEventCount = 0

  public init(directoryURL: URL) throws {
    self.directoryURL = directoryURL
    self.documentURL = directoryURL.appending(path: "runtime-capabilities.json")
    self.ledgerURL = directoryURL.appending(path: "runtime-capabilities.ledger")
    self.lockURL = directoryURL.appending(path: ".runtime-capabilities.lock")
    do {
      try FileManager.default.createDirectory(
        at: directoryURL,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure(
        "cannot create capability store directory: \(error)")
    }
  }

  // MARK: - Public API

  public func install(_ capability: RuntimeCapability) throws {
    try withExclusiveLock {
      var document = try loadDocument()
      if let existing = document.records.first(where: {
        $0.capability.capabilityID == capability.capabilityID
      }) {
        if existing.capability == capability {
          return
        }
        throw RuntimeCapabilityStoreError.capabilityAlreadyInstalled(capability.capabilityID)
      }
      document.records.append(
        StoredRecord(
          capability: capability,
          remainingUses: capability.maximumUses,
          consumptions: []))
      try persist(document)
    }
  }

  public func list() throws -> [RuntimeCapabilityStatus] {
    try withExclusiveLock {
      try loadDocument().records.map(Self.status(of:))
    }
  }

  public func inspect(capabilityID: String) throws -> RuntimeCapabilityStatus? {
    try withExclusiveLock {
      try loadDocument().records
        .first { $0.capability.capabilityID == capabilityID }
        .map(Self.status(of:))
    }
  }

  /// Validates an execution against both the installed envelope and its
  /// durable lineage without reserving a use. Submit uses this after the
  /// complete typed plan materializes, so a scope or recovery blocker is
  /// reported before a Job can reach mutation dispatch.
  public func validateNewExecution(
    capabilityID: String,
    query: RuntimeCapabilityAuthorizationQuery,
    nowUTC: String
  ) throws {
    try withExclusiveLock {
      let document = try loadDocument()
      guard
        let record = document.records.first(where: {
          $0.capability.capabilityID == capabilityID
        })
      else {
        throw RuntimeCapabilityStoreError.capabilityNotFound(capabilityID)
      }
      try Self.validateNewExecution(record: record, query: query, nowUTC: nowUTC)
    }
  }

  /// Checks the still-owned use for a declared continuation without reserving
  /// a new use. The original receipt and full query must match; revocation,
  /// expiry and envelope constraints remain live checks.
  package func validateContinuation(
    capabilityID: String, reservationID: String, jobID: String,
    query: RuntimeCapabilityAuthorizationQuery, nowUTC: String
  ) throws -> RuntimeCapabilityConsumptionReceipt {
    try withExclusiveLock {
      let document = try loadDocument()
      guard let record = document.records.first(where: {
        $0.capability.capabilityID == capabilityID
      }) else {
        throw RuntimeCapabilityStoreError.capabilityNotFound(capabilityID)
      }
      guard let use = record.consumptions.first(where: {
        $0.reservationID == reservationID && $0.jobID == jobID
      }), use.queryFingerprintSHA256 == Self.fingerprint(of: query),
        use.currentOutcome == .pending || use.currentOutcome == .outcomeUnknown
      else {
        throw RuntimeCapabilityStoreError.reservationConflict(
          "continuation has no exact unresolved owning use")
      }
      // This use has already been charged. Adding that one use only for the
      // pure envelope check does not replenish or rewrite the durable budget.
      if case .failure(let denial) = record.capability.authorizes(
        query, nowUTC: nowUTC, remainingUses: use.remainingUsesAfter + 1)
      {
        throw RuntimeCapabilityStoreError.denied(denial)
      }
      return Self.receipt(capabilityID: capabilityID, consumption: use)
    }
  }

  public func revoke(capabilityID: String, atUTC: String, reason: String) throws {
    try withExclusiveLock {
      var document = try loadDocument()
      guard
        let index = document.records.firstIndex(where: {
          $0.capability.capabilityID == capabilityID
        })
      else {
        throw RuntimeCapabilityStoreError.capabilityNotFound(capabilityID)
      }
      if case .revoked = document.records[index].capability.revocation {
        return
      }
      let existing = document.records[index].capability
      do {
        document.records[index].capability = try RuntimeCapability(
          capabilityID: existing.capabilityID,
          targetScope: existing.targetScope,
          operationScope: existing.operationScope,
          effectCeiling: existing.effectCeiling,
          inputConstraints: existing.inputConstraints,
          exactInputs: existing.exactInputs,
          // Revocation rebuilds the value and must carry every pin forward.
          // This one was dropped, so it defaulted to nil and re-validation
          // failed `runtimePolicyRequiresExactArtifactFacts` — which meant a
          // destructive Runtime-issued capability could not be revoked at all:
          // the throw became `storeCorrupted` and the capability stayed active.
          exactArtifactFacts: existing.exactArtifactFacts,
          issuedAtUTC: existing.issuedAtUTC,
          expiresAtUTC: existing.expiresAtUTC,
          maximumUses: existing.maximumUses,
          issuer: existing.issuer,
          exactPlanDigest: existing.exactPlanDigest,
          exactBindingRevision: existing.exactBindingRevision,
          revocation: .revoked(atUTC: atUTC, reason: reason))
      } catch {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "revocation produced an invalid capability: \(error)")
      }
      try persist(document)
    }
  }

  /// Atomically reserves one use for an exact Job execution. A different
  /// reservation is refused until the previous lineage node is confirmed.
  public func consume(
    capabilityID: String,
    reservationID: String,
    jobID: String? = nil,
    query: RuntimeCapabilityAuthorizationQuery,
    nowUTC: String
  ) throws -> RuntimeCapabilityConsumptionReceipt {
    guard !reservationID.isEmpty, reservationID.count <= 128 else {
      throw RuntimeCapabilityStoreError.reservationConflict("malformed reservation ID")
    }
    let resolvedJobID = jobID ?? reservationID
    guard !resolvedJobID.isEmpty, resolvedJobID.count <= 160 else {
      throw RuntimeCapabilityStoreError.reservationConflict("malformed Job ID")
    }
    return try withExclusiveLock {
      var document = try loadDocument()
      guard
        let index = document.records.firstIndex(where: {
          $0.capability.capabilityID == capabilityID
        })
      else {
        throw RuntimeCapabilityStoreError.capabilityNotFound(capabilityID)
      }
      let fingerprint = Self.fingerprint(of: query)
      if let existing = document.records[index].consumptions.first(where: {
        $0.reservationID == reservationID
      }) {
        guard existing.queryFingerprintSHA256 == fingerprint,
          existing.jobID == resolvedJobID
        else {
          throw RuntimeCapabilityStoreError.reservationConflict(
            "reservation retry fields drifted for \(reservationID)")
        }
        return Self.receipt(
          capabilityID: capabilityID, consumption: existing)
      }
      let record = document.records[index]
      try Self.validateNewExecution(record: record, query: query, nowUTC: nowUTC)
      let authorizationScopeFingerprint = Self.authorizationScopeFingerprint(of: query)
      let ordinal = record.consumptions.count + 1
      let remainingAfter = record.remainingUses - 1
      let previousLineageSHA256 = record.consumptions.last?.lineageTipSHA256
      let immutable = ReceiptMaterial(
        capabilityID: capabilityID,
        ordinal: ordinal,
        reservationID: reservationID,
        jobID: resolvedJobID,
        consumedAtUTC: nowUTC,
        operationReference: query.operationReference,
        effect: query.effect.rawValue,
        targetStableIdentitySHA256: query.targetStableIdentitySHA256,
        bindingRevision: query.targetBindingRevision,
        materializedPlanDigest: query.planDigest,
        authorizationScopeFingerprintSHA256: authorizationScopeFingerprint,
        queryFingerprintSHA256: fingerprint,
        remainingUsesAfter: remainingAfter,
        previousLineageSHA256: previousLineageSHA256)
      let consumption = StoredConsumption(
        ordinal: immutable.ordinal,
        reservationID: immutable.reservationID,
        jobID: immutable.jobID,
        consumedAtUTC: immutable.consumedAtUTC,
        operationReference: immutable.operationReference,
        effect: immutable.effect,
        targetStableIdentitySHA256: immutable.targetStableIdentitySHA256,
        bindingRevision: immutable.bindingRevision,
        materializedPlanDigest: immutable.materializedPlanDigest,
        authorizationScopeFingerprintSHA256:
          immutable.authorizationScopeFingerprintSHA256,
        queryFingerprintSHA256: immutable.queryFingerprintSHA256,
        remainingUsesAfter: immutable.remainingUsesAfter,
        previousLineageSHA256: immutable.previousLineageSHA256,
        receiptSHA256: Self.digest(immutable),
        outcomes: [])
      document.records[index].remainingUses = remainingAfter
      document.records[index].consumptions.append(consumption)
      try appendEvent(
        .consumed(capabilityID: capabilityID, consumption: consumption),
        resultingIn: document)
      return Self.receipt(
        capabilityID: capabilityID, consumption: consumption)
    }
  }

  /// Appends an outcome record for the owning Job. `outcomeUnknown` may
  /// later advance to `confirmed` or `safeToReflash` after dedicated
  /// readback, but a confirmed record is immutable and no other transition
  /// can widen authority.
  public func recordOutcome(
    capabilityID: String,
    reservationID: String,
    jobID: String,
    outcome: RuntimeCapabilityUseOutcome,
    terminalState: String,
    atUTC: String
  ) throws {
    guard outcome == .confirmed || outcome == .safeToReflash || outcome == .outcomeUnknown else {
      throw RuntimeCapabilityStoreError.outcomeConflict(
        "only confirmed, safeToReflash or outcomeUnknown may be recorded")
    }
    guard !jobID.isEmpty, jobID.count <= 160 else {
      throw RuntimeCapabilityStoreError.outcomeConflict("malformed outcome Job ID")
    }
    guard !terminalState.isEmpty, terminalState.count <= 80 else {
      throw RuntimeCapabilityStoreError.outcomeConflict("malformed terminal state")
    }
    try withExclusiveLock {
      var document = try loadDocument()
      guard
        let recordIndex = document.records.firstIndex(where: {
          $0.capability.capabilityID == capabilityID
        })
      else {
        throw RuntimeCapabilityStoreError.capabilityNotFound(capabilityID)
      }
      guard
        let useIndex = document.records[recordIndex].consumptions.firstIndex(where: {
          $0.reservationID == reservationID
        })
      else {
        throw RuntimeCapabilityStoreError.outcomeConflict(
          "reservation \(reservationID) has no durable consumption")
      }
      var use = document.records[recordIndex].consumptions[useIndex]
      let current = use.outcomes.last
      let jobOwnsUse = use.jobID == jobID || current?.jobID == jobID
      guard jobOwnsUse else {
        throw RuntimeCapabilityStoreError.outcomeConflict(
          "outcome Job \(jobID) does not own reservation \(reservationID)")
      }
      if let current {
        if current.outcome == outcome && current.terminalState == terminalState {
          return
        }
        let resolvesUnknown =
          current.outcome == .outcomeUnknown
          && (outcome == .confirmed || outcome == .safeToReflash)
        guard resolvesUnknown else {
          throw RuntimeCapabilityStoreError.outcomeConflict(
            "cannot change \(current.outcome.rawValue) to \(outcome.rawValue)")
        }
      }
      let previous = use.lineageTipSHA256
      let material = OutcomeMaterial(
        capabilityID: capabilityID,
        ordinal: use.ordinal,
        reservationID: reservationID,
        jobID: jobID,
        outcome: outcome.rawValue,
        terminalState: terminalState,
        recordedAtUTC: atUTC,
        previousRecordSHA256: previous)
      let settlement = StoredOutcomeRecord(
        jobID: jobID,
        outcome: outcome,
        terminalState: terminalState,
        recordedAtUTC: atUTC,
        previousRecordSHA256: previous,
        recordSHA256: Self.digest(material))
      use.outcomes.append(settlement)
      document.records[recordIndex].consumptions[useIndex] = use
      try appendEvent(
        .settled(
          capabilityID: capabilityID, reservationID: reservationID, outcome: settlement),
        resultingIn: document)
    }
  }

  // MARK: - Internals

  private struct ReceiptMaterial: Codable {
    let capabilityID: String
    let ordinal: Int
    let reservationID: String
    let jobID: String
    let consumedAtUTC: String
    let operationReference: String
    let effect: String
    let targetStableIdentitySHA256: String?
    let bindingRevision: Int?
    let materializedPlanDigest: String?
    let authorizationScopeFingerprintSHA256: String
    let queryFingerprintSHA256: String
    let remainingUsesAfter: Int
    let previousLineageSHA256: String?
  }

  private struct OutcomeMaterial: Codable {
    let capabilityID: String
    let ordinal: Int
    let reservationID: String
    let jobID: String
    let outcome: String
    let terminalState: String
    let recordedAtUTC: String
    let previousRecordSHA256: String
  }

  private static func status(of record: StoredRecord) -> RuntimeCapabilityStatus {
    let lineage = record.consumptions.map(Self.lineageEntry)
    let blocker: String?
    if let unresolved = lineage.first(where: {
      $0.outcome != .confirmed && $0.outcome != .safeToReflash
    }) {
      blocker = "use \(unresolved.ordinal) is \(unresolved.outcome.rawValue)"
    } else if record.remainingUses == 0 {
      blocker = "maximumUses exhausted"
    } else {
      blocker = nil
    }
    return RuntimeCapabilityStatus(
      capability: record.capability,
      remainingUses: record.remainingUses,
      consumptionCount: record.consumptions.count,
      lineageAllowsNewExecution: blocker == nil,
      lineageBlocker: blocker,
      lineage: lineage)
  }

  private static func lineageEntry(_ use: StoredConsumption) -> RuntimeCapabilityLineageEntry {
    RuntimeCapabilityLineageEntry(
      ordinal: use.ordinal,
      reservationID: use.reservationID,
      jobID: use.jobID,
      consumedAtUTC: use.consumedAtUTC,
      operationReference: use.operationReference,
      effect: use.effect,
      targetStableIdentitySHA256: use.targetStableIdentitySHA256,
      bindingRevision: use.bindingRevision,
      materializedPlanDigest: use.materializedPlanDigest,
      authorizationScopeFingerprintSHA256: use.authorizationScopeFingerprintSHA256,
      queryFingerprintSHA256: use.queryFingerprintSHA256,
      remainingUsesAfter: use.remainingUsesAfter,
      previousLineageSHA256: use.previousLineageSHA256,
      receiptSHA256: use.receiptSHA256,
      outcomeHistory: use.outcomes.map {
        RuntimeCapabilityOutcomeRecord(
          jobID: $0.jobID,
          outcome: $0.outcome,
          terminalState: $0.terminalState,
          recordedAtUTC: $0.recordedAtUTC,
          previousRecordSHA256: $0.previousRecordSHA256,
          recordSHA256: $0.recordSHA256)
      })
  }

  private static func receipt(
    capabilityID: String, consumption: StoredConsumption
  ) -> RuntimeCapabilityConsumptionReceipt {
    RuntimeCapabilityConsumptionReceipt(
      capabilityID: capabilityID,
      ordinal: consumption.ordinal,
      reservationID: consumption.reservationID,
      jobID: consumption.jobID,
      consumedAtUTC: consumption.consumedAtUTC,
      operationReference: consumption.operationReference,
      queryFingerprintSHA256: consumption.queryFingerprintSHA256,
      remainingUsesAfter: consumption.remainingUsesAfter,
      previousLineageSHA256: consumption.previousLineageSHA256,
      receiptSHA256: consumption.receiptSHA256)
  }

  private static func fingerprint(
    of query: RuntimeCapabilityAuthorizationQuery
  ) -> String {
    fingerprint(of: query, includePlan: true)
  }

  private static func authorizationScopeFingerprint(
    of query: RuntimeCapabilityAuthorizationQuery
  ) -> String {
    fingerprint(of: query, includePlan: false)
  }

  private static func fingerprint(
    of query: RuntimeCapabilityAuthorizationQuery,
    includePlan: Bool
  ) -> String {
    var components: [String] = [
      "operation=\(query.operationReference)",
      "effect=\(query.effect.rawValue)",
      "target=\(query.targetStableIdentitySHA256 ?? "-")",
      "bindingRevision=\(query.targetBindingRevision.map(String.init) ?? "-")",
      // Identity and scopes, but deliberately **not** the revision. A second
      // use against a different tree, or with wider write scopes, must not
      // fingerprint like the first. The revision, by contrast, changes after
      // every legitimate mutation — putting it here would make a standing
      // grant single-use, which is the failure this task set out to avoid.
      // Two different patches are already distinguished by `inputs`.
      "workspace=\(query.workspaceIdentitySHA256 ?? "-")",
      "workspaceScopes=\(query.workspaceFileScopesDigest ?? "-")",
    ]
    if includePlan {
      components.append("plan=\(query.planDigest ?? "-")")
    }
    let encoder = CanonicalJSONEncoders.canonical()
    if let inputs = try? encoder.encode(query.inputs),
      let text = String(data: inputs, encoding: .utf8)
    {
      components.append("inputs=\(text)")
    } else {
      components.append("inputs=unencodable")
    }
    return SHA256Digest.hex(of: Data(components.joined(separator: "\n").utf8))
  }

  private static func validateNewExecution(
    record: StoredRecord,
    query: RuntimeCapabilityAuthorizationQuery,
    nowUTC: String
  ) throws {
    // A consumption must name the subject it acts on. Until CHG-2026-055
    // TASK-HFA-009 r2 that could only be a device; a workspace mutation is
    // E1 without a device, so the ledger accepts either a device pair or a
    // workspace triple — and still nothing else. Absent both, the capability
    // would be spent against a subject the ledger cannot identify.
    let deviceSubject =
      query.targetStableIdentitySHA256.map(isLowercaseSHA256) == true
      && (query.targetBindingRevision ?? 0) > 0
    let workspaceSubject =
      query.workspaceIdentitySHA256.map(isLowercaseSHA256) == true
      && query.workspaceRevision.map(isLowercaseSHA256) == true
      && query.workspaceFileScopesDigest.map(isLowercaseSHA256) == true
    guard deviceSubject || workspaceSubject else {
      throw RuntimeCapabilityStoreError.denied(
        RuntimeCapabilityDenial(
          reason: .targetIdentityRequired,
          detail:
            "a device (stable identity + binding revision) or workspace "
            + "(identity + revision + scope digest) subject is required"))
    }
    guard let planDigest = query.planDigest, isLowercaseSHA256(planDigest) else {
      throw RuntimeCapabilityStoreError.denied(
        RuntimeCapabilityDenial(
          reason: .planDigestRequired,
          detail: "a complete materialized plan digest is required"))
    }
    if let unresolved = record.consumptions.first(where: {
      $0.currentOutcome != .confirmed && $0.currentOutcome != .safeToReflash
    }) {
      throw RuntimeCapabilityStoreError.lineageBlocked(
        "previous use \(unresolved.ordinal) is \(unresolved.currentOutcome.rawValue); "
          + "new mutation dispatch is forbidden")
    }
    if let first = record.consumptions.first,
      !permitsWorkspaceStandingMaterialization(record.capability)
    {
      guard first.authorizationScopeFingerprintSHA256 == authorizationScopeFingerprint(of: query)
      else {
        throw RuntimeCapabilityStoreError.lineageBlocked(
          "operation, effect, target, binding or typed inputs drifted from authorization lineage use 1"
        )
      }
    }
    if case .failure(let denial) = record.capability.authorizes(
      query, nowUTC: nowUTC, remainingUses: record.remainingUses)
    {
      throw RuntimeCapabilityStoreError.denied(denial)
    }
  }

  private static func permitsWorkspaceStandingMaterialization(
    _ capability: RuntimeCapability
  ) -> Bool {
    guard capability.effectCeiling == .deviceMutation,
      capability.issuer.kind == .maintainerMergedPR,
      case .workspaceIdentity(_, let expectedRevision, _) = capability.targetScope
    else {
      return false
    }
    return expectedRevision.isEmpty
  }

  private static func isLowercaseSHA256(_ value: String) -> Bool {
    SHA256Hex.isLowercaseSHA256(value)
  }

  private static func digest<T: Encodable>(_ value: T) -> String {
    let encoder = CanonicalJSONEncoders.canonical()
    guard let data = try? encoder.encode(value) else {
      preconditionFailure("internal capability lineage material must encode")
    }
    return SHA256Digest.hex(of: data)
  }

  /// The document as it currently stands: the last checkpoint with every
  /// event appended since it replayed over the top.
  ///
  /// Reuses the parsed document only while both files are exactly the ones it
  /// was built from. Everything here runs under the store's exclusive lock, so
  /// another process cannot append between the identity check and the read;
  /// and if it appended before, the identity no longer matches and this reads
  /// from disk again.
  private func loadDocument() throws -> StoreDocument {
    let checkpointIdentity = StoreFileIdentity.of(documentURL)
    let ledgerIdentity = StoreFileIdentity.of(ledgerURL)
    if let cachedDocument, cachedCheckpointIdentity == checkpointIdentity,
      cachedLedgerIdentity == ledgerIdentity
    {
      return cachedDocument
    }
    var document = try loadCheckpoint()
    let events = try loadLedgerEvents()
    for event in events {
      try Self.apply(event, to: &document)
    }
    if !events.isEmpty {
      // Replayed state is validated as a whole, exactly as a checkpoint is:
      // an event that would take the store outside its invariants must be
      // refused on the way in, not carried silently.
      try Self.validate(document)
    }
    cachedDocument = document
    cachedCheckpointIdentity = checkpointIdentity
    cachedLedgerIdentity = ledgerIdentity
    appendedEventCount = events.count
    return document
  }

  /// Applies one appended event to the replayed document.
  private static func apply(_ event: StoredLedgerEvent, to document: inout StoreDocument) throws {
    guard
      let index = document.records.firstIndex(where: {
        $0.capability.capabilityID == event.capabilityID
      })
    else {
      throw RuntimeCapabilityStoreError.storeCorrupted(
        "ledger names capability \(event.capabilityID), which the store does not hold")
    }
    switch event.kind {
    case "consumed":
      guard let consumption = event.consumption, event.reservationID == nil, event.outcome == nil
      else {
        throw RuntimeCapabilityStoreError.storeCorrupted("ledger consume carries no use")
      }
      guard
        !document.records[index].consumptions.contains(where: {
          $0.reservationID == consumption.reservationID
        })
      else {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "ledger replays reservation \(consumption.reservationID) twice")
      }
      document.records[index].consumptions.append(consumption)
      document.records[index].remainingUses = consumption.remainingUsesAfter
    case "outcome":
      guard let reservationID = event.reservationID, let outcome = event.outcome,
        event.consumption == nil
      else {
        throw RuntimeCapabilityStoreError.storeCorrupted("ledger outcome carries no record")
      }
      guard
        let useIndex = document.records[index].consumptions.firstIndex(where: {
          $0.reservationID == reservationID
        })
      else {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "ledger settles reservation \(reservationID), which was never taken")
      }
      document.records[index].consumptions[useIndex].outcomes.append(outcome)
    default:
      throw RuntimeCapabilityStoreError.storeCorrupted(
        "ledger holds an unknown event kind \(event.kind)")
    }
  }

  /// Reads the appended events. A final line without its newline is a torn
  /// append: the write never completed, so the event never happened and the
  /// tail is dropped rather than guessed at.
  private func loadLedgerEvents() throws -> [StoredLedgerEvent] {
    let data: Data
    do {
      data = try Data(contentsOf: ledgerURL)
    } catch let error as NSError
      where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
    {
      return []
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure("cannot read capability ledger: \(error)")
    }
    guard !data.isEmpty else { return [] }
    var lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
    if data.last != 0x0A {
      let tornTailBytes = lines.removeLast().count
      let validLength = data.count - tornTailBytes
      // Truncate torn tail on disk so the next O_APPEND cannot concatenate onto partial bytes.
      let truncateFD = Darwin.open(ledgerURL.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW)
      if truncateFD >= 0 {
        defer { Darwin.close(truncateFD) }
        if ftruncate(truncateFD, off_t(validLength)) == 0 {
          try? DurableFilePrimitives.fullSync(truncateFD, path: ledgerURL.path)
        }
      }
    }
    return try lines.compactMap { line -> StoredLedgerEvent? in
      guard !line.isEmpty else { return nil }
      do {
        return try CurrentDurableJSON.decode(StoredLedgerEvent.self, from: Data(line))
      } catch {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "undecodable capability ledger event: \(error)")
      }
    }
  }

  private func loadCheckpoint() throws -> StoreDocument {
    let data: Data
    do {
      try DurableFilePrimitives.rejectSymbolicLink(documentURL)
      try DurableFilePrimitives.rejectSymbolicLink(ledgerURL)
      data = try Data(contentsOf: documentURL)
    } catch let error as NSError
      where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError
    {
      guard !FileManager.default.fileExists(atPath: ledgerURL.path) else {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "capability checkpoint is missing beside an existing ledger; original state is preserved at \(directoryURL.path)"
        )
      }
      return StoreDocument(schemaVersion: StoreDocument.currentSchemaVersion, records: [])
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure("cannot read capability store: \(error)")
    }
    let document: StoreDocument
    do {
      document = try CurrentDurableJSON.decode(StoreDocument.self, from: data)
    } catch let error as StrictJSONError {
      throw RuntimeCapabilityStoreError.storeCorrupted("duplicate or malformed JSON: \(error)")
    } catch {
      throw RuntimeCapabilityStoreError.storeCorrupted(
        "undecodable current store document: \(error)")
    }
    try Self.validate(document)
    return document
  }

  private static func validate(_ document: StoreDocument) throws {
    guard document.schemaVersion == StoreDocument.currentSchemaVersion else {
      throw RuntimeCapabilityStoreError.storeCorrupted(
        "unsupported schema version \(document.schemaVersion)")
    }
    guard Set(document.records.map { $0.capability.capabilityID }).count == document.records.count
    else {
      throw RuntimeCapabilityStoreError.storeCorrupted("duplicate capability identity")
    }
    for record in document.records {
      guard record.remainingUses >= 0,
        record.remainingUses <= record.capability.maximumUses,
        record.capability.maximumUses - record.remainingUses == record.consumptions.count
      else {
        throw RuntimeCapabilityStoreError.storeCorrupted(
          "inconsistent use accounting for \(record.capability.capabilityID)")
      }
      var expectedPrevious: String?
      var reservations = Set<String>()
      for (offset, use) in record.consumptions.enumerated() {
        let expectedOrdinal = offset + 1
        guard isLowercaseSHA256(use.authorizationScopeFingerprintSHA256),
          isLowercaseSHA256(use.queryFingerprintSHA256),
          use.ordinal == expectedOrdinal,
          use.remainingUsesAfter == record.capability.maximumUses - expectedOrdinal,
          use.previousLineageSHA256 == expectedPrevious,
          reservations.insert(use.reservationID).inserted
        else {
          throw RuntimeCapabilityStoreError.storeCorrupted(
            "invalid lineage ordering for \(record.capability.capabilityID)")
        }
        let receiptMaterial = ReceiptMaterial(
          capabilityID: record.capability.capabilityID,
          ordinal: use.ordinal,
          reservationID: use.reservationID,
          jobID: use.jobID,
          consumedAtUTC: use.consumedAtUTC,
          operationReference: use.operationReference,
          effect: use.effect,
          targetStableIdentitySHA256: use.targetStableIdentitySHA256,
          bindingRevision: use.bindingRevision,
          materializedPlanDigest: use.materializedPlanDigest,
          authorizationScopeFingerprintSHA256: use.authorizationScopeFingerprintSHA256,
          queryFingerprintSHA256: use.queryFingerprintSHA256,
          remainingUsesAfter: use.remainingUsesAfter,
          previousLineageSHA256: use.previousLineageSHA256)
        guard digest(receiptMaterial) == use.receiptSHA256 else {
          throw RuntimeCapabilityStoreError.storeCorrupted(
            "invalid receipt digest for \(record.capability.capabilityID) use \(use.ordinal)")
        }
        var expectedOutcomePrevious = use.receiptSHA256
        var priorOutcome: RuntimeCapabilityUseOutcome = .pending
        for outcome in use.outcomes {
          let allowed =
            priorOutcome == .pending
            || (priorOutcome == .outcomeUnknown
              && (outcome.outcome == .confirmed || outcome.outcome == .safeToReflash))
          guard allowed,
            outcome.outcome != .pending,
            !outcome.jobID.isEmpty,
            outcome.jobID.count <= 160,
            outcome.previousRecordSHA256 == expectedOutcomePrevious
          else {
            throw RuntimeCapabilityStoreError.storeCorrupted(
              "invalid outcome transition for \(record.capability.capabilityID) use \(use.ordinal)")
          }
          let outcomeMaterial = OutcomeMaterial(
            capabilityID: record.capability.capabilityID,
            ordinal: use.ordinal,
            reservationID: use.reservationID,
            jobID: outcome.jobID,
            outcome: outcome.outcome.rawValue,
            terminalState: outcome.terminalState,
            recordedAtUTC: outcome.recordedAtUTC,
            previousRecordSHA256: outcome.previousRecordSHA256)
          guard digest(outcomeMaterial) == outcome.recordSHA256 else {
            throw RuntimeCapabilityStoreError.storeCorrupted(
              "invalid outcome digest for \(record.capability.capabilityID) use \(use.ordinal)")
          }
          priorOutcome = outcome.outcome
          expectedOutcomePrevious = outcome.recordSHA256
        }
        expectedPrevious = use.lineageTipSHA256
      }
    }
  }

  /// Writes the whole store out and starts a fresh ledger.
  ///
  /// The document and the ledger are only consistent together, so the ledger
  /// is emptied *after* the document that already contains its events is
  /// durable. A crash in between replays events the checkpoint already holds,
  /// which replay refuses as a duplicate reservation rather than applying
  /// twice — so the pair fails loudly instead of double-spending a use.
  private func persist(_ document: StoreDocument) throws {
    let encoder = CanonicalJSONEncoders.canonicalPretty()
    let data: Data
    do {
      data = try encoder.encode(document)
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure("cannot encode capability store: \(error)")
    }
    do {
      try DurableFileWriter.createOrReplaceAtomically(destination: documentURL, data: data)
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure(
        "cannot durably persist capability store: \(error)")
    }
    do {
      if FileManager.default.fileExists(atPath: ledgerURL.path) {
        try DurableFileWriter.createOrReplaceAtomically(destination: ledgerURL, data: Data())
      }
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure("cannot reset capability ledger: \(error)")
    }
    cachedDocument = document
    cachedCheckpointIdentity = StoreFileIdentity.of(documentURL)
    cachedLedgerIdentity = StoreFileIdentity.of(ledgerURL)
    appendedEventCount = 0
  }

  /// Records one lineage change by appending it, which is what keeps the cost
  /// of a use independent of how many uses came before it.
  private func appendEvent(
    _ event: StoredLedgerEvent, resultingIn document: StoreDocument
  ) throws {
    if appendedEventCount >= Self.checkpointEveryEvents {
      try persist(document)
      return
    }
    var line: Data
    do {
      line = try CanonicalJSONEncoders.canonical().encode(event)
    } catch {
      throw RuntimeCapabilityStoreError.ioFailure("cannot encode capability ledger event: \(error)")
    }
    line.append(0x0A)
    let existedBeforeOpen = FileManager.default.fileExists(atPath: ledgerURL.path)
    let descriptor = Darwin.open(
      ledgerURL.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else {
      throw RuntimeCapabilityStoreError.ioFailure("cannot open capability ledger")
    }
    defer { Darwin.close(descriptor) }
    do {
      try DurableFilePrimitives.writeAll(line, descriptor: descriptor, path: ledgerURL.path)
      // The use is authorized only once its record is on the platter. A use
      // that survived a crash unrecorded would be a use nothing accounted for.
      try DurableFilePrimitives.fullSync(descriptor, path: ledgerURL.path)
      if !existedBeforeOpen {
        try DurableFilePrimitives.syncDirectory(directoryURL)
      }
    } catch {
      // The append may have landed partially. Drop the in-memory document so
      // the next call rebuilds from what is actually on disk.
      cachedDocument = nil
      throw RuntimeCapabilityStoreError.ioFailure(
        "cannot durably append to capability ledger: \(error)")
    }
    cachedDocument = document
    cachedLedgerIdentity = StoreFileIdentity.of(ledgerURL)
    appendedEventCount += 1
  }

  private func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
    let fd = open(lockURL.path, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw RuntimeCapabilityStoreError.ioFailure("cannot open capability store lock")
    }
    defer { close(fd) }
    while true {
      if flock(fd, LOCK_EX) == 0 { break }
      if errno == EINTR { continue }
      throw RuntimeCapabilityStoreError.ioFailure("cannot acquire capability store lock")
    }
    defer { flock(fd, LOCK_UN) }
    return try body()
  }

  /// A null publication audit must prove this Job consumed no use, including an
  /// append whose durable bytes survived an error before Job persistence.
  /// Inspects only an already-existing capability store without creating or
  /// repairing any file; a torn ledger tail cannot prove absence.
  package static func provesUnconsumedJob(
    jobDirectory: URL, jobID: String
  ) throws -> Bool {
    func refused() -> RuntimeCapabilityStoreError {
      .storeCorrupted("pre-consume capability history is unproved")
    }
    let jobsDir = jobDirectory.deletingLastPathComponent()
    guard jobDirectory.lastPathComponent == jobID,
      jobsDir.lastPathComponent == "jobs"
    else { throw refused() }
    let capabilitiesDir = jobsDir.deletingLastPathComponent()
      .appending(path: "capabilities", directoryHint: .isDirectory)
    var dirStat = stat()
    guard lstat(capabilitiesDir.path, &dirStat) == 0,
      dirStat.st_mode & S_IFMT == S_IFDIR
    else { throw refused() }
    let lockURL = capabilitiesDir.appending(path: ".runtime-capabilities.lock")
    let lockFD = open(lockURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard lockFD >= 0 else { throw refused() }
    defer { close(lockFD) }
    guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else { throw refused() }
    defer { flock(lockFD, LOCK_UN) }

    let checkpointURL = capabilitiesDir.appending(path: "runtime-capabilities.json")
    var checkpointStat = stat()
    guard lstat(checkpointURL.path, &checkpointStat) == 0,
      checkpointStat.st_mode & S_IFMT == S_IFREG,
      checkpointStat.st_size > 0, checkpointStat.st_size <= 16 * 1024 * 1024,
      let checkpointData = try? Data(contentsOf: checkpointURL)
    else { throw refused() }
    do {
      var duplicateValidator = StrictJSONDuplicateValidator(data: checkpointData)
      try duplicateValidator.validate()
    } catch { throw refused() }
    guard var document = try? JSONDecoder().decode(StoreDocument.self, from: checkpointData),
      document.schemaVersion == StoreDocument.currentSchemaVersion
    else { throw refused() }

    let ledgerURL = capabilitiesDir.appending(path: "runtime-capabilities.ledger")
    var ledgerStat = stat()
    if lstat(ledgerURL.path, &ledgerStat) == 0 {
      guard ledgerStat.st_mode & S_IFMT == S_IFREG,
        ledgerStat.st_size <= 64 * 1024 * 1024,
        let ledgerData = try? Data(contentsOf: ledgerURL)
      else { throw refused() }
      if !ledgerData.isEmpty {
        guard ledgerData.last == 0x0A else { throw refused() }
        for slice in ledgerData.split(separator: 0x0A, omittingEmptySubsequences: true) {
          let lineData = Data(slice)
          do {
            var validator = StrictJSONDuplicateValidator(data: lineData)
            try validator.validate()
          } catch { throw refused() }
          guard let event = try? JSONDecoder().decode(StoredLedgerEvent.self, from: lineData)
          else { throw refused() }
          switch event.kind {
          case "consumed":
            guard let consumption = event.consumption,
              let index = document.records.firstIndex(where: {
                $0.capability.capabilityID == event.capabilityID
              })
            else { throw refused() }
            document.records[index].consumptions.append(consumption)
          case "outcome":
            guard let reservationID = event.reservationID,
              let outcome = event.outcome,
              let index = document.records.firstIndex(where: {
                $0.capability.capabilityID == event.capabilityID
              }),
              let useIndex = document.records[index].consumptions.firstIndex(where: {
                $0.reservationID == reservationID
              })
            else { throw refused() }
            document.records[index].consumptions[useIndex].outcomes.append(outcome)
          default:
            throw refused()
          }
        }
      }
    } else if errno != ENOENT {
      throw refused()
    }
    return document.records.allSatisfy { record in
      record.consumptions.allSatisfy { $0.jobID != jobID }
    }
  }
}

private enum SHA256Digest {
  static func hex(of data: Data) -> String {
    SHA256Hex.string(of: data)
  }
}
