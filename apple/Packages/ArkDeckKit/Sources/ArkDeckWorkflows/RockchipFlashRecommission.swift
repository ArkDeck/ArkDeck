// Controlled recommissioning of one expired retained-risk archive
// (`flash.recommission@1`, CHG-2026-086 / TASK-EUR-001).
//
// Only Runtime admission can reserve this independent 1800-second allocation.
// Neither a caller nor an archive/restart can reset or replenish it.

import ArkDeckCore
import ArkDeckStorage
import Foundation

package enum RockchipRecommissionError: Error, Equatable, Sendable, CustomStringConvertible {
  case refused(String)

  package var code: String {
    switch self {
    case .refused(let code): code
    }
  }

  package var description: String { code }
}

package struct RockchipRecommissionIdentityChain: Codable, Equatable, Sendable {
  package let targetId: String
  package let bindingRevision: Int
  package let normalIdentitySha256: String
  package let hardwareSerialSha256: String
  package let loaderSerialSha256: String
  package let connectorSha256: String
  package let usbTopology: String
  package let providerSha256: String
  package let bindingSnapshotSha256: String

  package static let serverFactKey = "dayu200RecommissionIdentityChain"

  package func validate() throws {
    guard !targetId.isEmpty,
      normalIdentitySha256 != loaderSerialSha256,
      bindingRevision == 1,
      !usbTopology.isEmpty,
      usbTopology.utf8.allSatisfy({ (48...57).contains($0) }),
      usbTopology == "0" || usbTopology.first != "0",
      [
        normalIdentitySha256, hardwareSerialSha256, loaderSerialSha256,
        connectorSha256, providerSha256, bindingSnapshotSha256,
      ].allSatisfy(SHA256Hex.isLowercaseSHA256)
    else {
      throw RockchipRecommissionError.refused("recommission.identityChainIncomplete")
    }
  }

  /// Across reboot or a later allocation, require every stable identity pin.
  /// Volatile USB topology may differ across physical re-attachments while the
  /// separately proved connector and serial digests stay identical.
  package func sameIdentity(as other: Self) -> Bool {
    (try? validate()) != nil
      && (try? other.validate()) != nil
      && targetId == other.targetId
      && bindingRevision == other.bindingRevision
      && normalIdentitySha256 == other.normalIdentitySha256
      && hardwareSerialSha256 == other.hardwareSerialSha256
      && loaderSerialSha256 == other.loaderSerialSha256
      && connectorSha256 == other.connectorSha256
      && providerSha256 == other.providerSha256
      && bindingSnapshotSha256 == other.bindingSnapshotSha256
  }

  package func sha256() throws -> String {
    let data = try CanonicalJSONEncoders.canonical().encode(self)
    return SHA256Hex.string(of: data)
  }
}

package struct RockchipRecommissionControlledRetry: Codable, Equatable, Sendable {
  package let failedJobId: String
  package let failedSourceSha256: String
  package let firstAllocationSha256: String
  package let programSha256: String
}

package struct RockchipRecommissionAllocation: Codable, Equatable, Sendable {
  package static let operationReference = "flash.recommission@1"
  package static let independentBudgetMs: UInt64 = 1_800_000

  package let sourceJobId: String
  package let sourceSha256: String
  package let recoveryJobId: String
  package let requestFingerprintSha256: String
  package let materializedPlanSha256: String
  package let artifactSha256: String
  package let uncertainEffectSetSha256: String
  package let identityChain: RockchipRecommissionIdentityChain
  package let reservedAtEpochMs: UInt64
  package let expiresAtEpochMs: UInt64
  package let controlledRetry: RockchipRecommissionControlledRetry?

  package func validate() throws {
    try identityChain.validate()
    if let retry = controlledRetry {
      guard !retry.failedJobId.isEmpty,
        retry.failedJobId != sourceJobId,
        retry.failedJobId != recoveryJobId,
        SHA256Hex.isLowercaseSHA256(retry.failedSourceSha256),
        SHA256Hex.isLowercaseSHA256(retry.firstAllocationSha256),
        SHA256Hex.isLowercaseSHA256(retry.programSha256)
      else {
        throw RockchipRecommissionError.refused("recommission.controlledRetryMalformed")
      }
    }
    let (expectedExpiry, overflow) = reservedAtEpochMs.addingReportingOverflow(
      Self.independentBudgetMs)
    guard !sourceJobId.isEmpty,
      !recoveryJobId.isEmpty,
      sourceJobId != recoveryJobId,
      !overflow,
      expectedExpiry == expiresAtEpochMs,
      [
        sourceSha256, requestFingerprintSha256, materializedPlanSha256,
        artifactSha256, uncertainEffectSetSha256,
      ].allSatisfy(SHA256Hex.isLowercaseSHA256)
    else {
      throw RockchipRecommissionError.refused("recommission.allocationMalformed")
    }
  }

  package func sha256() throws -> String {
    let data = try CanonicalJSONEncoders.canonical().encode(self)
    return SHA256Hex.string(of: data)
  }

  package func requireWithinBudget(nowEpochMs: UInt64) throws {
    guard nowEpochMs >= reservedAtEpochMs, nowEpochMs < expiresAtEpochMs else {
      throw RockchipRecommissionError.refused("recommission.independentBudgetExpired")
    }
  }
}

package struct RockchipRecommissionPostflight: Codable, Equatable, Sendable {
  package let identityChainSha256: String
  package let observationSha256: String
  package let confirmedAtEpochMs: UInt64
}

package final class RockchipRecommissionAllocationStore: @unchecked Sendable {
  private struct Entry: Codable, Equatable {
    var allocation: RockchipRecommissionAllocation
    var consumed: Bool
    var postflight: RockchipRecommissionPostflight?
    var lastObservedEpochMs: UInt64
    var budgetClosed: Bool

    mutating func checkBudget(nowEpochMs: UInt64) throws {
      if nowEpochMs < lastObservedEpochMs
        || (try? allocation.requireWithinBudget(nowEpochMs: nowEpochMs)) == nil
      {
        budgetClosed = true
      }
      lastObservedEpochMs = max(lastObservedEpochMs, nowEpochMs)
      if budgetClosed {
        throw RockchipRecommissionError.refused("recommission.independentBudgetExpired")
      }
    }
  }

  private struct Ledger: Codable, Equatable {
    var schemaVersion: String
    var allocations: [Entry]
  }

  private let fileURL: URL
  private let lock = NSLock()

  package init(stateDirectory: URL) {
    self.fileURL = stateDirectory.appending(
      path: "flash-recommission-allocations.json", directoryHint: .notDirectory)
  }

  package func reserve(
    _ allocation: RockchipRecommissionAllocation,
    nowEpochMs: UInt64
  ) throws {
    try allocation.validate()
    try allocation.requireWithinBudget(nowEpochMs: nowEpochMs)
    try lock.withLock {
      var ledger = try loadUnlocked()
      let existingForNormalIdentity = ledger.allocations.filter {
        $0.allocation.identityChain.normalIdentitySha256
          == allocation.identityChain.normalIdentitySha256
      }
      if let retry = allocation.controlledRetry {
        let existingForSource = ledger.allocations.filter {
          $0.allocation.sourceJobId == allocation.sourceJobId
        }
        guard existingForNormalIdentity.count == 1,
          existingForSource.count == 1,
          let first = existingForSource.first,
          first.consumed,
          first.postflight == nil,
          first.allocation.recoveryJobId == retry.failedJobId,
          try first.allocation.sha256() == retry.firstAllocationSha256,
          first.allocation.identityChain.sameIdentity(as: allocation.identityChain)
        else {
          throw RockchipRecommissionError.refused("recommission.controlledRetryUnavailable")
        }
      } else {
        guard existingForNormalIdentity.isEmpty,
          !ledger.allocations.contains(where: {
            $0.allocation.sourceJobId == allocation.sourceJobId
          })
        else {
          throw RockchipRecommissionError.refused("recommission.sourceAlreadyAllocated")
        }
      }
      guard
        !ledger.allocations.contains(where: {
          $0.allocation.recoveryJobId == allocation.recoveryJobId
        })
      else {
        throw RockchipRecommissionError.refused("recommission.recoveryJobAlreadyAllocated")
      }
      ledger.allocations.append(
        Entry(
          allocation: allocation,
          consumed: false,
          postflight: nil,
          lastObservedEpochMs: nowEpochMs,
          budgetClosed: false))
      try persistUnlocked(ledger)
    }
  }

  package func consume(
    recoveryJobID: String,
    expectedAllocationSHA256: String,
    nowEpochMs: UInt64
  ) throws -> RockchipRecommissionAllocation {
    try lock.withLock {
      var ledger = try loadUnlocked()
      guard
        let index = ledger.allocations.firstIndex(where: {
          $0.allocation.recoveryJobId == recoveryJobID
        })
      else {
        throw RockchipRecommissionError.refused("recommission.allocationNotFound")
      }
      guard try ledger.allocations[index].allocation.sha256() == expectedAllocationSHA256 else {
        throw RockchipRecommissionError.refused("recommission.allocationDigestMismatch")
      }
      guard !ledger.allocations[index].consumed else {
        throw RockchipRecommissionError.refused("recommission.allocationAlreadyConsumed")
      }
      do {
        try ledger.allocations[index].checkBudget(nowEpochMs: nowEpochMs)
      } catch {
        try persistUnlocked(ledger)
        throw error
      }
      ledger.allocations[index].consumed = true
      try persistUnlocked(ledger)
      return ledger.allocations[index].allocation
    }
  }

  package func recordPostflight(
    recoveryJobID: String,
    postflight: RockchipRecommissionPostflight,
    nowEpochMs: UInt64
  ) throws {
    guard SHA256Hex.isLowercaseSHA256(postflight.identityChainSha256),
      SHA256Hex.isLowercaseSHA256(postflight.observationSha256)
    else {
      throw RockchipRecommissionError.refused("recommission.postflightMalformed")
    }
    try lock.withLock {
      var ledger = try loadUnlocked()
      guard
        let index = ledger.allocations.firstIndex(where: {
          $0.allocation.recoveryJobId == recoveryJobID
        })
      else {
        throw RockchipRecommissionError.refused("recommission.allocationNotFound")
      }
      guard ledger.allocations[index].consumed else {
        throw RockchipRecommissionError.refused("recommission.allocationNotConsumed")
      }
      guard ledger.allocations[index].postflight == nil else {
        throw RockchipRecommissionError.refused("recommission.postflightAlreadyRecorded")
      }
      do {
        try ledger.allocations[index].checkBudget(nowEpochMs: nowEpochMs)
      } catch {
        try persistUnlocked(ledger)
        throw error
      }
      ledger.allocations[index].postflight = postflight
      try persistUnlocked(ledger)
    }
  }

  package func allocation(forRecoveryJobID recoveryJobID: String) throws
    -> (allocation: RockchipRecommissionAllocation, consumed: Bool, postflight: RockchipRecommissionPostflight?)?
  {
    try lock.withLock {
      let ledger = try loadUnlocked()
      guard
        let entry = ledger.allocations.first(where: {
          $0.allocation.recoveryJobId == recoveryJobID
        })
      else { return nil }
      return (entry.allocation, entry.consumed, entry.postflight)
    }
  }

  private func loadUnlocked() throws -> Ledger {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      return Ledger(schemaVersion: "1.0.0", allocations: [])
    }
    let data: Data
    do {
      data = try Data(contentsOf: fileURL)
    } catch {
      throw RockchipRecommissionError.refused("recommission.allocationLedgerUnreadable")
    }
    let ledger: Ledger
    do {
      var validator = StrictJSONDuplicateValidator(data: data)
      try validator.validate()
      ledger = try JSONDecoder().decode(Ledger.self, from: data)
    } catch {
      throw RockchipRecommissionError.refused("recommission.allocationLedgerMalformed")
    }
    guard ledger.schemaVersion == "1.0.0" else {
      throw RockchipRecommissionError.refused("recommission.allocationLedgerVersionUnsupported")
    }
    return ledger
  }

  private func persistUnlocked(_ ledger: Ledger) throws {
    do {
      let data = try CanonicalJSONEncoders.canonical().encode(ledger)
      try DurableFileWriter.createOrReplaceAtomically(destination: fileURL, data: data)
    } catch {
      throw RockchipRecommissionError.refused("recommission.allocationLedgerPersistFailed")
    }
  }
}
