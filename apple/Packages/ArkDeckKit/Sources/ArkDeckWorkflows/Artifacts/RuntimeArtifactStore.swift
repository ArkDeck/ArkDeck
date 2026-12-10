// Unified runtime artifact model (CHG-2026-049, T14).
//
// Every product of a runtime job - device facts, HiLog, UI dumps, traces,
// reports - lands here with the same identity, metadata and lifecycle.
// Two structural properties matter most:
//
//   * Artifact IDs bind the job, declared product name and content digest.
//     The on-disk name is that ID, so caller-provided names never become
//     paths and one declared product cannot overwrite another.
//   * A missing product is a first-class recorded status, not an absence.
//     Callers read per-artifact status, so "the trace failed" can never be
//     laundered into overall success.

import ArkDeckCore
import CryptoKit
import Darwin
import Foundation

public enum RuntimeArtifactError: Error, Equatable, Sendable {
  case ioFailure(String)
  case indexCorrupted(String)
  case artifactNotFound(String)
  case quotaExceeded(requestedBytes: Int, remainingBytes: Int)
  case sensitiveAccessRequiresOptIn(String)
  case exportDestinationRejected(String)
  case artifactConflict(String)
  case evidenceVerificationFailed(String)
}

public enum ArtifactStatus: Sendable, Equatable, Codable {
  case published
  case missing(reason: String)
  case truncated(atBytes: Int)

  public var isPublished: Bool {
    if case .published = self { return true }
    return false
  }
}

public struct ArtifactBindingSnapshot: Sendable, Equatable, Codable {
  public let targetID: String
  public let bindingRevision: Int?
  public let stableIdentitySHA256: String?

  public init(targetID: String, bindingRevision: Int?, stableIdentitySHA256: String?) {
    self.targetID = targetID
    self.bindingRevision = bindingRevision
    self.stableIdentitySHA256 = stableIdentitySHA256
  }
}

public struct ArtifactRetention: Sendable, Equatable, Codable {
  public let retentionClass: CatalogArtifactRetentionClass
  public let deadlineUTC: String?
  public let pinned: Bool

  public init(
    retentionClass: CatalogArtifactRetentionClass, deadlineUTC: String?, pinned: Bool = false
  ) {
    self.retentionClass = retentionClass
    self.deadlineUTC = deadlineUTC
    self.pinned = pinned
  }
}

/// When the step that produced an artifact was actually reaching the device.
///
/// A screenshot is the case that needs this: the design asks for the moment
/// the shutter opened, and the host cannot observe that moment. What it can
/// observe is the interval it was dispatching in, and the shutter opened
/// somewhere inside it. Recording the interval is the honest form; recording a
/// point would be inventing a precision nobody measured.
///
/// Both ends are host time at whatever resolution the runtime's clock offers.
public struct ArtifactObservationWindow: Sendable, Equatable, Codable {
  public let startUTC: String
  public let endUTC: String

  public init(startUTC: String, endUTC: String) {
    self.startUTC = startUTC
    self.endUTC = endUTC
  }

  /// How wide the uncertainty is. A reader comparing this against a rule
  /// measured in milliseconds needs to know when the window is wider than the
  /// rule, because then the rule cannot decide anything.
  public var widthMs: Int? {
    guard let start = ISO8601Timestamps.parse(startUTC),
      let end = ISO8601Timestamps.parse(endUTC)
    else { return nil }
    return Int((end.timeIntervalSince(start) * 1000).rounded())
  }
}

public struct RuntimeArtifactMetadata: Sendable, Equatable, Codable {
  public let artifactID: String
  public let jobID: String
  public let sessionID: String
  public let stepID: String
  public let name: String
  public let mediaType: String
  public let byteCount: Int
  public let sha256: String
  public let createdAtUTC: String
  public let providerID: String
  public let sourceOperation: String
  public let bindingSnapshot: ArtifactBindingSnapshot
  public let privacy: CatalogArtifactPrivacy
  public private(set) var retention: ArtifactRetention
  public let status: ArtifactStatus
  public let redactionApplied: Bool
  package var derivation: RuntimeArtifactDerivation? = nil
  /// When the producing step was reaching the device. Absent for products no
  /// step observed, such as the ones finalization composes.
  public var observationWindow: ArtifactObservationWindow? = nil
}

extension RuntimeArtifactMetadata {
  fileprivate func replacingRetention(_ value: ArtifactRetention) -> Self {
    var copy = self; copy.retention = value; return copy
  }
}

package struct RuntimeArtifactDerivation: Sendable, Equatable, Codable {
  package let analyzerRef: String
  package let analyzerVersion: String
  package let sourceArtifactID: String
  package let sourceSHA256: String
  package let sourceByteCount: Int
  package let toolSHA256: String
  package let parserSHA256: String
  package let parserVersion: String
  package let parserUpstreamRevision: String
  package let parserBuildRecipeVersion: String
  package let parserAdapterVersion: String
  package let schemaAdapterVersion: String
  package let indexSchemaVersion: Int
  package let timeoutMs: Int
  package let maxRows: Int
  package let maxEvents: Int
  package let maxOutputBytes: Int
  package let requestCommand: String?
  package let requestKind: String?
  package let requestTimestampNs: Int64?
  package let requestStartNs: Int64?
  package let requestEndNs: Int64?
  package let requestProcessKey: Int64?
  package let requestPID: Int64?
  package let requestThreadKey: Int64?
  package let requestTID: Int64?
  package let requestThresholdNs: Int64?
  package let requestLimit: Int?

  package init(
    analyzerRef: String, analyzerVersion: String,
    sourceArtifactID: String, sourceSHA256: String, sourceByteCount: Int,
    toolSHA256: String, parserSHA256: String, parserVersion: String,
    parserUpstreamRevision: String, parserBuildRecipeVersion: String,
    parserAdapterVersion: String, schemaAdapterVersion: String,
    indexSchemaVersion: Int, timeoutMs: Int, maxRows: Int, maxEvents: Int,
    maxOutputBytes: Int, requestCommand: String? = nil, requestKind: String? = nil,
    requestTimestampNs: Int64? = nil, requestStartNs: Int64? = nil,
    requestEndNs: Int64? = nil, requestProcessKey: Int64? = nil,
    requestPID: Int64? = nil, requestThreadKey: Int64? = nil,
    requestTID: Int64? = nil, requestThresholdNs: Int64? = nil,
    requestLimit: Int? = nil
  ) {
    self.analyzerRef = analyzerRef
    self.analyzerVersion = analyzerVersion
    self.sourceArtifactID = sourceArtifactID
    self.sourceSHA256 = sourceSHA256
    self.sourceByteCount = sourceByteCount
    self.toolSHA256 = toolSHA256
    self.parserSHA256 = parserSHA256
    self.parserVersion = parserVersion
    self.parserUpstreamRevision = parserUpstreamRevision
    self.parserBuildRecipeVersion = parserBuildRecipeVersion
    self.parserAdapterVersion = parserAdapterVersion
    self.schemaAdapterVersion = schemaAdapterVersion
    self.indexSchemaVersion = indexSchemaVersion
    self.timeoutMs = timeoutMs
    self.maxRows = maxRows
    self.maxEvents = maxEvents
    self.maxOutputBytes = maxOutputBytes
    self.requestCommand = requestCommand
    self.requestKind = requestKind
    self.requestTimestampNs = requestTimestampNs
    self.requestStartNs = requestStartNs
    self.requestEndNs = requestEndNs
    self.requestProcessKey = requestProcessKey
    self.requestPID = requestPID
    self.requestThreadKey = requestThreadKey
    self.requestTID = requestTID
    self.requestThresholdNs = requestThresholdNs
    self.requestLimit = requestLimit
  }
}

public struct RuntimeVerifiedArtifactEvidence: Sendable, Equatable, Codable {
  public let reference: String
  public let sha256: String
  public let jobID: String
  public let targetID: String
  public let bindingRevision: Int?
  public let stableIdentitySHA256: String?
  public let providerID: String
  public let byteCount: Int

  public init(
    reference: String,
    sha256: String,
    jobID: String,
    targetID: String,
    bindingRevision: Int?,
    stableIdentitySHA256: String?,
    providerID: String,
    byteCount: Int
  ) {
    self.reference = reference
    self.sha256 = sha256
    self.jobID = jobID
    self.targetID = targetID
    self.bindingRevision = bindingRevision
    self.stableIdentitySHA256 = stableIdentitySHA256
    self.providerID = providerID
    self.byteCount = byteCount
  }
}

/// Process-local counters for the Artifact payload verification path. They are
/// deliberately not durable evidence: their only job is to make a regression
/// from identity checks back to repeated full-file hashing measurable in
/// contract tests and host profiling.
package struct RuntimeArtifactVerificationMetrics: Sendable, Equatable {
  package let fullHashPasses: Int
  package let fullHashBytes: UInt64
  package let fullHashDurationNanoseconds: UInt64
  package let sealedIdentityHits: Int
}

/// The exact inode facts established after a complete payload hash. A cache
/// hit is useful only while the file remains a private, read-only regular file
/// with this identity; chmod, replacement and content writes all change one of
/// these fields and force a new full hash.
private struct ArtifactPayloadFingerprint: Codable, Equatable {
  let device: UInt64
  let inode: UInt64
  let byteCount: Int64
  let owner: UInt32
  let mode: UInt32
  let linkCount: UInt64
  let modifiedSeconds: Int64
  let modifiedNanoseconds: Int64
  let changedSeconds: Int64
  let changedNanoseconds: Int64
  let createdSeconds: Int64
  let createdNanoseconds: Int64

  init(_ value: stat) {
    device = UInt64(value.st_dev)
    inode = UInt64(value.st_ino)
    byteCount = Int64(value.st_size)
    owner = UInt32(value.st_uid)
    mode = UInt32(value.st_mode)
    linkCount = UInt64(value.st_nlink)
    modifiedSeconds = Int64(value.st_mtimespec.tv_sec)
    modifiedNanoseconds = Int64(value.st_mtimespec.tv_nsec)
    changedSeconds = Int64(value.st_ctimespec.tv_sec)
    changedNanoseconds = Int64(value.st_ctimespec.tv_nsec)
    createdSeconds = Int64(value.st_birthtimespec.tv_sec)
    createdNanoseconds = Int64(value.st_birthtimespec.tv_nsec)
  }

  var isPrivateSealedRegularFile: Bool {
    mode & UInt32(S_IFMT) == UInt32(S_IFREG)
      && mode & 0o777 == 0o400
      && owner == UInt32(geteuid())
      && linkCount == 1
  }
}

private struct ArtifactPayloadVerificationRecord: Codable, Equatable {
  let artifactID: String
  let sha256: String
  let byteCount: Int
  let fingerprint: ArtifactPayloadFingerprint

  init(metadata: RuntimeArtifactMetadata, fingerprint: ArtifactPayloadFingerprint) {
    artifactID = metadata.artifactID
    sha256 = metadata.sha256
    byteCount = metadata.byteCount
    self.fingerprint = fingerprint
  }

  func matches(
    metadata: RuntimeArtifactMetadata,
    fingerprint current: ArtifactPayloadFingerprint
  ) -> Bool {
    artifactID == metadata.artifactID
      && sha256 == metadata.sha256
      && byteCount == metadata.byteCount
      && fingerprint == current
      && current.byteCount == Int64(metadata.byteCount)
      && current.isPrivateSealedRegularFile
  }
}

private struct ArtifactPayloadVerificationDocument: Codable {
  static let schemaVersion = "arkdeck-artifact-payload-verification/1"
  let schemaVersion: String
  let records: [ArtifactPayloadVerificationRecord]
  let recordsSHA256: String
}

private struct ArtifactIndexDocument: Codable, Equatable {
  static let currentSchemaVersion = "1.0.0"
  var schemaVersion: String
  var artifacts: [RuntimeArtifactMetadata]
}

/// Default redaction for text products. Deliberately conservative and
/// cheap: it removes the shapes that must never leave the host, and marks
/// that it ran so evidence can state it plainly.
public struct ArtifactRedactionPolicy: Sendable {
  public let homeDirectory: String

  public init(homeDirectory: String = NSHomeDirectory()) {
    self.homeDirectory = homeDirectory
  }

  private static let secretKeyPattern =
    "(?i)(token|secret|password|passwd|api[_-]?key|authorization)([\"'\\s:=]+)([^\\s\"',}]{6,})"

  package func redact(_ data: Data, mediaType: String) -> (data: Data, applied: Bool) {
    guard mediaType.hasPrefix("text/") || mediaType == "application/json",
      var text = String(data: data, encoding: .utf8)
    else {
      return (data, false)
    }
    let original = text
    if !homeDirectory.isEmpty {
      text = text.replacingOccurrences(of: homeDirectory, with: "<HOME>")
    }
    text = text.replacingOccurrences(
      of: Self.secretKeyPattern, with: "$1$2<REDACTED>", options: .regularExpression)
    let applied = text != original
    return (Data(text.utf8), applied)
  }
}

/// Storage quota. The rule is "refuse new work, never damage existing
/// artifacts": approaching the limit rejects a publication instead of
/// evicting something already recorded.
public struct ArtifactQuota: Sendable, Equatable {
  public let totalBytes: Int

  public init(totalBytes: Int = 8 * 1024 * 1024 * 1024) {
    self.totalBytes = totalBytes
  }
}

public struct ArtifactRetentionPolicy: Sendable, Equatable {
  public let defaultLifetimeSeconds: TimeInterval
  public let shortLivedLifetimeSeconds: TimeInterval

  public init(
    defaultLifetimeSeconds: TimeInterval = 7 * 24 * 60 * 60,
    shortLivedLifetimeSeconds: TimeInterval = 24 * 60 * 60
  ) {
    self.defaultLifetimeSeconds = defaultLifetimeSeconds
    self.shortLivedLifetimeSeconds = shortLivedLifetimeSeconds
  }

  func retention(
    for retentionClass: CatalogArtifactRetentionClass,
    createdAtUTC: String
  ) throws -> ArtifactRetention {
    if retentionClass == .pinnedUntilVerified {
      return ArtifactRetention(
        retentionClass: retentionClass, deadlineUTC: nil, pinned: true)
    }
    let created = ISO8601Timestamps.parse(createdAtUTC)
    guard let created else {
      throw RuntimeArtifactError.ioFailure(
        "cannot derive retention from invalid UTC timestamp \(createdAtUTC)")
    }
    let lifetime =
      retentionClass == .shortLived
      ? shortLivedLifetimeSeconds : defaultLifetimeSeconds
    guard lifetime > 0 else {
      throw RuntimeArtifactError.ioFailure("artifact retention lifetime must be positive")
    }
    return ArtifactRetention(
      retentionClass: retentionClass,
      deadlineUTC: ISO8601Timestamps.string(from: created.addingTimeInterval(lifetime)),
      pinned: false)
  }
}

public struct RuntimeArtifactPublicationRequest: Sendable {
  public let jobID: String
  public let sessionID: String
  public let stepID: String
  public let name: String
  public let mediaType: String
  public let privacy: CatalogArtifactPrivacy
  public let retentionClass: CatalogArtifactRetentionClass
  public let sourceOperation: String
  public let providerID: String
  public let bindingSnapshot: ArtifactBindingSnapshot
  public let contents: Data
  package let derivation: RuntimeArtifactDerivation?
  /// The bytes have already passed a closed, path-free machine-envelope
  /// validator and are themselves the reviewed product. Generic text
  /// redaction must not rewrite them after their digest was attested.
  package let preservesValidatedMachineBytes: Bool
  package let observationWindow: ArtifactObservationWindow?

  public init(
    jobID: String, sessionID: String, stepID: String, name: String, mediaType: String,
    privacy: CatalogArtifactPrivacy, retentionClass: CatalogArtifactRetentionClass,
    sourceOperation: String, providerID: String, bindingSnapshot: ArtifactBindingSnapshot,
    contents: Data, observationWindow: ArtifactObservationWindow? = nil
  ) {
    self.observationWindow = observationWindow
    self.jobID = jobID
    self.sessionID = sessionID
    self.stepID = stepID
    self.name = name
    self.mediaType = mediaType
    self.privacy = privacy
    self.retentionClass = retentionClass
    self.sourceOperation = sourceOperation
    self.providerID = providerID
    self.bindingSnapshot = bindingSnapshot
    self.contents = contents
    self.derivation = nil
    self.preservesValidatedMachineBytes = false
  }

  package init(
    jobID: String, sessionID: String, stepID: String, name: String, mediaType: String,
    privacy: CatalogArtifactPrivacy, retentionClass: CatalogArtifactRetentionClass,
    sourceOperation: String, providerID: String, bindingSnapshot: ArtifactBindingSnapshot,
    contents: Data, derivation: RuntimeArtifactDerivation?,
    preservesValidatedMachineBytes: Bool = false,
    observationWindow: ArtifactObservationWindow? = nil
  ) {
    self.observationWindow = observationWindow
    self.jobID = jobID
    self.sessionID = sessionID
    self.stepID = stepID
    self.name = name
    self.mediaType = mediaType
    self.privacy = privacy
    self.retentionClass = retentionClass
    self.sourceOperation = sourceOperation
    self.providerID = providerID
    self.bindingSnapshot = bindingSnapshot
    self.contents = contents
    self.derivation = derivation
    self.preservesValidatedMachineBytes = preservesValidatedMachineBytes
  }
}

/// File-backed publication for inputs that are intentionally much larger
/// than an in-memory diagnostic product (for example a 733 MB flash
/// bundle). The caller supplies only a local staging file plus its already
/// declared immutable facts; the store re-opens it without following
/// symlinks, hashes it through the descriptor, and copies it into the
/// product-owned Artifact root.
public struct RuntimeArtifactFilePublicationRequest: Sendable {
  public let jobID: String
  public let sessionID: String
  public let stepID: String
  public let name: String
  public let mediaType: String
  public let privacy: CatalogArtifactPrivacy
  package let retentionClass: CatalogArtifactRetentionClass
  public let sourceOperation: String
  public let providerID: String
  package let bindingSnapshot: ArtifactBindingSnapshot
  package let sourceFileURL: URL
  package let expectedByteCount: Int
  package let expectedSHA256: String
  package let observationWindow: ArtifactObservationWindow?

  public init(
    jobID: String, sessionID: String, stepID: String, name: String, mediaType: String,
    privacy: CatalogArtifactPrivacy, retentionClass: CatalogArtifactRetentionClass,
    sourceOperation: String, providerID: String, bindingSnapshot: ArtifactBindingSnapshot,
    sourceFileURL: URL, expectedByteCount: Int, expectedSHA256: String,
    observationWindow: ArtifactObservationWindow? = nil
  ) {
    self.observationWindow = observationWindow
    self.jobID = jobID
    self.sessionID = sessionID
    self.stepID = stepID
    self.name = name
    self.mediaType = mediaType
    self.privacy = privacy
    self.retentionClass = retentionClass
    self.sourceOperation = sourceOperation
    self.providerID = providerID
    self.bindingSnapshot = bindingSnapshot
    self.sourceFileURL = sourceFileURL
    self.expectedByteCount = expectedByteCount
    self.expectedSHA256 = expectedSHA256
  }
}

/// File-backed publication for text and JSON products.  Unlike
/// `RuntimeArtifactFilePublicationRequest`, this path deliberately accepts
/// sensitive text: it redacts and hashes the source while streaming it to a
/// private staging file, then atomically publishes only the redacted bytes.
/// No expected digest is accepted because the immutable artifact identity is
/// derived from the post-redaction stream rather than the untrusted source.
public struct RuntimeArtifactTextFilePublicationRequest: Sendable {
  public let jobID: String
  public let sessionID: String
  public let stepID: String
  public let name: String
  public let mediaType: String
  public let privacy: CatalogArtifactPrivacy
  package let retentionClass: CatalogArtifactRetentionClass
  public let sourceOperation: String
  public let providerID: String
  package let bindingSnapshot: ArtifactBindingSnapshot
  package let sourceFileURL: URL

  public init(
    jobID: String, sessionID: String, stepID: String, name: String, mediaType: String,
    privacy: CatalogArtifactPrivacy, retentionClass: CatalogArtifactRetentionClass,
    sourceOperation: String, providerID: String, bindingSnapshot: ArtifactBindingSnapshot,
    sourceFileURL: URL
  ) {
    self.jobID = jobID
    self.sessionID = sessionID
    self.stepID = stepID
    self.name = name
    self.mediaType = mediaType
    self.privacy = privacy
    self.retentionClass = retentionClass
    self.sourceOperation = sourceOperation
    self.providerID = providerID
    self.bindingSnapshot = bindingSnapshot
    self.sourceFileURL = sourceFileURL
  }
}

public struct RuntimeArtifactLeaseResolution: Sendable, Equatable {
  package let artifactID: String
  package let fileURL: URL
  public let sha256: String
  public let byteCount: Int
  package let bindingSnapshot: ArtifactBindingSnapshot
  package let name: String
  package let sourceOperation: String
  package let providerID: String
  package let mediaType: String
  package let privacy: CatalogArtifactPrivacy

  public init(
    artifactID: String,
    fileURL: URL,
    sha256: String,
    byteCount: Int,
    bindingSnapshot: ArtifactBindingSnapshot,
    name: String = "",
    sourceOperation: String = "",
    providerID: String = "",
    mediaType: String = "",
    privacy: CatalogArtifactPrivacy = .standard
  ) {
    self.artifactID = artifactID
    self.fileURL = fileURL
    self.sha256 = sha256
    self.byteCount = byteCount
    self.bindingSnapshot = bindingSnapshot
    self.name = name
    self.sourceOperation = sourceOperation
    self.providerID = providerID
    self.mediaType = mediaType
    self.privacy = privacy
  }
}

/// Remote cleanup that failed is debt, never silence: it is recorded so a
/// later reconcile can settle it.
/// What a job left on the device and could not undo. The remote-path case
/// is the original; the bundle case is the same fact for an uninstall that
/// ran without taking effect (CHG-2026-049 r3). Both are recorded, queried
/// and settled through one ledger — the asymmetry between them was the
/// whole of D12.
public enum CleanupResidue: Sendable, Equatable {
  case remotePath(String)
  case installedBundle(String)

  /// Ledger key. The path case keeps the bare path so records written
  /// before r3 keep their identity; the bundle case is prefixed so a
  /// bundle can never collide with a path.
  public var identity: String {
    switch self {
    case .remotePath(let path): return path
    case .installedBundle(let bundle): return "bundle:\(bundle)"
    }
  }

  public var description: String {
    switch self {
    case .remotePath(let path): return "remote path \(path)"
    case .installedBundle(let bundle): return "installed bundle \(bundle)"
    }
  }
}

public struct CleanupDebtRecord: Sendable, Equatable, Codable {
  public let jobID: String
  public let stepID: String
  /// The path case's identity. Empty when the residue is not a path —
  /// kept under this name so records written before r3 decode unchanged.
  package let remotePath: String
  /// Set only for a bundle residue. Absent in every pre-r3 record, which
  /// is what makes those records decode as the path case.
  public var bundleName: String?
  public let reason: String
  package let recordedAtUTC: String
  package var settledAtUTC: String?
  package var retryAttemptStartedAtUTC: String?
  package var retryOutcomeUnknown: Bool?
  var persistedAction: PersistedTypedProviderAction?

  public var residue: CleanupResidue {
    if let bundleName { return .installedBundle(bundleName) }
    return .remotePath(remotePath)
  }

  public var identity: String { residue.identity }
}

public actor RuntimeArtifactStore {
  private static let maximumReadBytes = 4 * 1024 * 1024
  private static let payloadVerificationCacheName = ".payload-verification-v1.json"
  private static let maximumPayloadVerificationCacheBytes = 4 * 1024 * 1024

  private let rootURL: URL
  private let quota: ArtifactQuota
  private let redaction: ArtifactRedactionPolicy
  private let retentionPolicy: ArtifactRetentionPolicy
  private let nowUTC: @Sendable () -> String
  /// Quota usage is derived from durable indexes on first use, then updated
  /// only after an index mutation commits. A long-lived headless host can
  /// retain thousands of immutable jobs; rescanning every historical index
  /// for each small final Artifact made one diagnostics finalization take
  /// almost a minute. The cache is process-local (so restart always rebuilds
  /// from durable truth) and GC invalidates it before changing indexes.
  private var cachedIndexedBytes: Int?
  private var durableImportOwner: RuntimeImportStore?
  private let importFault: RuntimeImportStore.Fault
  private let exportFault: RuntimeArtifactExport.Fault
  private var importUses: [UUID: [RuntimeImportLeaseReference]] = [:]
  private var payloadVerificationsByJob: [String: [String: ArtifactPayloadVerificationRecord]]
  private var loadedPayloadVerificationJobs: Set<String>
  private var payloadVerificationMetrics: RuntimeArtifactVerificationMetrics

  public init(
    rootURL: URL, quota: ArtifactQuota = ArtifactQuota(),
    redaction: ArtifactRedactionPolicy = ArtifactRedactionPolicy(),
    retentionPolicy: ArtifactRetentionPolicy = ArtifactRetentionPolicy(),
    nowUTC: @escaping @Sendable () -> String
  ) throws {
    try self.init(rootURL: rootURL, quota: quota, redaction: redaction,
      retentionPolicy: retentionPolicy, importFault: { _ in }, nowUTC: nowUTC)
  }

  /// Fault points are available only to host-side crash fixtures, never RPC.
  package init(
    rootURL: URL,
    quota: ArtifactQuota = ArtifactQuota(),
    redaction: ArtifactRedactionPolicy = ArtifactRedactionPolicy(),
    retentionPolicy: ArtifactRetentionPolicy = ArtifactRetentionPolicy(),
    importFault: @escaping RuntimeImportStore.Fault,
    exportFault: @escaping RuntimeArtifactExport.Fault = { _ in },
    nowUTC: @escaping @Sendable () -> String
  ) throws {
    self.importFault = importFault
    self.exportFault = exportFault
    self.rootURL = rootURL
    self.quota = quota
    self.redaction = redaction
    self.retentionPolicy = retentionPolicy
    self.nowUTC = nowUTC
    self.cachedIndexedBytes = nil
    self.payloadVerificationsByJob = [:]
    self.loadedPayloadVerificationJobs = []
    self.payloadVerificationMetrics = RuntimeArtifactVerificationMetrics(
      fullHashPasses: 0, fullHashBytes: 0,
      fullHashDurationNanoseconds: 0, sealedIdentityHits: 0)
    do {
      try FileManager.default.createDirectory(
        at: rootURL, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try Self.requireDirectoryWithoutSymlink(rootURL, label: "artifact root")
    } catch {
      throw RuntimeArtifactError.ioFailure("cannot create artifact root: \(error)")
    }
  }

  package func verificationMetricsSnapshot() -> RuntimeArtifactVerificationMetrics {
    payloadVerificationMetrics
  }

  // MARK: - Publication

  public func publish(_ request: RuntimeArtifactPublicationRequest) throws
    -> RuntimeArtifactMetadata
  {
    let payload: Data
    let redacted: Bool
    if request.preservesValidatedMachineBytes {
      guard let derivation = request.derivation else {
        throw RuntimeArtifactError.evidenceVerificationFailed(
          "exact machine-byte publication lacks a closed ArkTrace derivation")
      }
      let isClosedArkTraceArtifact =
        (request.name == "trace-summary.json"
          && request.sourceOperation == AnalyzerProvider.traceSummary
          && derivation.analyzerRef == "trace-summary@1"
          && derivation.requestCommand == nil)
        || (request.name == "trace-analysis.json"
          && request.sourceOperation == AnalyzerProvider.traceAnalysis
          && derivation.analyzerRef == "trace-analysis@1"
          && derivation.requestCommand != nil
          && derivation.requestKind != nil)
      guard isClosedArkTraceArtifact,
        request.mediaType == "application/json"
      else {
        throw RuntimeArtifactError.evidenceVerificationFailed(
          "exact machine-byte publication lacks a closed ArkTrace derivation")
      }
      payload = request.contents
      redacted = false
    } else {
      (payload, redacted) = redaction.redact(
        request.contents, mediaType: request.mediaType)
    }
    let digest = SHA256Hex.string(of: payload)
    let identityInput = Data("\(request.jobID)\u{0}\(request.name)\u{0}\(digest)".utf8)
    let identity =
      SHA256Hex.string(of: identityInput)
    let artifactID = "ART-\(identity.prefix(32))"
    let createdAtUTC = nowUTC()
    let retention = try retentionPolicy.retention(
      for: request.retentionClass, createdAtUTC: createdAtUTC)
    var metadata = RuntimeArtifactMetadata(
      artifactID: artifactID,
      jobID: request.jobID,
      sessionID: request.sessionID,
      stepID: request.stepID,
      name: request.name,
      mediaType: request.mediaType,
      byteCount: payload.count,
      sha256: digest,
      createdAtUTC: createdAtUTC,
      providerID: request.providerID,
      sourceOperation: request.sourceOperation,
      bindingSnapshot: request.bindingSnapshot,
      privacy: request.privacy,
      retention: retention,
      status: .published,
      redactionApplied: redacted)
    metadata.derivation = request.derivation
    metadata.observationWindow = request.observationWindow

    let jobDirectory = try directory(for: request.jobID)
    let existing = try loadIndex(jobID: request.jobID).artifacts.first {
      $0.name == request.name
    }
    if let existing, existing.status.isPublished {
      guard
        existing.artifactID == artifactID,
        Self.sameImmutablePublication(existing, metadata)
      else {
        throw RuntimeArtifactError.artifactConflict(
          "artifact name \(request.name) is already bound to immutable metadata or bytes")
      }
      _ = try storedFileURL(for: existing)
      return existing
    }

    let destination = jobDirectory.appending(path: artifactID)
    let destinationExists = FileManager.default.fileExists(atPath: destination.path)
    if destinationExists {
      // Recover only an exact payload left between the durable data write
      // and index write. A pre-existing symlink or drifted file is poison.
      _ = try validateStoredPayload(metadata, at: destination)
    }
    let additionalBytes = destinationExists ? 0 : payload.count
    let used = try totalBytesUsed()
    guard used + additionalBytes <= quota.totalBytes else {
      // Refuse the new product; never evict an existing one to make room.
      throw RuntimeArtifactError.quotaExceeded(
        requestedBytes: additionalBytes, remainingBytes: max(0, quota.totalBytes - used))
    }

    // The on-disk name is the derived ID, so no caller-supplied string ever
    // reaches the filesystem path.
    if !destinationExists {
      try atomicWrite(payload, to: destination, directory: jobDirectory)
      _ = try validateStoredPayload(metadata, at: destination)
    }
    try upsert(metadata, jobID: request.jobID)
    cachedIndexedBytes = used + metadata.byteCount
    return metadata
  }

  /// Publishes a large binary without ever materializing the whole file as
  /// `Data`. Source identity is checked before and after both the hash pass
  /// and descriptor-to-descriptor copy. The destination is made visible
  /// only after its bytes are synchronized and its digest is confirmed.
  public func publishFile(
    _ request: RuntimeArtifactFilePublicationRequest
  ) throws -> RuntimeArtifactMetadata {
    try publishFile(request, validatedImport: false)
  }

  private func publishFile(
    _ request: RuntimeArtifactFilePublicationRequest, validatedImport: Bool
  ) throws -> RuntimeArtifactMetadata {
    guard request.sourceFileURL.isFileURL,
      request.sourceFileURL.path.hasPrefix("/"),
      request.expectedByteCount > 0,
      request.expectedSHA256.range(
        of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil,
      validatedImport || !request.mediaType.hasPrefix("text/"),
      validatedImport || request.mediaType != "application/json"
    else {
      throw RuntimeArtifactError.ioFailure(
        "file-backed publication requires an absolute binary file with exact size and SHA-256")
    }
    let sourceFD = Darwin.open(
      request.sourceFileURL.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard sourceFD >= 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot open file-backed Artifact source (errno \(errno))")
    }
    defer { Darwin.close(sourceFD) }
    var sourceBefore = stat()
    guard fstat(sourceFD, &sourceBefore) == 0,
      sourceBefore.st_mode & S_IFMT == S_IFREG,
      sourceBefore.st_size == Int64(request.expectedByteCount)
    else {
      throw RuntimeArtifactError.ioFailure(
        "file-backed Artifact source is not the declared regular file")
    }
    let digest = request.expectedSHA256

    let identityInput = Data(
      "\(request.jobID)\u{0}\(request.name)\u{0}\(digest)".utf8)
    let identity =
      SHA256Hex.string(of: identityInput)
    let artifactID = "ART-\(identity.prefix(32))"
    let createdAtUTC = nowUTC()
    let retention = try retentionPolicy.retention(
      for: request.retentionClass, createdAtUTC: createdAtUTC)
    var metadata = RuntimeArtifactMetadata(
      artifactID: artifactID,
      jobID: request.jobID,
      sessionID: request.sessionID,
      stepID: request.stepID,
      name: request.name,
      mediaType: request.mediaType,
      byteCount: request.expectedByteCount,
      sha256: digest,
      createdAtUTC: createdAtUTC,
      providerID: request.providerID,
      sourceOperation: request.sourceOperation,
      bindingSnapshot: request.bindingSnapshot,
      privacy: request.privacy,
      retention: retention,
      status: .published,
      redactionApplied: false)
    metadata.observationWindow = request.observationWindow

    let jobDirectory = try directory(for: request.jobID)
    if let existing = try loadIndex(jobID: request.jobID).artifacts.first(where: {
      $0.name == request.name
    }), existing.status.isPublished {
      guard
        existing.artifactID == artifactID,
        Self.sameImmutablePublication(existing, metadata)
      else {
        throw RuntimeArtifactError.artifactConflict(
          "artifact name \(request.name) is already bound to immutable metadata or bytes")
      }
      _ = try storedFileURL(for: existing)
      return existing
    }

    let destination = jobDirectory.appending(path: artifactID)
    let used = try totalBytesUsed()
    if FileManager.default.fileExists(atPath: destination.path) {
      _ = try validateStoredPayload(metadata, at: destination)
    } else {
      guard used + request.expectedByteCount <= quota.totalBytes else {
        throw RuntimeArtifactError.quotaExceeded(
          requestedBytes: request.expectedByteCount,
          remainingBytes: max(0, quota.totalBytes - used))
      }
      let fingerprint = try copyFileDescriptor(
        sourceFD, sourceBefore: sourceBefore, expectedSHA256: digest,
        expectedByteCount: request.expectedByteCount,
        destination: destination, directory: jobDirectory)
      rememberPayloadVerification(metadata, fingerprint: fingerprint)
    }
    try upsert(metadata, jobID: request.jobID)
    cachedIndexedBytes = used + metadata.byteCount
    return metadata
  }

  /// Streams a text or JSON source through the Runtime redaction policy.
  /// The source is never materialized as one `Data` value: each bounded
  /// chunk is transformed, hashed and written directly to a private staging
  /// inode.  The artifact ID is bound to those redacted bytes only.
  public func publishTextFile(
    _ request: RuntimeArtifactTextFilePublicationRequest
  ) throws -> RuntimeArtifactMetadata {
    guard request.sourceFileURL.isFileURL,
      request.sourceFileURL.path.hasPrefix("/"),
      request.mediaType.hasPrefix("text/") || request.mediaType == "application/json"
    else {
      throw RuntimeArtifactError.ioFailure(
        "text file publication requires an absolute text or JSON source")
    }
    let sourceFD = Darwin.open(
      request.sourceFileURL.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard sourceFD >= 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot open text Artifact source (errno \(errno))")
    }
    defer { Darwin.close(sourceFD) }
    var sourceBefore = stat()
    guard fstat(sourceFD, &sourceBefore) == 0,
      sourceBefore.st_mode & S_IFMT == S_IFREG
    else {
      throw RuntimeArtifactError.ioFailure("text Artifact source is not a regular file")
    }

    let jobDirectory = try directory(for: request.jobID)
    let temporary = jobDirectory.appending(
      path:
        ".tmp-redacted-\(UUID().uuidString.prefix(12).lowercased())")
    let temporaryFD = Darwin.open(
      temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard temporaryFD >= 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot create text Artifact staging file (errno \(errno))")
    }
    var temporaryIsOpen = true
    var temporaryPublished = false
    defer {
      if temporaryIsOpen { Darwin.close(temporaryFD) }
      if !temporaryPublished { _ = Darwin.unlink(temporary.path) }
    }

    let streamStarted = DispatchTime.now().uptimeNanoseconds
    let streamed = try streamRedactedText(
      sourceFD: sourceFD, sourceBefore: sourceBefore, destinationFD: temporaryFD,
      sourcePath: request.sourceFileURL.path)
    recordFullPayloadHash(
      byteCount: streamed.byteCount,
      durationNanoseconds: DispatchTime.now().uptimeNanoseconds - streamStarted)
    guard Darwin.fchmod(temporaryFD, 0o400) == 0,
      Darwin.fsync(temporaryFD) == 0
    else {
      throw RuntimeArtifactError.ioFailure(
        "cannot seal redacted Artifact staging file (errno \(errno))")
    }

    let identityInput = Data(
      "\(request.jobID)\u{0}\(request.name)\u{0}\(streamed.sha256)".utf8)
    let identity = SHA256Hex.string(of: identityInput)
    let createdAtUTC = nowUTC()
    let metadata = RuntimeArtifactMetadata(
      artifactID: "ART-\(identity.prefix(32))",
      jobID: request.jobID,
      sessionID: request.sessionID,
      stepID: request.stepID,
      name: request.name,
      mediaType: request.mediaType,
      byteCount: streamed.byteCount,
      sha256: streamed.sha256,
      createdAtUTC: createdAtUTC,
      providerID: request.providerID,
      sourceOperation: request.sourceOperation,
      bindingSnapshot: request.bindingSnapshot,
      privacy: request.privacy,
      retention: try retentionPolicy.retention(
        for: request.retentionClass, createdAtUTC: createdAtUTC),
      status: .published,
      redactionApplied: streamed.redactionApplied)

    if let existing = try loadIndex(jobID: request.jobID).artifacts.first(where: {
      $0.name == request.name
    }), existing.status.isPublished {
      guard
        existing.artifactID == metadata.artifactID,
        Self.sameImmutablePublication(existing, metadata)
      else {
        throw RuntimeArtifactError.artifactConflict(
          "artifact name \(request.name) is already bound to immutable metadata or bytes")
      }
      _ = try storedFileURL(for: existing)
      return existing
    }

    let destination = jobDirectory.appending(path: metadata.artifactID)
    let used = try totalBytesUsed()
    var publishedFingerprint: ArtifactPayloadFingerprint?
    if FileManager.default.fileExists(atPath: destination.path) {
      _ = try validateStoredPayload(metadata, at: destination)
    } else {
      guard used + streamed.byteCount <= quota.totalBytes else {
        throw RuntimeArtifactError.quotaExceeded(
          requestedBytes: streamed.byteCount, remainingBytes: max(0, quota.totalBytes - used))
      }
      guard Darwin.link(temporary.path, destination.path) == 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot publish redacted Artifact without overwrite (errno \(errno))")
      }
      guard Darwin.unlink(temporary.path) == 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot remove redacted Artifact staging link (errno \(errno))")
      }
      temporaryPublished = true
      var published = stat()
      guard fstat(temporaryFD, &published) == 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot inspect published redacted Artifact (errno \(errno))")
      }
      let fingerprint = ArtifactPayloadFingerprint(published)
      guard fingerprint.byteCount == Int64(streamed.byteCount),
        fingerprint.isPrivateSealedRegularFile
      else {
        throw RuntimeArtifactError.ioFailure(
          "published redacted Artifact is not a sealed private regular file")
      }
      publishedFingerprint = fingerprint
      let directoryFD = Darwin.open(
        jobDirectory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
      if directoryFD >= 0 {
        _ = Darwin.fsync(directoryFD)
        Darwin.close(directoryFD)
      }
    }
    guard Darwin.close(temporaryFD) == 0 else {
      temporaryIsOpen = false
      throw RuntimeArtifactError.ioFailure(
        "cannot close redacted Artifact staging file (errno \(errno))")
    }
    temporaryIsOpen = false
    if let publishedFingerprint {
      rememberPayloadVerification(metadata, fingerprint: publishedFingerprint)
    }
    try upsert(metadata, jobID: request.jobID)
    cachedIndexedBytes = used + metadata.byteCount
    return metadata
  }

  /// Records a declared-but-absent product. This is how a partial capture
  /// stays honest: the artifact exists in the index with a reason.
  public func recordMissing(
    jobID: String, sessionID: String, stepID: String, name: String, mediaType: String,
    privacy: CatalogArtifactPrivacy, retentionClass: CatalogArtifactRetentionClass,
    sourceOperation: String, providerID: String, bindingSnapshot: ArtifactBindingSnapshot,
    reason: String
  ) throws -> RuntimeArtifactMetadata {
    let missingIdentity =
      SHA256Hex.string(of: Data("\(jobID)\u{0}\(name)\u{0}missing".utf8))
    let createdAtUTC = nowUTC()
    let retention = try retentionPolicy.retention(
      for: retentionClass, createdAtUTC: createdAtUTC)
    let metadata = RuntimeArtifactMetadata(
      artifactID: "ART-MISSING-\(missingIdentity.prefix(32))",
      jobID: jobID, sessionID: sessionID, stepID: stepID, name: name, mediaType: mediaType,
      byteCount: 0, sha256: "", createdAtUTC: createdAtUTC, providerID: providerID,
      sourceOperation: sourceOperation, bindingSnapshot: bindingSnapshot, privacy: privacy,
      retention: retention,
      status: .missing(reason: reason), redactionApplied: false)
    try upsert(metadata, jobID: jobID)
    return metadata
  }

  // MARK: - Access (ID only)

  // MARK: - Protocol-2 tagged Artifact resources

  package func artifactInventory(owner: ArtifactOwnerReference, pageSize: Int, cursor: String?) throws -> JSONValue {
    guard (1...1000).contains(pageSize) else { throw AgentExecutionControlFailure("invalidInput", "invalid Artifact page size") }
    let imported = try importedOwner(owner)
    // Keep snapshots inside the already-private, non-Job Import metadata tree.
    // They never appear in Artifact quota inventory or Job history.
    _ = try imports()
    let pager = try RuntimeSnapshotPager(directory: rootURL.appending(path: ".imports-v1/artifact-snapshots"))
    return try pager.page(method: "artifact.list", filters: ["owner": owner.value], order: "createdAtDescArtifactIdAsc",
      pageSize: pageSize, cursor: cursor) {
      var rows: [ArtifactResourceProjection] = []
      var bytes = 0
      for metadata in try list(jobID: owner.id) {
        let value = try artifactProjection(metadata, owner: owner, imported: imported)
        bytes += try PortableCanonicalJSON.canonicalBytes(value).count
        guard bytes <= 16 * 1024 * 1024 else { throw AgentExecutionControlFailure("inputTooLarge", "Artifact inventory exceeds its snapshot bound") }
        rows.append(try ArtifactResourceProjection(value))
      }
      rows.sort { $0.createdAt == $1.createdAt ? $0.id.utf8.lexicographicallyPrecedes($1.id.utf8) : $0.createdAt > $1.createdAt }
      return rows.map(\.value)
    }
  }

  package func inspectArtifact(owner: ArtifactOwnerReference, artifactID: String) throws -> JSONValue {
    let imported = try importedOwner(owner)
    return try artifactProjection(inspect(jobID: owner.id, artifactID: artifactID), owner: owner, imported: imported)
  }

  private func importedOwner(_ owner: ArtifactOwnerReference) throws -> RuntimeImportRecord? {
    guard owner.kind == "import" else { return nil }
    return try inspectImport(id: owner.id)
  }

  private func artifactProjection(_ metadata: RuntimeArtifactMetadata, owner: ArtifactOwnerReference, imported: RuntimeImportRecord?) throws -> JSONValue {
    guard metadata.jobID == owner.id else { throw AgentExecutionControlFailure("recordUnreadable", "Artifact owner does not match its inventory") }
    if let imported {
      guard ["committed", "released"].contains(imported.state), case .object(let receipt)? = imported.receipt,
        receipt["artifactId"] == .string(metadata.artifactID), metadata.providerID == "host",
        metadata.sourceOperation == "artifact.import-" + imported.intent.kind, metadata.bindingSnapshot == imported.binding,
        metadata.sha256 == imported.intent.sha256, metadata.byteCount == imported.intent.byteCount,
        metadata.name == imported.intent.name else { throw AgentExecutionControlFailure("recordUnreadable", "Artifact does not match its committed Import owner") }
    }
    let status: String
    switch metadata.status { case .published: status = "published"; case .missing: status = "missing"; case .truncated: status = "truncated" }
    let lease: JSONValue = metadata.status.isPublished && imported?.state != "released"
      ? .string("lease-v1:\(owner.id):\(metadata.artifactID)") : .null
    let value: JSONValue = .object([
      "schemaVersion": .string("arkdeck.artifact/1"), "owner": owner.value,
      "artifactId": .string(metadata.artifactID), "name": .string(metadata.name), "mediaType": .string(metadata.mediaType),
      "privacy": .string(metadata.privacy.rawValue), "byteCount": .integer(Int64(metadata.byteCount)),
      "artifactDigest": metadata.sha256.isEmpty ? .null : .string(metadata.sha256), "status": .string(status), "lease": lease,
      "createdAtUtc": .string(metadata.createdAtUTC), "sourceOperation": .string(metadata.sourceOperation), "providerId": .string(metadata.providerID),
      "redactionApplied": .bool(metadata.redactionApplied),
      "binding": .object(["targetId": .string(metadata.bindingSnapshot.targetID),
        "bindingRevision": metadata.bindingSnapshot.bindingRevision.map { .integer(Int64($0)) } ?? .null,
        "stableIdentitySha256": metadata.bindingSnapshot.stableIdentitySHA256.map(JSONValue.string) ?? .null]),
      "retention": .object(["class": .string(metadata.retention.retentionClass.rawValue), "pinned": .bool(metadata.retention.pinned),
        "deadlineUtc": metadata.retention.deadlineUTC.map(JSONValue.string) ?? .null]),
      "observationWindow": metadata.observationWindow.map { .object(["startUtc": .string($0.startUTC), "endUtc": .string($0.endUTC)]) } ?? .null,
    ])
    _ = try ArtifactResourceProjection(value)
    return value
  }

  package func readArtifact(owner: ArtifactOwnerReference, artifactID: String, offset: Int, maximumBytes: Int, allowSensitive: Bool) throws -> JSONValue {
    guard offset >= 0, (1...ArtifactReadProjection.maximumBytes).contains(maximumBytes) else {
      throw AgentExecutionControlFailure("invalidInput", "Artifact range is outside its published bound")
    }
    let imported = try importedOwner(owner)
    let metadata = try inspect(jobID: owner.id, artifactID: artifactID)
    _ = try artifactProjection(metadata, owner: owner, imported: imported)
    guard offset <= metadata.byteCount else { throw AgentExecutionControlFailure("invalidInput", "Artifact offset exceeds its byte count") }
    guard metadata.status.isPublished else { throw AgentExecutionControlFailure("resourceNotFound", "Artifact has no published content") }
    guard metadata.privacy != .sensitive || allowSensitive else { throw RuntimeArtifactError.sensitiveAccessRequiresOptIn(artifactID) }
    let opened = try openVerifiedArtifact(metadata)
    defer { Darwin.close(opened.descriptor) }
    let count = min(maximumBytes, metadata.byteCount - offset)
    var bytes = Data(count: count)
    try bytes.withUnsafeMutableBytes { buffer in
      var consumed = 0
      while consumed < count {
        let n = pread(opened.descriptor, buffer.baseAddress!.advanced(by: consumed), count - consumed, off_t(offset + consumed))
        if n < 0, errno == EINTR { continue }
        guard n > 0 else { throw AgentExecutionControlFailure("artifactIntegrityFailed", "immutable Artifact range could not be read completely") }
        consumed += n
      }
    }
    try verifyOpenedArtifact(opened)
    let next = offset + bytes.count
    guard AgentExecutionIntent.validIdentifier(artifactID),
      SHA256Hex.isLowercaseSHA256(metadata.sha256)
    else {
      throw AgentExecutionControlFailure("recordUnreadable", "Artifact identity failed validation")
    }
    return .object(["artifactId": .string(artifactID), "artifactDigest": .string(metadata.sha256),
      "offset": .integer(Int64(offset)), "nextOffset": .integer(Int64(next)), "totalByteCount": .integer(Int64(metadata.byteCount)),
      "eof": .bool(next == metadata.byteCount), "byteCount": .integer(Int64(bytes.count)), "base64": .string(bytes.base64EncodedString())])
  }

  package func exportArtifact(owner: ArtifactOwnerReference, artifactID: String, destinationDirectory: URL, overwrite: Bool, allowSensitive: Bool) throws -> JSONValue {
    let imported = try importedOwner(owner)
    let metadata = try inspect(jobID: owner.id, artifactID: artifactID)
    _ = try artifactProjection(metadata, owner: owner, imported: imported)
    guard metadata.status.isPublished else { throw AgentExecutionControlFailure("resourceNotFound", "Artifact has no published content") }
    guard metadata.privacy != .sensitive || allowSensitive else { throw RuntimeArtifactError.sensitiveAccessRequiresOptIn(artifactID) }
    let opened = try openVerifiedArtifact(metadata)
    defer { Darwin.close(opened.descriptor) }
    return try RuntimeArtifactExport.run(metadata: metadata, owner: owner, source: opened.descriptor,
      destinationDirectory: destinationDirectory, protectedRoot: rootURL, overwrite: overwrite,
      fault: exportFault, verifySource: { try verifyOpenedArtifact(opened) })
  }

  private struct OpenedArtifact {
    let descriptor: Int32
    let url: URL
    let fingerprint: ArtifactPayloadFingerprint
  }

  private func openVerifiedArtifact(_ metadata: RuntimeArtifactMetadata) throws -> OpenedArtifact {
    let url = try storedFileURL(for: metadata)
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard descriptor >= 0 else { throw AgentExecutionControlFailure("artifactIntegrityFailed", "Artifact could not be opened") }
    do {
      var before = stat()
      guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
        before.st_size == metadata.byteCount, before.st_uid == geteuid(), before.st_nlink == 1 else {
        throw AgentExecutionControlFailure("artifactIntegrityFailed", "Artifact file identity drifted")
      }
      let fingerprint = ArtifactPayloadFingerprint(before)
      if cachedPayloadVerification(jobID: metadata.jobID, artifactID: metadata.artifactID)?.matches(metadata: metadata, fingerprint: fingerprint) != true {
        let hashed = try Self.sha256Hex(ofDescriptor: descriptor)
        guard hashed.0 == metadata.sha256, hashed.1 == metadata.byteCount else { throw AgentExecutionControlFailure("artifactIntegrityFailed", "Artifact digest drifted") }
      }
      let opened = OpenedArtifact(descriptor: descriptor, url: url, fingerprint: fingerprint)
      try verifyOpenedArtifact(opened)
      return opened
    } catch { Darwin.close(descriptor); throw error }
  }

  private func verifyOpenedArtifact(_ opened: OpenedArtifact) throws {
    var current = stat(); var named = stat()
    guard fstat(opened.descriptor, &current) == 0, lstat(opened.url.path, &named) == 0,
      ArtifactPayloadFingerprint(current) == opened.fingerprint, ArtifactPayloadFingerprint(named) == opened.fingerprint else {
      throw AgentExecutionControlFailure("artifactIntegrityFailed", "Artifact changed during content access")
    }
  }

  public func list(jobID: String) throws -> [RuntimeArtifactMetadata] {
    try loadIndex(jobID: jobID).artifacts
  }

  public func inspect(jobID: String, artifactID: String) throws -> RuntimeArtifactMetadata {
    guard
      let match = try loadIndex(jobID: jobID).artifacts.first(where: {
        $0.artifactID == artifactID
      })
    else {
      throw RuntimeArtifactError.artifactNotFound(artifactID)
    }
    return match
  }

  /// Re-hashes the immutable bytes immediately before evidence projection.
  /// Metadata alone is not sufficient: selected artifacts that are
  /// missing, truncated, moved or changed fail the whole evidence query
  /// closed. An optional product omitted by the persisted materialized
  /// request remains visible in the Artifact index but is not itself an
  /// evidence-bearing artifact.
  public func verifiedEvidenceArtifacts(
    jobID: String,
    intentionallyOmittedNames: Set<String> = []
  ) throws -> [RuntimeVerifiedArtifactEvidence] {
    let artifacts = try loadIndex(jobID: jobID).artifacts
    return try verifyEvidence(artifacts, jobID: jobID, intentionallyOmittedNames: intentionallyOmittedNames)
  }

  /// Capture the inventory and its byte receipts in one actor turn. The
  /// Runtime result must not combine a pre-publication list with receipts
  /// produced after another Artifact writer has changed that list.
  package func evidenceInventory(jobID: String, intentionallyOmittedNames: Set<String>) throws -> (
    metadata: [RuntimeArtifactMetadata], verified: [RuntimeVerifiedArtifactEvidence], integrityFailed: Bool
  ) {
    let metadata = try loadIndex(jobID: jobID).artifacts
    guard !metadata.isEmpty else { return ([], [], false) }
    do {
      return (metadata, try verifyEvidence(metadata, jobID: jobID, intentionallyOmittedNames: intentionallyOmittedNames), false)
    } catch { return (metadata, [], true) }
  }

  private func verifyEvidence(
    _ artifacts: [RuntimeArtifactMetadata], jobID: String, intentionallyOmittedNames: Set<String>
  ) throws -> [RuntimeVerifiedArtifactEvidence] {
    guard !artifacts.isEmpty else {
      throw RuntimeArtifactError.evidenceVerificationFailed(
        "job \(jobID) has no published artifact metadata")
    }
    let verified = try artifacts.compactMap { metadata -> RuntimeVerifiedArtifactEvidence? in
      switch metadata.status {
      case .published:
        break
      case .missing where intentionallyOmittedNames.contains(metadata.name):
        return nil
      case .missing, .truncated:
        throw RuntimeArtifactError.evidenceVerificationFailed(
          "artifact \(metadata.artifactID) is not published")
      }
      let url = try directory(for: jobID).appending(path: metadata.artifactID)
      guard FileManager.default.fileExists(atPath: url.path) else {
        throw RuntimeArtifactError.evidenceVerificationFailed(
          "artifact \(metadata.artifactID) bytes are missing")
      }
      let digest = try verifiedDigest(url: url, metadata: metadata)
      guard digest == metadata.sha256 else {
        throw RuntimeArtifactError.evidenceVerificationFailed(
          "artifact \(metadata.artifactID) bytes/hash metadata mismatch")
      }
      return RuntimeVerifiedArtifactEvidence(
        reference: "arkdeck-artifact://\(jobID)/\(metadata.artifactID)",
        sha256: digest,
        jobID: metadata.jobID,
        targetID: metadata.bindingSnapshot.targetID,
        bindingRevision: metadata.bindingSnapshot.bindingRevision,
        stableIdentitySHA256: metadata.bindingSnapshot.stableIdentitySHA256,
        providerID: metadata.providerID,
        byteCount: metadata.byteCount)
    }
    guard !verified.isEmpty else {
      throw RuntimeArtifactError.evidenceVerificationFailed(
        "job \(jobID) has no published evidence artifacts")
    }
    return verified
  }

  /// Verification is metadata-only even for a large trace/archive: bytes are
  /// hashed in bounded chunks and never returned or retained in one allocation.
  /// A symlink, replacement, append or concurrent rewrite cannot earn a verified
  /// receipt from bytes belonging to an unstable file.
  private func verifiedDigest(url: URL, metadata: RuntimeArtifactMetadata) throws -> String {
    func refused() -> RuntimeArtifactError { .evidenceVerificationFailed("artifact \(metadata.artifactID) has unreadable or unstable bytes") }
    let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard fd >= 0 else { throw refused() }
    defer { Darwin.close(fd) }
    var initial = stat()
    guard fstat(fd, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG,
      initial.st_uid == geteuid(), initial.st_nlink == 1,
      initial.st_mode & (S_IWGRP | S_IWOTH) == 0, metadata.byteCount >= 0,
      initial.st_size == metadata.byteCount else { throw refused() }
    var hasher = SHA256()
    var count = 0
    var buffer = [UInt8](repeating: 0, count: 1024 * 1024)
    while true {
      let n = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if n < 0, errno == EINTR { continue }
      guard n >= 0 else { throw refused() }
      if n == 0 { break }
      guard n <= metadata.byteCount - count else { throw refused() }
      buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0[..<n])) }
      count += n
    }
    var final = stat()
    var named = stat()
    guard count == metadata.byteCount, fstat(fd, &final) == 0, lstat(url.path, &named) == 0,
      final.st_dev == initial.st_dev, final.st_ino == initial.st_ino,
      named.st_mode & S_IFMT == S_IFREG, named.st_dev == initial.st_dev, named.st_ino == initial.st_ino,
      final.st_gen == initial.st_gen, final.st_size == initial.st_size, final.st_nlink == 1,
      final.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec, final.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec,
      final.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec, final.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec
    else { throw refused() }
    return SHA256Hex.hexString(hasher.finalize())
  }

  public func read(
    jobID: String, artifactID: String, offset: Int = 0,
    maximumBytes: Int = 1 << 20, allowSensitive: Bool = false
  ) throws -> Data {
    guard (1...Self.maximumReadBytes).contains(maximumBytes) else {
      throw RuntimeArtifactError.ioFailure(
        "artifact read bound must be 1...\(Self.maximumReadBytes) bytes")
    }
    let metadata = try inspect(jobID: jobID, artifactID: artifactID)
    guard offset >= 0, offset <= metadata.byteCount else {
      throw RuntimeArtifactError.ioFailure(
        "artifact read offset must be within 0...\(metadata.byteCount)")
    }
    guard metadata.status.isPublished else {
      throw RuntimeArtifactError.artifactNotFound(
        "\(artifactID) is recorded as \(metadata.status)")
    }
    guard metadata.privacy != .sensitive || allowSensitive else {
      throw RuntimeArtifactError.sensitiveAccessRequiresOptIn(artifactID)
    }
    let url = try storedFileURL(for: metadata)
    guard let handle = FileHandle(forReadingAtPath: url.path) else {
      throw RuntimeArtifactError.ioFailure("artifact bytes are missing for \(artifactID)")
    }
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    return (try? handle.read(upToCount: maximumBytes)) ?? Data()
  }

  public func export(
    jobID: String, artifactID: String, destinationDirectory: URL, allowSensitive: Bool = false
  ) throws -> URL {
    let metadata = try inspect(jobID: jobID, artifactID: artifactID)
    guard metadata.status.isPublished else {
      throw RuntimeArtifactError.artifactNotFound("\(artifactID) has no bytes to export")
    }
    guard metadata.privacy != .sensitive || allowSensitive else {
      throw RuntimeArtifactError.sensitiveAccessRequiresOptIn(artifactID)
    }
    var isDirectory: ObjCBool = false
    guard
      FileManager.default.fileExists(
        atPath: destinationDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue
    else {
      throw RuntimeArtifactError.exportDestinationRejected("destination must be a directory")
    }
    do {
      try Self.requireDirectoryWithoutSymlink(
        destinationDirectory, label: "export destination")
    } catch {
      throw RuntimeArtifactError.exportDestinationRejected(
        "destination must not be a symlink: \(error)")
    }
    // The exported file name comes from the recorded artifact name, with
    // any path separator stripped: a hostile catalog entry still cannot
    // escape the destination directory.
    let safeName = metadata.name.replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "..", with: "_")
    let destination = destinationDirectory.appending(path: "\(artifactID)-\(safeName)")
    guard !FileManager.default.fileExists(atPath: destination.path) else {
      throw RuntimeArtifactError.exportDestinationRejected(
        "refusing to overwrite \(destination.lastPathComponent)")
    }
    let source = try storedFileURL(for: metadata)
    try FileManager.default.copyItem(at: source, to: destination)
    return destination
  }

  /// Produces and resolves an ID-only Artifact lease. The reference carries
  /// no host path, and resolution revalidates index metadata plus the
  /// symlink-free immutable payload before returning a provider-only URL.
  public func leaseReference(jobID: String, artifactID: String) throws -> String {
    let metadata = try inspect(jobID: jobID, artifactID: artifactID)
    guard metadata.status.isPublished else {
      throw RuntimeArtifactError.artifactNotFound("\(artifactID) has no leaseable bytes")
    }
    _ = try storedFileURL(for: metadata)
    return "lease-v1:\(jobID):\(artifactID)"
  }

  public func resolveLease(_ reference: String) throws -> RuntimeArtifactLeaseResolution {
    let parts = reference.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0] == "lease-v1" else {
      throw RuntimeArtifactError.artifactNotFound("malformed Artifact lease")
    }
    let jobID = String(parts[1])
    let artifactID = String(parts[2])
    let metadata = try inspect(jobID: jobID, artifactID: artifactID)
    guard metadata.status.isPublished, metadata.sha256.count == 64 else {
      throw RuntimeArtifactError.artifactNotFound("Artifact lease is not readable")
    }
    if jobID.hasPrefix("imp-") {
      let owner = try imports().byID(jobID)
      guard owner.state == "committed", case .object(let receipt)? = owner.receipt,
        receipt["artifactId"] == .string(artifactID), metadata.bindingSnapshot == owner.binding,
        metadata.sha256 == owner.intent.sha256, metadata.byteCount == owner.intent.byteCount,
        metadata.name == owner.intent.name, metadata.sourceOperation == "artifact.import-" + owner.intent.kind else {
        throw RuntimeArtifactError.artifactNotFound("Import lease has no committed matching owner")
      }
    }
    let fileURL = try storedFileURL(for: metadata)
    return RuntimeArtifactLeaseResolution(
      artifactID: artifactID, fileURL: fileURL, sha256: metadata.sha256,
      byteCount: metadata.byteCount, bindingSnapshot: metadata.bindingSnapshot,
      name: metadata.name, sourceOperation: metadata.sourceOperation,
      providerID: metadata.providerID, mediaType: metadata.mediaType,
      privacy: metadata.privacy)
  }

  // MARK: - Durable imported inputs (not Jobs)

  private func imports() throws -> RuntimeImportStore {
    if let durableImportOwner { return durableImportOwner }
    let store = try RuntimeImportStore(directory: rootURL.appending(path: ".imports-v1"), fault: importFault)
    durableImportOwner = store
    return store
  }

  package func acquireImportInputs(_ references: [RuntimeImportLeaseReference]) throws -> RuntimeImportUseToken? {
    guard !references.isEmpty else { return nil }
    guard importUses.count < 1024 else { throw RuntimeJobEngineError.rejected(.conflict, "too many active input materializations") }
    try requireUsableImportInputs(references)
    let token = RuntimeImportUseToken(id: UUID(), references: references)
    importUses[token.id] = references
    return token
  }

  package func endImportUse(_ token: RuntimeImportUseToken) {
    guard importUses[token.id] == token.references else { return }
    importUses.removeValue(forKey: token.id)
  }

  private func requireUsableImportInputs(_ references: [RuntimeImportLeaseReference]) throws {
    for reference in references {
      do { _ = try resolveLease(reference.value) }
      catch {
        // This check always precedes Job admission. Admission failures are
        // not wrapped here: a SQLite failure may be ambiguous.
        throw RuntimeJobEngineError.rejected(.invalidInput,
          "Import input is released, missing or unreadable; use a valid committed import before submitting a new Job")
      }
    }
  }

  package func beginImport(
    _ intent: ArtifactImportIntent, binding: ArtifactBindingSnapshot, appOwned: Bool = false
  ) throws -> JSONValue {
    let record = try imports().begin(
      intent, binding: binding, now: nowUTC(), appOwned: appOwned)
    try finishImportReleaseIfNeeded(record)
    return record.projection
  }
  package func inspectImport(id: String? = nil, requestID: String? = nil) throws -> RuntimeImportRecord {
    guard (id == nil) != (requestID == nil) else { throw AgentExecutionControlFailure("invalidInput", "exactly one Import selector is required") }
    let store = try imports()
    let record: RuntimeImportRecord
    if let id { record = try store.byID(id) }
    else {
      guard let existing = try store.byRequest(requestID!) else { throw AgentExecutionControlFailure("resourceNotFound", "Import does not exist") }
      record = existing
    }
    try finishImportReleaseIfNeeded(record)
    return record
  }
  package func appendImport(id: String, generation: Int, offset: Int, chunk: Data, sha256: String) throws -> JSONValue {
    try imports().append(id: id, generation: generation, offset: offset, chunk: chunk, sha256: sha256, now: nowUTC()).projection
  }

  package func inspectImportReferences(
    id: String?, requestID: String?,
    jobs: @Sendable (String) throws -> [(id: String, outcomeUnknown: Bool)]
  ) throws -> JSONValue {
    let record = try inspectImport(id: id, requestID: requestID)
    let active = try jobs(record.importID)
    let holds = importUses.values.filter { $0.contains(where: { $0.importID == record.importID }) }.count
    let value: JSONValue = .object([
      "schemaVersion": .string("arkdeck.import-inspection/1"), "import": record.projection,
      "references": .object([
        "state": .string(active.isEmpty && holds == 0 ? "clear" : "referenced"),
        "activeJobIds": .array(active.map { .string($0.id) }),
        "outcomeUnknownJobIds": .array(active.filter(\.outcomeUnknown).map { .string($0.id) }),
        "activeMaterializationCount": .string(String(holds)),
      ]),
    ])
    _ = try ArtifactImportInspectionProjection(value)
    return value
  }
  package func abortImport(requestID: String, generation: Int) throws -> JSONValue {
    try imports().abort(requestID: requestID, generation: generation, now: nowUTC()).projection
  }
  package func listImports(_ fields: [String: JSONValue]) throws -> JSONValue {
    guard Set(fields.keys).isSubset(of: ["target", "state", "pageSize", "cursor"]) else {
      throw AgentExecutionControlFailure("invalidInput", "Import list options are closed")
    }
    var filters: [String: JSONValue] = [:]
    for name in ["target", "state"] {
      if let value = fields[name] {
        guard case .string(let text) = value, AgentExecutionIntent.validIdentifier(text),
          name != "state" || ["inProgress", "committing", "committed", "aborted", "released"].contains(text) else {
          throw AgentExecutionControlFailure("invalidInput", "Import filter is invalid")
        }
        filters[name] = value
      }
    }
    var size = 100
    if let value = fields["pageSize"] {
      guard case .integer(let count) = value, (1...1000).contains(count) else { throw AgentExecutionControlFailure("invalidInput", "invalid pageSize") }
      size = Int(count)
    }
    var cursor: String?
    if let value = fields["cursor"] {
      guard case .string(let text) = value, !text.isEmpty, text.utf8.count <= 2048 else { throw AgentExecutionControlFailure("invalidCursor", "invalid Import cursor") }
      cursor = text
    }
    let store = try imports()
    let pager = try RuntimeSnapshotPager(directory: rootURL.appending(path: ".imports-v1/snapshots"))
    return try pager.page(method: "artifact.import.list", filters: filters, order: "createdAtDescImportIdAsc", pageSize: size, cursor: cursor) {
      var captured: [(Date, String, JSONValue)] = []
      var total = 0
      try store.visit { record in
        guard filters["target"] == nil || filters["target"] == .string(record.intent.targetID),
          filters["state"] == nil || filters["state"] == .string(record.state) else { return }
        try store.recover(record)
        try finishImportReleaseIfNeeded(record)
        let projection = record.projection
        total += try PortableCanonicalJSON.canonicalBytes(projection).count
        guard total <= 16 * 1024 * 1024, let date = ISO8601Timestamps.parse(record.createdAtUTC) else {
          throw AgentExecutionControlFailure("operationUnavailable", "Import snapshot exceeds its storage bound; narrow the query")
        }
        captured.append((date, record.importID, projection))
      }
      captured.sort { $0.0 == $1.0 ? $0.1.utf8.lexicographicallyPrecedes($1.1.utf8) : $0.0 > $1.0 }
      return captured.map { $0.2 }
    }
  }

  /// Only the daemon's registered kind validator can supply this closure.
  /// No RPC accepts a local URL, publication descriptor or validation facts.
  /// Validation, commit intent, immutable publication and receipt persistence
  /// remain in one actor turn, so abort cannot interleave with publication.
  package func commitImport(
    id: String, generation: Int,
    validate: @Sendable (URL, RuntimeImportRecord) throws -> [String: JSONValue]
  ) throws -> JSONValue {
    let store = try imports()
    let original = try store.byID(id)
    if original.state == "committed", generation == original.generation || generation == original.generation - 1 { return original.projection }
    guard original.generation == generation, ["inProgress", "committing"].contains(original.state),
      original.nextOffset == original.intent.byteCount else { throw AgentExecutionControlFailure("resourceConflict", "Import is incomplete or no longer uploadable") }
    guard original.generation < Int.max else { throw AgentExecutionControlFailure("recordUnreadable", "Import generation is exhausted") }
    let file = try store.verifiedCompleteFile(original)
    var before = stat()
    guard lstat(file.path, &before) == 0 else { throw AgentExecutionControlFailure("recordUnreadable", "Import payload is unreadable") }
    // The durable commit intent certifies that format and binding checks ran
    // before publication. Recovery finishes that same publication even if a
    // target subsequently changes; consumers still enforce the pinned binding.
    let facts = try original.validation ?? validate(file, original)
    var after = stat()
    guard lstat(file.path, &after) == 0, Self.sameFileIdentityAndContent(before, after) else {
      throw AgentExecutionControlFailure("recordUnreadable", "Import payload changed during validation")
    }
    let record = try store.startCommit(id: id, generation: generation, validation: facts, now: nowUTC())
    let kind = record.intent.kind
    let media = kind == "hap" ? (record.intent.name.hasSuffix(".hsp") ? "application/vnd.openharmony.hsp" : "application/vnd.openharmony.hap")
      : kind == "keyboard-input" ? "application/vnd.arkdeck.keyboard-input+json"
      : kind == "workspace-patch" ? "text/x-diff" : kind == "native-library" ? "application/x-elf" : "application/gzip"
    // A patch or private keyboard input is exact input, not redacted diagnostic
    // text. Its privacy requires explicit sensitive read/export permission;
    // bytes never change.
    let privacy: CatalogArtifactPrivacy = ["workspace-patch", "keyboard-input"].contains(kind) ? .sensitive : .standard
    let metadata = try publishFile(.init(jobID: record.importID, sessionID: "import-" + record.importID,
      stepID: "import-" + kind, name: record.intent.name, mediaType: media, privacy: privacy,
      retentionClass: .pinnedUntilVerified, sourceOperation: "artifact.import-" + kind, providerID: "host",
      bindingSnapshot: record.binding, sourceFileURL: file, expectedByteCount: record.intent.byteCount,
      expectedSHA256: record.intent.sha256), validatedImport: true)
    let lease = try leaseReference(jobID: metadata.jobID, artifactID: metadata.artifactID)
    let receipt: JSONValue = .object(["schemaVersion": .string("arkdeck.import-receipt/1"),
      "importId": .string(record.importID), "importRequestId": .string(record.intent.importRequestID),
      "owner": .object(["kind": .string("import"), "id": .string(record.importID)]),
      "artifactId": .string(metadata.artifactID), "artifactDigest": .string(metadata.sha256),
      "byteCount": .string(String(metadata.byteCount)), "name": .string(metadata.name), "mediaType": .string(metadata.mediaType),
      "privacy": .string(metadata.privacy.rawValue), "targetId": .string(record.intent.targetID),
      "bindingRevision": .string(String(record.intent.bindingRevision)), "lease": .string(lease),
      "generation": .string(String(record.generation + 1)), "validation": .object(facts)])
    return try store.finishCommit(record, receipt: receipt, now: nowUTC()).projection
  }

  package func releaseImport(id: String, generation: Int, requireNoActiveJob: @Sendable (String) throws -> Void) throws -> JSONValue {
    let store = try imports()
    let record = try store.byID(id)
    if record.state == "released", generation == 2 {
      try finishImportReleaseIfNeeded(record)
      return record.releaseReceipt!
    }
    guard record.state == "committed", record.generation == generation,
      case .object(let receipt)? = record.receipt, case .string(let artifactID)? = receipt["artifactId"] else {
      throw AgentExecutionControlFailure("resourceConflict", "release requires the exact committed Import generation")
    }
    guard !importUses.values.contains(where: { $0.contains(where: { $0.importID == id }) }) else {
      throw AgentExecutionControlFailure("resourceConflict", "Import is still used by an active materialization")
    }
    // Acquire and release share this actor turn. Every new admission owns a
    // transient hold until its Job row is durable, so an in-flight admission
    // cannot slip between this check and lease closure. After a crash, the
    // durable Job inputs retain the reference without a second refcount.
    try requireNoActiveJob(id)
    let metadata = try inspect(jobID: id, artifactID: artifactID)
    guard metadata.providerID == "host", metadata.sourceOperation == "artifact.import-" + record.intent.kind,
      metadata.bindingSnapshot == record.binding, metadata.sha256 == record.intent.sha256,
      metadata.byteCount == record.intent.byteCount, metadata.retention.retentionClass == .pinnedUntilVerified,
      metadata.retention.pinned, metadata.retention.deadlineUTC == nil else {
      throw AgentExecutionControlFailure("resourceConflict", "Import retention or immutable identity does not permit release")
    }
    let now = nowUTC()
    let retention = try retentionPolicy.retention(for: .default, createdAtUTC: now)
    guard let deadline = retention.deadlineUTC else { throw AgentExecutionControlFailure("recordUnreadable", "Import release has no bounded retention policy") }
    let released = try store.release(id: id, generation: generation, deadline: deadline, now: now)
    try finishImportReleaseIfNeeded(released)
    return released.releaseReceipt!
  }

  /// The closed lease is the durable linearization point. Recovery only
  /// finishes its original bounded unpin; it never deletes Artifact bytes.
  private func finishImportReleaseIfNeeded(_ record: RuntimeImportRecord) throws {
    guard record.state == "released", let receipt = record.releaseReceipt else { return }
    let release = try ArtifactImportReleaseProjection(receipt)
    guard let metadata = try loadIndex(jobID: record.importID).artifacts.first(where: { $0.artifactID == release.artifactID }) else {
      // Retention may already have reclaimed the Artifact. The historical
      // release receipt stays idempotent and cannot recreate a pin or payload.
      return
    }
    guard metadata.jobID == record.importID, metadata.sourceOperation == "artifact.import-" + record.intent.kind,
      metadata.providerID == "host", metadata.sha256 == record.intent.sha256,
      metadata.bindingSnapshot == record.binding, metadata.byteCount == record.intent.byteCount else {
      throw AgentExecutionControlFailure("recordUnreadable", "released Import no longer matches its immutable Artifact")
    }
    let retention = ArtifactRetention(retentionClass: .default, deadlineUTC: release.deadline, pinned: false)
    if metadata.retention == retention { return }
    guard metadata.retention.retentionClass == .pinnedUntilVerified, metadata.retention.pinned,
      metadata.retention.deadlineUTC == nil else {
      throw AgentExecutionControlFailure("recordUnreadable", "Import release retention drifted")
    }
    try upsert(metadata.replacingRetention(retention), jobID: record.importID)
    try imports().afterImportUnpin()
  }

  // MARK: - Lifecycle

  /// The ceiling, so a caller can say how much room is left rather than only
  /// whether one particular request fits.
  public var quotaTotalBytes: Int { quota.totalBytes }

  public func preflightAdditionalBytes(_ requestedBytes: Int) throws {
    guard requestedBytes >= 0 else {
      throw RuntimeArtifactError.ioFailure("artifact preflight byte count must be nonnegative")
    }
    let used = try totalBytesUsed()
    guard requestedBytes <= quota.totalBytes - min(used, quota.totalBytes) else {
      throw RuntimeArtifactError.quotaExceeded(
        requestedBytes: requestedBytes,
        remainingBytes: max(0, quota.totalBytes - used))
    }
  }

  public func totalBytesUsed() throws -> Int {
    if let cachedIndexedBytes { return cachedIndexedBytes }
    var total = 0
    for entry in try jobDirectories() {
      let index = try loadIndex(jobID: entry.lastPathComponent)
      total += index.artifacts.filter { $0.status.isPublished }.reduce(0) {
        $0 + $1.byteCount
      }
    }
    cachedIndexedBytes = total
    return total
  }

  /// Collects artifacts whose retention has lapsed. Active jobs, actively
  /// leased artifacts (`"artifact-lease:<jobID>:<artifactID>"` or bare
  /// `<jobID>:<artifactID>`), and pinned artifacts are skipped - GC never
  /// removes something still referenced.
  public func collectGarbage(
    activeJobIDs: Set<String>,
    nowUTC currentUTC: String,
    leasedArtifacts: Set<String> = []
  ) throws -> [String] {
    var removed: [String] = []
    for entry in try jobDirectories() {
      let jobID = entry.lastPathComponent
      if activeJobIDs.contains(jobID) { continue }
      var index = try loadIndex(jobID: jobID)
      var kept: [RuntimeArtifactMetadata] = []
      var expiredEntries: [RuntimeArtifactMetadata] = []
      for metadata in index.artifacts {
        let expired = try Self.isExpired(
          deadlineUTC: metadata.retention.deadlineUTC, currentUTC: currentUTC)
        let isLeased =
          !leasedArtifacts.isEmpty
          && (leasedArtifacts.contains("artifact-lease:\(jobID):\(metadata.artifactID)")
            || leasedArtifacts.contains("\(jobID):\(metadata.artifactID)")
            || leasedArtifacts.contains(metadata.artifactID))
        if expired && !metadata.retention.pinned && !isLeased {
          expiredEntries.append(metadata)
        } else {
          kept.append(metadata)
        }
      }
      if kept.count != index.artifacts.count {
        // If persistence succeeds but a later unlink fails, the durable
        // indexes have already changed. Invalidating before that boundary
        // ensures the next quota check rebuilds the exact indexed total in
        // either outcome.
        cachedIndexedBytes = nil
        // Remove the index references first. A later unlink failure leaves
        // an unreferenced owned file, never an index that points at missing
        // evidence.
        index.artifacts = kept
        try persistIndex(index, jobID: jobID)
        for metadata in expiredEntries {
          if metadata.status.isPublished {
            do {
              try FileManager.default.removeItem(
                at: entry.appending(path: metadata.artifactID))
              forgetPayloadVerification(
                jobID: jobID, artifactID: metadata.artifactID)
            } catch {
              throw RuntimeArtifactError.ioFailure(
                "cannot collect \(metadata.artifactID): \(error)")
            }
          }
          removed.append(metadata.artifactID)
        }
      }
    }
    return removed
  }

  public func recordCleanupDebt(
    jobID: String, stepID: String, residue: CleanupResidue, reason: String,
    action: TypedProviderAction? = nil
  ) throws {
    let path: String
    let bundle: String?
    switch residue {
    case .remotePath(let remotePath):
      path = remotePath
      bundle = nil
    case .installedBundle(let bundleName):
      path = ""
      bundle = bundleName
    }
    var debts = try loadCleanupDebt()
    debts.append(
      CleanupDebtRecord(
        jobID: jobID, stepID: stepID, remotePath: path, bundleName: bundle,
        reason: reason,
        recordedAtUTC: nowUTC(), settledAtUTC: nil,
        retryAttemptStartedAtUTC: nil, retryOutcomeUnknown: nil,
        persistedAction: try action.map { try PersistedTypedProviderAction($0) }))
    try persistCleanupDebt(debts)
  }

  /// Only the predeclared compensation bookkeeping path uses this guard.
  /// Other cleanup callers retain the published append API above.
  package func recordCompensationCleanupDebt(
    jobID: String, stepID: String, residue: CleanupResidue, reason: String,
    action: TypedProviderAction
  ) throws {
    let persistedAction = try PersistedTypedProviderAction(action)
    if let existing = try loadCleanupDebt().first(where: { $0.jobID == jobID && $0.stepID == stepID }) {
      guard existing.identity == residue.identity, existing.persistedAction == persistedAction else {
        throw RuntimeArtifactError.ioFailure(
          "compensation debt differs from its original residue or exact typed action")
      }
      // A settled record remains proof of the original bookkeeping; a
      // restart must neither duplicate it nor resurrect it.
      return
    }
    try recordCleanupDebt(jobID: jobID, stepID: stepID, residue: residue, reason: reason, action: action)
  }

  public func recordCleanupDebt(
    jobID: String, stepID: String, remotePath: String, reason: String,
    action: TypedProviderAction? = nil
  ) throws {
    try recordCleanupDebt(
      jobID: jobID, stepID: stepID, residue: .remotePath(remotePath),
      reason: reason, action: action)
  }

  public func outstandingCleanupDebt() throws -> [CleanupDebtRecord] {
    try loadCleanupDebt().filter { $0.settledAtUTC == nil }
  }

  /// Includes settled records so restart bookkeeping can prove that a
  /// confirmed failed cleanup was already recorded without resurrecting it.
  package func cleanupDebtRecord(jobID: String, stepID: String) throws -> CleanupDebtRecord? {
    try loadCleanupDebt().first { $0.jobID == jobID && $0.stepID == stepID }
  }

  public func settleCleanupDebt(jobID: String, identity: String) throws {
    var debts = try loadCleanupDebt()
    for index in debts.indices
    where debts[index].jobID == jobID && debts[index].identity == identity
      && debts[index].settledAtUTC == nil
    {
      debts[index].settledAtUTC = nowUTC()
    }
    try persistCleanupDebt(debts)
  }

  func beginCleanupDebtRetry(jobID: String, identity: String) throws
    -> CleanupDebtRecord
  {
    var debts = try loadCleanupDebt()
    guard
      let index = debts.firstIndex(where: {
        $0.jobID == jobID && $0.identity == identity && $0.settledAtUTC == nil
      })
    else {
      throw RuntimeArtifactError.artifactNotFound("cleanup-debt:\(jobID):\(identity)")
    }
    guard debts[index].retryOutcomeUnknown != true,
      debts[index].retryAttemptStartedAtUTC == nil
    else {
      throw RuntimeArtifactError.ioFailure(
        "cleanup retry has an unknown outcome; mutation resend is forbidden")
    }
    debts[index].retryAttemptStartedAtUTC = nowUTC()
    try persistCleanupDebt(debts)
    return debts[index]
  }

  func completeCleanupDebtRetry(
    jobID: String, identity: String, outcomeUnknown: Bool
  ) throws {
    var debts = try loadCleanupDebt()
    guard
      let index = debts.firstIndex(where: {
        $0.jobID == jobID && $0.identity == identity && $0.settledAtUTC == nil
      })
    else {
      throw RuntimeArtifactError.artifactNotFound("cleanup-debt:\(jobID):\(identity)")
    }
    debts[index].retryOutcomeUnknown = outcomeUnknown
    if !outcomeUnknown {
      debts[index].retryAttemptStartedAtUTC = nil
    }
    try persistCleanupDebt(debts)
  }

  // MARK: - Internals

  private func cachedPayloadVerification(
    jobID: String, artifactID: String
  ) -> ArtifactPayloadVerificationRecord? {
    loadPayloadVerificationsIfNeeded(jobID: jobID)
    return payloadVerificationsByJob[jobID]?[artifactID]
  }

  private func rememberPayloadVerification(
    _ metadata: RuntimeArtifactMetadata,
    fingerprint: ArtifactPayloadFingerprint
  ) {
    guard fingerprint.isPrivateSealedRegularFile else { return }
    loadPayloadVerificationsIfNeeded(jobID: metadata.jobID)
    var records = payloadVerificationsByJob[metadata.jobID] ?? [:]
    records[metadata.artifactID] = ArtifactPayloadVerificationRecord(
      metadata: metadata, fingerprint: fingerprint)
    payloadVerificationsByJob[metadata.jobID] = records
    // The cache is an optimization. A read-only or full volume may still
    // resolve safely by hashing the payload again on the next access.
    try? persistPayloadVerifications(jobID: metadata.jobID, records: records)
  }

  private func forgetPayloadVerification(jobID: String, artifactID: String) {
    loadPayloadVerificationsIfNeeded(jobID: jobID)
    guard var records = payloadVerificationsByJob[jobID] else { return }
    records.removeValue(forKey: artifactID)
    payloadVerificationsByJob[jobID] = records
    try? persistPayloadVerifications(jobID: jobID, records: records)
  }

  private func loadPayloadVerificationsIfNeeded(jobID: String) {
    guard loadedPayloadVerificationJobs.insert(jobID).inserted else { return }
    let loaded = (try? loadPayloadVerifications(jobID: jobID)) ?? []
    payloadVerificationsByJob[jobID] = Dictionary(
      uniqueKeysWithValues: loaded.map { ($0.artifactID, $0) })
  }

  private func loadPayloadVerifications(
    jobID: String
  ) throws -> [ArtifactPayloadVerificationRecord] {
    let url = try directory(for: jobID).appending(
      path: Self.payloadVerificationCacheName)
    var pathMetadata = stat()
    guard lstat(url.path, &pathMetadata) == 0 else {
      if errno == ENOENT { return [] }
      throw RuntimeArtifactError.ioFailure(
        "cannot inspect Artifact verification cache (errno \(errno))")
    }
    let pathFingerprint = ArtifactPayloadFingerprint(pathMetadata)
    guard pathFingerprint.isPrivateSealedRegularFile,
      pathFingerprint.byteCount > 0,
      pathFingerprint.byteCount <= Int64(Self.maximumPayloadVerificationCacheBytes)
    else { return [] }

    let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { return [] }
    defer { Darwin.close(descriptor) }
    var openedMetadata = stat()
    guard fstat(descriptor, &openedMetadata) == 0,
      ArtifactPayloadFingerprint(openedMetadata) == pathFingerprint
    else { return [] }
    let data = try Self.readAll(
      from: descriptor, maximumBytes: Self.maximumPayloadVerificationCacheBytes,
      label: "Artifact verification cache")
    let document = try JSONDecoder().decode(
      ArtifactPayloadVerificationDocument.self, from: data)
    guard document.schemaVersion == ArtifactPayloadVerificationDocument.schemaVersion,
      document.recordsSHA256 == (try Self.payloadVerificationRecordsDigest(document.records))
    else { return [] }
    var identities = Set<String>()
    guard document.records.allSatisfy({ record in
      Self.isSafeArtifactID(record.artifactID)
        && record.sha256.range(
          of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
        && record.byteCount >= 0
        && record.fingerprint.isPrivateSealedRegularFile
        && identities.insert(record.artifactID).inserted
    }) else { return [] }
    return document.records
  }

  private func persistPayloadVerifications(
    jobID: String,
    records: [String: ArtifactPayloadVerificationRecord]
  ) throws {
    let ordered = records.values.sorted { $0.artifactID < $1.artifactID }
    let document = ArtifactPayloadVerificationDocument(
      schemaVersion: ArtifactPayloadVerificationDocument.schemaVersion,
      records: ordered,
      recordsSHA256: try Self.payloadVerificationRecordsDigest(ordered))
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(document)
    guard data.count <= Self.maximumPayloadVerificationCacheBytes else {
      throw RuntimeArtifactError.ioFailure("Artifact verification cache exceeded its bound")
    }
    let jobDirectory = try directory(for: jobID)
    let target = jobDirectory.appending(path: Self.payloadVerificationCacheName)
    let temporary = jobDirectory.appending(
      path: ".tmp-payload-verification-\(UUID().uuidString.prefix(12).lowercased())")
    let descriptor = Darwin.open(
      temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot create Artifact verification cache (errno \(errno))")
    }
    var isOpen = true
    defer {
      if isOpen { Darwin.close(descriptor) }
      _ = Darwin.unlink(temporary.path)
    }
    try Self.writeAll(data, to: descriptor, label: "Artifact verification cache")
    guard Darwin.fchmod(descriptor, 0o400) == 0,
      Darwin.fsync(descriptor) == 0
    else {
      throw RuntimeArtifactError.ioFailure(
        "cannot seal Artifact verification cache (errno \(errno))")
    }
    guard Darwin.close(descriptor) == 0 else {
      isOpen = false
      throw RuntimeArtifactError.ioFailure(
        "cannot close Artifact verification cache (errno \(errno))")
    }
    isOpen = false
    guard Darwin.rename(temporary.path, target.path) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot publish Artifact verification cache (errno \(errno))")
    }
    let directoryDescriptor = Darwin.open(
      jobDirectory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    if directoryDescriptor >= 0 {
      _ = Darwin.fsync(directoryDescriptor)
      Darwin.close(directoryDescriptor)
    }
  }

  private static func payloadVerificationRecordsDigest(
    _ records: [ArtifactPayloadVerificationRecord]
  ) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return SHA256Hex.string(of: try encoder.encode(records))
  }

  private static func readAll(
    from descriptor: Int32, maximumBytes: Int, label: String
  ) throws -> Data {
    guard Darwin.lseek(descriptor, 0, SEEK_SET) == 0 else {
      throw RuntimeArtifactError.ioFailure("cannot rewind \(label) (errno \(errno))")
    }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else {
        throw RuntimeArtifactError.ioFailure("cannot read \(label) (errno \(errno))")
      }
      if count == 0 { return result }
      guard result.count <= maximumBytes - count else {
        throw RuntimeArtifactError.ioFailure("\(label) exceeded its byte bound")
      }
      result.append(contentsOf: buffer[0..<count])
    }
  }

  private func recordFullPayloadHash(byteCount: Int, durationNanoseconds: UInt64) {
    payloadVerificationMetrics = RuntimeArtifactVerificationMetrics(
      fullHashPasses: payloadVerificationMetrics.fullHashPasses + 1,
      fullHashBytes: payloadVerificationMetrics.fullHashBytes + UInt64(max(0, byteCount)),
      fullHashDurationNanoseconds:
        payloadVerificationMetrics.fullHashDurationNanoseconds + durationNanoseconds,
      sealedIdentityHits: payloadVerificationMetrics.sealedIdentityHits)
  }

  private func recordSealedPayloadIdentityHit() {
    payloadVerificationMetrics = RuntimeArtifactVerificationMetrics(
      fullHashPasses: payloadVerificationMetrics.fullHashPasses,
      fullHashBytes: payloadVerificationMetrics.fullHashBytes,
      fullHashDurationNanoseconds: payloadVerificationMetrics.fullHashDurationNanoseconds,
      sealedIdentityHits: payloadVerificationMetrics.sealedIdentityHits + 1)
  }

  private func directory(for jobID: String) throws -> URL {
    // jobID comes from the engine (a UUID-derived identifier), never from
    // a client; still validated so a malformed one cannot walk the tree.
    guard !jobID.isEmpty, jobID.count <= 128,
      jobID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else {
      throw RuntimeArtifactError.ioFailure("malformed job identifier")
    }
    let url = rootURL.appending(path: jobID, directoryHint: .isDirectory)
    if FileManager.default.fileExists(atPath: url.path) {
      do {
        try Self.requireDirectoryWithoutSymlink(url, label: "artifact job directory")
      } catch {
        throw RuntimeArtifactError.ioFailure("\(error)")
      }
    } else {
      do {
        try FileManager.default.createDirectory(
          at: url, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        try Self.requireDirectoryWithoutSymlink(url, label: "artifact job directory")
      } catch {
        throw RuntimeArtifactError.ioFailure("cannot create artifact directory: \(error)")
      }
    }
    return url
  }

  private func indexURL(for jobID: String) throws -> URL {
    try directory(for: jobID).appending(path: "index.json")
  }

  private func loadIndex(jobID: String) throws -> ArtifactIndexDocument {
    let url = try indexURL(for: jobID)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return ArtifactIndexDocument(
        schemaVersion: ArtifactIndexDocument.currentSchemaVersion, artifacts: [])
    }
    do {
      try Self.requireRegularFileWithoutSymlink(url, label: "artifact index")
      let document = try JSONDecoder().decode(
        ArtifactIndexDocument.self, from: boundedIndexData(url))
      guard document.schemaVersion == ArtifactIndexDocument.currentSchemaVersion else {
        throw RuntimeArtifactError.indexCorrupted(
          "unsupported index schema \(document.schemaVersion)")
      }
      var artifactIDs = Set<String>()
      var names = Set<String>()
      for metadata in document.artifacts {
        guard metadata.jobID == jobID,
          Self.isSafeArtifactID(metadata.artifactID),
          artifactIDs.insert(metadata.artifactID).inserted,
          names.insert(metadata.name).inserted
        else {
          throw RuntimeArtifactError.indexCorrupted(
            "artifact index contains a foreign, unsafe or duplicate identity")
        }
        if metadata.status.isPublished {
          _ = try validateStoredPayload(
            metadata,
            at: url.deletingLastPathComponent()
              .appending(path: metadata.artifactID))
        }
      }
      return document
    } catch let error as RuntimeArtifactError {
      throw error
    } catch {
      throw RuntimeArtifactError.indexCorrupted("undecodable artifact index: \(error)")
    }
  }

  private func boundedIndexData(_ url: URL) throws -> Data {
    let fd = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw RuntimeArtifactError.indexCorrupted("artifact index cannot be opened") }
    defer { Darwin.close(fd) }
    let limit = 16 * 1024 * 1024
    var before = stat()
    guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
      before.st_size > 0, before.st_size <= limit else {
      throw RuntimeArtifactError.indexCorrupted("artifact index exceeds its read bound")
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0, data.count <= limit - count else { throw RuntimeArtifactError.indexCorrupted("artifact index read failed") }
      if count == 0 { break }
      data.append(contentsOf: buffer.prefix(count))
    }
    var after = stat()
    guard fstat(fd, &after) == 0, Self.sameFileIdentityAndContent(before, after), data.count == before.st_size else {
      throw RuntimeArtifactError.indexCorrupted("artifact index changed during read")
    }
    return data
  }

  private func upsert(_ metadata: RuntimeArtifactMetadata, jobID: String) throws {
    var index = try loadIndex(jobID: jobID)
    guard metadata.jobID == jobID, Self.isSafeArtifactID(metadata.artifactID) else {
      throw RuntimeArtifactError.indexCorrupted("artifact metadata identity is invalid")
    }
    if let existing = index.artifacts.first(where: { $0.name == metadata.name }),
      existing.artifactID != metadata.artifactID,
      existing.status.isPublished
    {
      throw RuntimeArtifactError.artifactConflict(
        "artifact name \(metadata.name) is already bound to immutable bytes")
    }
    index.artifacts.removeAll {
      $0.artifactID == metadata.artifactID || $0.name == metadata.name
    }
    index.artifacts.append(metadata)
    try persistIndex(index, jobID: jobID)
  }

  private func persistIndex(_ index: ArtifactIndexDocument, jobID: String) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    let data: Data
    do {
      data = try encoder.encode(index)
    } catch {
      throw RuntimeArtifactError.ioFailure("cannot encode artifact index: \(error)")
    }
    let directoryURL = try directory(for: jobID)
    try atomicWrite(data, to: try indexURL(for: jobID), directory: directoryURL)
  }

  private func cleanupDebtURL() -> URL {
    rootURL.appending(path: "cleanup-debt.json")
  }

  private func loadCleanupDebt() throws -> [CleanupDebtRecord] {
    let url = cleanupDebtURL()
    guard FileManager.default.fileExists(atPath: url.path) else { return [] }
    do {
      try Self.requireRegularFileWithoutSymlink(url, label: "cleanup debt ledger")
      return try JSONDecoder().decode([CleanupDebtRecord].self, from: Data(contentsOf: url))
    } catch {
      throw RuntimeArtifactError.indexCorrupted("undecodable cleanup debt ledger: \(error)")
    }
  }

  private func persistCleanupDebt(_ debts: [CleanupDebtRecord]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    let data: Data
    do {
      data = try encoder.encode(debts)
    } catch {
      throw RuntimeArtifactError.ioFailure("cannot encode cleanup debt ledger: \(error)")
    }
    if FileManager.default.fileExists(atPath: cleanupDebtURL().path) {
      try Self.requireRegularFileWithoutSymlink(
        cleanupDebtURL(), label: "cleanup debt ledger")
    }
    try atomicWrite(data, to: cleanupDebtURL(), directory: rootURL)
  }

  private func atomicWrite(_ data: Data, to destination: URL, directory: URL) throws {
    let temporary = directory.appending(
      path:
        ".tmp-\(UUID().uuidString.prefix(8).lowercased())")
    do {
      try data.write(to: temporary, options: [])
      let handle = try FileHandle(forWritingTo: temporary)
      try handle.synchronize()
      try handle.close()
      if FileManager.default.fileExists(atPath: destination.path) {
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
      } else {
        try FileManager.default.moveItem(at: temporary, to: destination)
      }
    } catch {
      try? FileManager.default.removeItem(at: temporary)
      throw RuntimeArtifactError.ioFailure("cannot persist artifact bytes: \(error)")
    }
    let directoryFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    if directoryFD >= 0 {
      _ = fsync(directoryFD)
      close(directoryFD)
    }
  }

  private func copyFileDescriptor(
    _ sourceFD: Int32,
    sourceBefore: stat,
    expectedSHA256: String,
    expectedByteCount: Int,
    destination: URL,
    directory: URL
  ) throws -> ArtifactPayloadFingerprint {
    guard Darwin.lseek(sourceFD, 0, SEEK_SET) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot rewind file-backed Artifact source (errno \(errno))")
    }
    let temporary = directory.appending(
      path:
        ".tmp-file-\(UUID().uuidString.prefix(12).lowercased())")
    let destinationFD = Darwin.open(
      temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard destinationFD >= 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot create file-backed Artifact destination (errno \(errno))")
    }
    var destinationIsOpen = true
    defer {
      if destinationIsOpen { Darwin.close(destinationFD) }
      _ = Darwin.unlink(temporary.path)
    }

    var hasher = SHA256()
    var copied = 0
    var buffer = [UInt8](repeating: 0, count: 1 << 20)
    let hashStarted = DispatchTime.now().uptimeNanoseconds
    while true {
      let count = Darwin.read(sourceFD, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot read file-backed Artifact source (errno \(errno))")
      }
      if count == 0 { break }
      copied += count
      buffer.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
        }
      }
      var offset = 0
      while offset < count {
        let written = buffer.withUnsafeBytes { bytes in
          Darwin.write(
            destinationFD, bytes.baseAddress!.advanced(by: offset), count - offset)
        }
        if written < 0, errno == EINTR { continue }
        guard written > 0 else {
          throw RuntimeArtifactError.ioFailure(
            "cannot write file-backed Artifact destination (errno \(errno))")
        }
        offset += written
      }
    }
    var sourceAfter = stat()
    let copiedDigest =
      SHA256Hex.hexString(hasher.finalize())
    recordFullPayloadHash(
      byteCount: copied,
      durationNanoseconds: DispatchTime.now().uptimeNanoseconds - hashStarted)
    guard copied == expectedByteCount,
      copiedDigest == expectedSHA256,
      fstat(sourceFD, &sourceAfter) == 0,
      Self.sameFileIdentityAndContent(sourceBefore, sourceAfter)
    else {
      throw RuntimeArtifactError.ioFailure(
        "file-backed Artifact source changed while being published")
    }
    guard Darwin.fchmod(destinationFD, 0o400) == 0,
      fsync(destinationFD) == 0
    else {
      throw RuntimeArtifactError.ioFailure(
        "cannot seal file-backed Artifact destination (errno \(errno))")
    }
    guard Darwin.link(temporary.path, destination.path) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot publish file-backed Artifact without overwrite (errno \(errno))")
    }
    guard Darwin.unlink(temporary.path) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot remove file-backed Artifact staging link (errno \(errno))")
    }
    var published = stat()
    guard fstat(destinationFD, &published) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot inspect published file-backed Artifact (errno \(errno))")
    }
    let fingerprint = ArtifactPayloadFingerprint(published)
    guard fingerprint.byteCount == Int64(expectedByteCount),
      fingerprint.isPrivateSealedRegularFile
    else {
      throw RuntimeArtifactError.ioFailure(
        "published file-backed Artifact is not a sealed private regular file")
    }
    Darwin.close(destinationFD)
    destinationIsOpen = false
    let directoryFD = Darwin.open(
      directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
    if directoryFD >= 0 {
      _ = Darwin.fsync(directoryFD)
      Darwin.close(directoryFD)
    }
    return fingerprint
  }

  private struct StreamedTextArtifact {
    let byteCount: Int
    let sha256: String
    let redactionApplied: Bool
  }

  private func streamRedactedText(
    sourceFD: Int32,
    sourceBefore: stat,
    destinationFD: Int32,
    sourcePath: String
  ) throws -> StreamedTextArtifact {
    var pipeline = StreamingTextArtifactRedactor(homeDirectory: redaction.homeDirectory)
    var hasher = SHA256()
    var byteCount = 0
    let bufferSize = 64 * 1024
    var input = [UInt8](repeating: 0, count: bufferSize)
    while true {
      let readCount = input.withUnsafeMutableBytes { buffer in
        Darwin.read(sourceFD, buffer.baseAddress, bufferSize)
      }
      if readCount < 0, errno == EINTR { continue }
      guard readCount >= 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot read text Artifact source (errno \(errno))")
      }
      if readCount == 0 { break }
      var output = Data()
      output.reserveCapacity(readCount)
      pipeline.consume(input[0..<readCount], into: &output)
      try Self.writeAll(output, to: destinationFD, label: "redacted Artifact staging file")
      byteCount += output.count
      hasher.update(data: output)
    }
    var finalOutput = Data()
    pipeline.finish(into: &finalOutput)
    try Self.writeAll(finalOutput, to: destinationFD, label: "redacted Artifact staging file")
    byteCount += finalOutput.count
    hasher.update(data: finalOutput)

    var sourceAfter = stat()
    guard fstat(sourceFD, &sourceAfter) == 0,
      Self.sameFileIdentityAndContent(sourceBefore, sourceAfter)
    else {
      throw RuntimeArtifactError.ioFailure(
        "text Artifact source changed while being redacted (\(sourcePath))")
    }
    return StreamedTextArtifact(
      byteCount: byteCount,
      sha256: SHA256Hex.hexString(hasher.finalize()),
      redactionApplied: pipeline.redactionApplied)
  }

  private static func writeAll(_ data: Data, to descriptor: Int32, label: String) throws {
    guard !data.isEmpty else { return }
    var offset = 0
    try data.withUnsafeBytes { buffer in
      while offset < data.count {
        let written = Darwin.write(
          descriptor, buffer.baseAddress!.advanced(by: offset), data.count - offset)
        if written < 0, errno == EINTR { continue }
        guard written > 0 else {
          throw RuntimeArtifactError.ioFailure("cannot write \(label) (errno \(errno))")
        }
        offset += written
      }
    }
  }

  private func storedFileURL(for metadata: RuntimeArtifactMetadata) throws -> URL {
    guard Self.isSafeArtifactID(metadata.artifactID) else {
      throw RuntimeArtifactError.indexCorrupted("unsafe artifact identifier in index")
    }
    let url = try directory(for: metadata.jobID).appending(path: metadata.artifactID)
    return try validateStoredPayload(metadata, at: url)
  }

  private func validateStoredPayload(
    _ metadata: RuntimeArtifactMetadata, at url: URL
  ) throws -> URL {
    let descriptor = Darwin.open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
      throw RuntimeArtifactError.indexCorrupted(
        "artifact payload is missing, linked or unreadable (errno \(errno))")
    }
    defer { Darwin.close(descriptor) }
    var before = stat()
    guard fstat(descriptor, &before) == 0,
      before.st_mode & S_IFMT == S_IFREG,
      before.st_size == Int64(metadata.byteCount)
    else {
      throw RuntimeArtifactError.indexCorrupted(
        "artifact payload type or size drifted")
    }
    let beforeFingerprint = ArtifactPayloadFingerprint(before)
    if let cached = cachedPayloadVerification(
      jobID: metadata.jobID, artifactID: metadata.artifactID),
      cached.matches(metadata: metadata, fingerprint: beforeFingerprint)
    {
      recordSealedPayloadIdentityHit()
      return url
    }

    let started = DispatchTime.now().uptimeNanoseconds
    let (digest, hashedBytes) = try Self.sha256Hex(ofDescriptor: descriptor)
    let duration = DispatchTime.now().uptimeNanoseconds - started
    recordFullPayloadHash(byteCount: hashedBytes, durationNanoseconds: duration)
    var after = stat()
    guard fstat(descriptor, &after) == 0,
      Self.sameFileIdentityAndContent(before, after),
      hashedBytes == metadata.byteCount,
      digest == metadata.sha256
    else {
      throw RuntimeArtifactError.indexCorrupted("artifact payload digest or identity drifted")
    }

    // Older stores published payloads as owner-writable files. They remain
    // readable, but cannot become cacheable until a complete hash has just
    // established their bytes and this exact descriptor is sealed. Failure to
    // chmod is an availability fallback, not permission to trust metadata: the
    // payload is accepted from this full hash and will be hashed again later.
    if ArtifactPayloadFingerprint(after).isPrivateSealedRegularFile
      || Darwin.fchmod(descriptor, 0o400) == 0
    {
      var sealed = stat()
      if fstat(descriptor, &sealed) == 0 {
        let fingerprint = ArtifactPayloadFingerprint(sealed)
        if fingerprint.isPrivateSealedRegularFile {
          rememberPayloadVerification(metadata, fingerprint: fingerprint)
        }
      }
    }
    return url
  }

  private func jobDirectories() throws -> [URL] {
    let entries = try FileManager.default.contentsOfDirectory(
      at: rootURL, includingPropertiesForKeys: nil)
    return try entries.compactMap { entry in
      let attributes = try FileManager.default.attributesOfItem(atPath: entry.path)
      if attributes[.type] as? FileAttributeType == .typeDirectory {
        if entry.lastPathComponent == ".imports-v1" {
          try Self.requireDirectoryWithoutSymlink(entry, label: "Import owner store")
          return nil
        }
        return entry
      }
      if attributes[.type] as? FileAttributeType == .typeRegular,
        entry.lastPathComponent == "cleanup-debt.json"
      {
        return nil
      }
      throw RuntimeArtifactError.indexCorrupted(
        "artifact root contains an unexpected or linked entry \(entry.lastPathComponent)")
    }
  }

  private static func sameImmutablePublication(
    _ existing: RuntimeArtifactMetadata, _ proposed: RuntimeArtifactMetadata
  ) -> Bool {
    existing.jobID == proposed.jobID
      && existing.sessionID == proposed.sessionID
      && existing.stepID == proposed.stepID
      && existing.name == proposed.name
      && existing.mediaType == proposed.mediaType
      && existing.byteCount == proposed.byteCount
      && existing.sha256 == proposed.sha256
      && existing.providerID == proposed.providerID
      && existing.sourceOperation == proposed.sourceOperation
      && existing.bindingSnapshot == proposed.bindingSnapshot
      && existing.privacy == proposed.privacy
      && existing.retention.retentionClass == proposed.retention.retentionClass
      && existing.retention.pinned == proposed.retention.pinned
      && existing.status == proposed.status
      && existing.redactionApplied == proposed.redactionApplied
      && existing.derivation == proposed.derivation
  }

  private static func isSafeArtifactID(_ value: String) -> Bool {
    value.range(
      of: #"^ART-(?:MISSING-)?[0-9a-f]{32}$"#,
      options: .regularExpression) != nil
  }

  private static func sha256Hex(ofDescriptor descriptor: Int32) throws -> (String, Int) {
    guard Darwin.lseek(descriptor, 0, SEEK_SET) == 0 else {
      throw RuntimeArtifactError.ioFailure(
        "cannot rewind artifact payload (errno \(errno))")
    }
    var hasher = SHA256()
    var byteCount = 0
    var buffer = [UInt8](repeating: 0, count: 1 << 20)
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else {
        throw RuntimeArtifactError.ioFailure(
          "cannot hash artifact payload (errno \(errno))")
      }
      if count == 0 { break }
      byteCount += count
      hasher.update(data: Data(buffer[0..<count]))
    }
    return (SHA256Hex.hexString(hasher.finalize()), byteCount)
  }

  private static func sameFileIdentityAndContent(_ lhs: stat, _ rhs: stat) -> Bool {
    lhs.st_dev == rhs.st_dev
      && lhs.st_ino == rhs.st_ino
      && lhs.st_mode == rhs.st_mode
      && lhs.st_size == rhs.st_size
      && lhs.st_mtimespec.tv_sec == rhs.st_mtimespec.tv_sec
      && lhs.st_mtimespec.tv_nsec == rhs.st_mtimespec.tv_nsec
      && lhs.st_ctimespec.tv_sec == rhs.st_ctimespec.tv_sec
      && lhs.st_ctimespec.tv_nsec == rhs.st_ctimespec.tv_nsec
  }

  private static func isExpired(deadlineUTC: String?, currentUTC: String) throws -> Bool {
    guard let deadlineUTC else { return false }
    func parse(_ value: String) -> Date? {
      ISO8601Timestamps.parse(value)
    }
    guard let deadline = parse(deadlineUTC), let current = parse(currentUTC) else {
      throw RuntimeArtifactError.indexCorrupted(
        "artifact retention contains an invalid UTC timestamp")
    }
    return deadline <= current
  }

  private static func requireDirectoryWithoutSymlink(_ url: URL, label: String) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeDirectory else {
      throw RuntimeArtifactError.ioFailure("\(label) must be a real directory")
    }
  }

  private static func requireRegularFileWithoutSymlink(_ url: URL, label: String) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard attributes[.type] as? FileAttributeType == .typeRegular else {
      throw RuntimeArtifactError.indexCorrupted("\(label) must be a real regular file")
    }
  }
}

/// A bounded-memory UTF-8 byte pipeline for the two redactions enforced by
/// `ArtifactRedactionPolicy`.  It is intentionally conservative: malformed
/// UTF-8 and non-ASCII delimiters are treated as part of a possible secret,
/// never as proof that a sensitive value ended.  Consequently the streaming
/// path may redact more than the in-memory convenience path, but cannot leak
/// a value merely because it crossed a read boundary.
private struct StreamingTextArtifactRedactor {
  private static let secretKeys = [
    Array("token".utf8), Array("secret".utf8), Array("password".utf8),
    Array("passwd".utf8), Array("api_key".utf8), Array("api-key".utf8),
    Array("apikey".utf8), Array("authorization".utf8),
  ]
  private static let redacted = Array("<REDACTED>".utf8)
  private static let homeReplacement = Array("<HOME>".utf8)
  private static let secretKeyInitials: Set<UInt8> = Set(
    secretKeys.compactMap(\.first))

  private enum SecretState {
    case normal
    case separators(key: [UInt8], separators: [UInt8])
    case valueCandidate([UInt8])
    case discardingValue
  }

  private let homeDirectory: [UInt8]
  private var homeCandidate: [UInt8] = []
  private var keyCandidate: [UInt8] = []
  private var secretState: SecretState = .normal
  private var replacedHome = false
  private var replacedSecret = false

  init(homeDirectory: String) {
    self.homeDirectory = Array(homeDirectory.utf8)
  }

  var redactionApplied: Bool { replacedHome || replacedSecret }

  mutating func consume(_ bytes: ArraySlice<UInt8>, into output: inout Data) {
    for byte in bytes { consumeHome(byte, into: &output) }
  }

  mutating func finish(into output: inout Data) {
    for byte in homeCandidate { consumeSecret(byte, into: &output) }
    homeCandidate.removeAll(keepingCapacity: true)
    switch secretState {
    case .normal:
      output.append(contentsOf: keyCandidate)
    case .separators(let key, let separators):
      output.append(contentsOf: key)
      output.append(contentsOf: separators)
    case .valueCandidate(let value):
      output.append(contentsOf: value)
    case .discardingValue:
      break
    }
    keyCandidate.removeAll(keepingCapacity: true)
    secretState = .normal
  }

  private mutating func consumeHome(_ byte: UInt8, into output: inout Data) {
    guard !homeDirectory.isEmpty else {
      consumeSecret(byte, into: &output)
      return
    }
    // Most log bytes cannot start the absolute home path.  Keep the common
    // path O(1) rather than repeatedly constructing a one-byte candidate.
    if homeCandidate.isEmpty, byte != homeDirectory[0] {
      consumeSecret(byte, into: &output)
      return
    }
    homeCandidate.append(byte)
    while !Self.matchesExactPrefix(homeCandidate, expected: homeDirectory) {
      consumeSecret(homeCandidate.removeFirst(), into: &output)
    }
    if homeCandidate == homeDirectory {
      for replacementByte in Self.homeReplacement {
        consumeSecret(replacementByte, into: &output)
      }
      homeCandidate.removeAll(keepingCapacity: true)
      replacedHome = true
    }
  }

  private mutating func consumeSecret(_ byte: UInt8, into output: inout Data) {
    switch secretState {
    case .normal:
      consumeNormal(byte, into: &output)
    case .separators(let key, var separators):
      if Self.isSeparator(byte) {
        separators.append(byte)
        secretState = .separators(key: key, separators: separators)
      } else if separators.isEmpty {
        // The matched key was only a prefix of ordinary text (for example
        // `tokenizer`).  Emit one byte before replaying the suffix so the
        // same complete key cannot immediately re-enter this state and lose
        // the following ordinary byte.  A secret key beginning inside that
        // suffix is still discovered normally.
        output.append(key[0])
        secretState = .normal
        for held in key.dropFirst() { consumeNormal(held, into: &output) }
        consumeNormal(byte, into: &output)
      } else if Self.isValueDelimiter(byte) {
        output.append(contentsOf: key)
        output.append(contentsOf: separators)
        output.append(byte)
        secretState = .normal
      } else {
        output.append(contentsOf: key)
        output.append(contentsOf: separators)
        secretState = .valueCandidate([byte])
      }
    case .valueCandidate(var value):
      if Self.isValueDelimiter(byte) {
        output.append(contentsOf: value)
        output.append(byte)
        secretState = .normal
      } else {
        value.append(byte)
        if value.count >= 6 {
          output.append(contentsOf: Self.redacted)
          replacedSecret = true
          secretState = .discardingValue
        } else {
          secretState = .valueCandidate(value)
        }
      }
    case .discardingValue:
      if Self.isValueDelimiter(byte) {
        output.append(byte)
        secretState = .normal
      }
    }
  }

  private mutating func consumeNormal(_ byte: UInt8, into output: inout Data) {
    // The overwhelming majority of artifact bytes cannot begin one of the
    // sensitive key names.  Avoid testing every key pattern for those bytes;
    // this keeps a 128 MiB log linear in its byte count.
    if keyCandidate.isEmpty,
      !Self.secretKeyInitials.contains(Self.asciiLower(byte))
    {
      output.append(byte)
      return
    }
    keyCandidate.append(byte)
    while !Self.hasSecretKeyPrefix(keyCandidate) {
      output.append(keyCandidate.removeFirst())
    }
    if Self.isSecretKey(keyCandidate) {
      secretState = .separators(key: keyCandidate, separators: [])
      keyCandidate.removeAll(keepingCapacity: true)
    }
  }

  private static func isSeparator(_ byte: UInt8) -> Bool {
    byte == 0x22 || byte == 0x27 || byte == 0x20 || byte == 0x09 || byte == 0x0A
      || byte == 0x0D || byte == 0x0B || byte == 0x0C || byte == 0x3A || byte == 0x3D
  }

  private static func isValueDelimiter(_ byte: UInt8) -> Bool {
    isSeparator(byte) || byte == 0x2C || byte == 0x7D
  }

  private static func hasSecretKeyPrefix(_ bytes: [UInt8]) -> Bool {
    secretKeys.contains { matchesPrefix(bytes, expected: $0) }
  }

  private static func isSecretKey(_ bytes: [UInt8]) -> Bool {
    secretKeys.contains { key in
      key.count == bytes.count && matchesPrefix(bytes, expected: key)
    }
  }

  private static func matchesPrefix(_ bytes: [UInt8], expected: [UInt8]) -> Bool {
    guard bytes.count <= expected.count else { return false }
    for (index, byte) in bytes.enumerated() {
      if asciiLower(byte) != expected[index] { return false }
    }
    return true
  }

  private static func matchesExactPrefix(_ bytes: [UInt8], expected: [UInt8]) -> Bool {
    guard bytes.count <= expected.count else { return false }
    for (index, byte) in bytes.enumerated() where byte != expected[index] {
      return false
    }
    return true
  }

  private static func asciiLower(_ byte: UInt8) -> UInt8 {
    (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
  }
}
