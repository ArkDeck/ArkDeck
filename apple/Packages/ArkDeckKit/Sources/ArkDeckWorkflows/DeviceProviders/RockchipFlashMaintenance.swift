// Pure-Swift Flash partition readback verification, authority-owned
// maintenance (`flash.verify@1`, `flash.restore-boot-loop@1`), and
// complete-overwrite recovery readback validation (TASK-AFM-002/003,
// TASK-EUR-001).

import ArkDeckCore
import ArkForgeProtocol
import Foundation

// MARK: - Closed DAYU200 partition readback verifier

package struct RockchipPartitionRange: Equatable, Sendable {
  package let target: String
  package let rangeStart: UInt64
  package let rangeLength: UInt64

  package init(target: String, rangeStart: UInt64, rangeLength: UInt64) {
    self.target = target
    self.rangeStart = rangeStart
    self.rangeLength = rangeLength
  }
}

package enum RockchipPartitionHash: Equatable, Sendable {
  case full(String)
  case mountedWritable
}

package enum RockchipPartitionReadError: Error, Equatable, Sendable, CustomStringConvertible {
  case failed(String)
  package var description: String {
    switch self {
    case .failed(let code): code
    }
  }
}

package enum RockchipFlashPartitionVerifier {
  package static let allowedTargets: [String] = [
    "uboot", "resource", "boot_linux", "ramdisk",
    "system", "vendor", "updater", "chip_ckm", "userdata",
  ]
  private static let metadataOutputLimit = 1024 * 1024

  package static func readPartition(
    hdc: any RockchipNormalHardwareCommandDispatching,
    connectKey: String,
    effect: RockchipPartitionRange,
    deadline: ContinuousClock.Instant
  ) throws -> RockchipPartitionHash {
    guard !connectKey.isEmpty,
      allowedTargets.contains(effect.target),
      effect.rangeLength > 0,
      effect.rangeLength <= 16 * 1024 * 1024 * 1024,
      effect.rangeStart % 512 == 0,
      !effect.rangeStart.addingReportingOverflow(effect.rangeLength).overflow
    else {
      throw RockchipPartitionReadError.failed("invalid-sealed-partition-range")
    }

    func run(query: String, captureBytes: Int) throws -> Data {
      let remaining = ContinuousClock.now.duration(to: deadline)
      let remainingSeconds =
        Double(remaining.components.seconds) + Double(remaining.components.attoseconds) / 1e18
      guard remainingSeconds > 0 else {
        throw RockchipPartitionReadError.failed("verification-budget-exhausted")
      }
      let receipt: (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
      do {
        receipt = try hdc.dispatch(
          arguments: HDCDeviceArguments.targeting(connectKey: connectKey, command: ["shell", query]),
          timeoutSeconds: remainingSeconds,
          captureBytes: captureBytes)
      } catch {
        throw RockchipPartitionReadError.failed("partition-read-unavailable")
      }
      guard ContinuousClock.now < deadline, receipt.exitStatus == 0, !receipt.truncated else {
        throw RockchipPartitionReadError.failed("partition-read-incomplete")
      }
      return receipt.stdout
    }

    let before = try parseMetadata(
      run(query: metadataQuery(target: effect.target), captureBytes: metadataOutputLimit))
    guard before.start == effect.rangeStart, before.size >= effect.rangeLength else {
      throw RockchipPartitionReadError.failed("partition-range-differs-from-sealed-plan")
    }
    if before.writable {
      return .mountedWritable
    }
    let hash = try parseHash(
      run(query: hashQuery(name: before.name, bytes: effect.rangeLength), captureBytes: 256))
    let after = try parseMetadata(
      run(query: metadataQuery(target: effect.target), captureBytes: metadataOutputLimit))
    guard before == after else {
      throw RockchipPartitionReadError.failed("partition-mapping-or-mount-changed")
    }
    return .full(hash)
  }

  private static func metadataQuery(target: String) -> String {
    #"set -eu; p=$(/system/bin/toybox readlink -f /dev/block/by-name/\#(target)); case "$p" in /dev/block/mmcblk0p[0-9]|/dev/block/mmcblk0p[0-9][0-9]) ;; *) exit 31;; esac; test -b "$p"; n=${p##*/}; printf 'ARKFORGE_BLOCK_V1\n%s\n' "$n"; /system/bin/toybox cat /sys/class/block/$n/dev /sys/class/block/$n/start /sys/class/block/$n/size; /system/bin/toybox stat -c '%t:%T' "$p"; for h in /sys/class/block/$n/holders/* /sys/class/block/mmcblk0/holders/*; do if test -e "$h"; then printf 'HOLDER\n'; fi; done; printf 'MOUNTS\n'; /system/bin/toybox cat /proc/self/mountinfo; printf '\nARKFORGE_BLOCK_OK\n'"#
  }

  private static func hashQuery(name: String, bytes: UInt64) -> String {
    "set -eu; set -o pipefail; /system/bin/toybox dd if=/dev/block/\(name) bs=1048576 count=\(bytes) iflag=count_bytes status=none | /system/bin/toybox sha256sum; printf '\\nARKFORGE_HASH_OK\\n'"
  }

  private struct BlockMetadata: Equatable {
    let name: String
    let device: String
    let start: UInt64
    let size: UInt64
    let writable: Bool
  }

  private static func parseMetadata(_ bytes: Data) throws -> BlockMetadata {
    let invalid = "partition-metadata-invalid"
    guard bytes.count <= metadataOutputLimit, let text = String(data: bytes, encoding: .utf8) else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    let lines = text.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
    guard lines.count >= 9, lines[0] == "ARKFORGE_BLOCK_V1", lines.last == "ARKFORGE_BLOCK_OK"
    else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    guard lines[1].hasPrefix("mmcblk0p") else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    let suffix = String(lines[1].dropFirst("mmcblk0p".count))
    guard !suffix.isEmpty, suffix.count <= 2, !suffix.hasPrefix("0"),
      suffix.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }),
      let number = UInt64(suffix), number <= 31,
      lines[2] == "179:\(number)"
    else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    guard lines[5] == "b3:\(String(number, radix: 16))" else {
      throw RockchipPartitionReadError.failed("block-node-differs-from-sysfs")
    }
    func sectors(_ text: String) throws -> UInt64 {
      guard let count = UInt64(text) else { throw RockchipPartitionReadError.failed(invalid) }
      let (value, overflow) = count.multipliedReportingOverflow(by: 512)
      guard !overflow else { throw RockchipPartitionReadError.failed(invalid) }
      return value
    }
    let start = try sectors(lines[3])
    let size = try sectors(lines[4])
    if lines[6] == "HOLDER" {
      throw RockchipPartitionReadError.failed("partition-has-block-holder")
    }
    guard lines[6] == "MOUNTS" else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    var writable = false
    for line in lines[7..<(lines.count - 1)] {
      let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
      guard let separator = fields.firstIndex(of: "-"), separator >= 6,
        fields.count == separator + 4
      else {
        throw RockchipPartitionReadError.failed(invalid)
      }
      let options = [fields[5], fields[separator + 3]]
      for option in options {
        let tokens = option.split(separator: ",")
        guard tokens.contains("ro") || tokens.contains("rw") else {
          throw RockchipPartitionReadError.failed(invalid)
        }
      }
      if fields[2] == lines[2] || fields[2] == "179:0" {
        if options.contains(where: { $0.split(separator: ",").contains("rw") }) {
          writable = true
        }
      }
    }
    return BlockMetadata(
      name: lines[1], device: lines[2], start: start, size: size, writable: writable)
  }

  private static func parseHash(_ bytes: Data) throws -> String {
    let invalid = "partition-hash-output-invalid"
    guard bytes.count <= 256, let text = String(data: bytes, encoding: .utf8) else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    let words = text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard words.count == 3, words[1] == "-", words[2] == "ARKFORGE_HASH_OK",
      SHA256Hex.isLowercaseSHA256(words[0])
    else {
      throw RockchipPartitionReadError.failed(invalid)
    }
    return words[0]
  }
}

// MARK: - Authority-owned Flash maintenance engine (`flash.verify@1`, `flash.restore-boot-loop@1`)

package enum FlashMaintenanceError: Error, Equatable, Sendable {
  case invalidInput
  case sourceRefused
  case identityChanged
  case budgetExhausted
  case persistenceFailed
  case authorityRefused(String)
}

package struct FlashMaintenanceIdentity: Equatable, Sendable {
  package let serialSHA256: String
  package let topologySHA256: String
  package let descriptorSHA256: String

  package var isValid: Bool {
    SHA256Hex.isLowercaseSHA256(serialSHA256)
      && SHA256Hex.isLowercaseSHA256(topologySHA256)
      && SHA256Hex.isLowercaseSHA256(descriptorSHA256)
  }
}

package struct FlashMaintenanceTargetResult: Equatable, Sendable {
  package let target: String
  package let rangeStart: UInt64
  package let rangeLength: UInt64
  package let expectedSHA256: String
  package let outcome: String
  package let observedSHA256: String?
  package let verificationStrength: String?
  package let reason: String?
}

package struct FlashMaintenanceVerificationResult: Equatable, Sendable {
  package let sourceJobID: String
  package let sourcePlanID: String
  package let sourcePlanSHA256: String
  package let targets: [FlashMaintenanceTargetResult]

  package var verifiedCount: Int { targets.filter { $0.outcome == "verified" }.count }
  package var skippedCount: Int { targets.filter { $0.outcome == "typedSkip" }.count }
  package var failedCount: Int { targets.filter { $0.outcome == "failed" }.count }
  package var exitCode: Int { failedCount > 0 ? 7 : (skippedCount > 0 ? 9 : 0) }
  package var outcome: String {
    failedCount > 0 ? "failed" : (skippedCount > 0 ? "partial" : "verified")
  }

  package var jsonValue: JSONValue {
    .object([
      "schema": .string("arkforge.flash-verification/v1"),
      "source_job_id": .string(sourceJobID),
      "source_plan_id": .string(sourcePlanID),
      "source_plan_sha256": .string(sourcePlanSHA256),
      "exit_code": .integer(Int64(exitCode)),
      "outcome": .string(outcome),
      "verified": .integer(Int64(verifiedCount)),
      "skipped": .integer(Int64(skippedCount)),
      "failed": .integer(Int64(failedCount)),
      "targets": .array(
        targets.map { row in
          .object([
            "target": .string(row.target),
            "range_start": .unsignedInteger(row.rangeStart),
            "range_length": .unsignedInteger(row.rangeLength),
            "expected_sha256": .string(row.expectedSHA256),
            "observed_sha256": row.observedSHA256.map(JSONValue.string) ?? .null,
            "outcome": .string(row.outcome),
            "verification_strength": row.verificationStrength.map(JSONValue.string) ?? .null,
            "reason": row.reason.map(JSONValue.string) ?? .null,
          ])
        }),
    ])
  }
}

package enum FlashMaintenanceRestorationResult: Equatable, Sendable {
  case verified(sourceJobID: String, restorationJobID: String, verification: FlashMaintenanceVerificationResult)
  case stopped(sourceJobID: String, reason: String, outcomeUnknown: Bool)

  package var jsonValue: JSONValue {
    switch self {
    case .verified(let sourceJobID, let restorationJobID, let verification):
      return .object([
        "schema": .string("arkforge.boot-loop-restoration/v1"),
        "source_job_id": .string(sourceJobID),
        "outcome": .string("verified"),
        "exit_code": .integer(0),
        "restoration_job_id": .string(restorationJobID),
        "verification": verification.jsonValue,
      ])
    case .stopped(let sourceJobID, let reason, let outcomeUnknown):
      return .object([
        "schema": .string("arkforge.boot-loop-restoration/v1"),
        "source_job_id": .string(sourceJobID),
        "outcome": .string("stopped"),
        "exit_code": .integer(1),
        "reason": .string(reason),
        "outcome_unknown": .bool(outcomeUnknown),
      ])
    }
  }
}

package enum FlashMaintenanceConstants {
  package static let restorationRamdiskSHA256 =
    "bdd1f4eacbe545f5a553b529980bc487723d37554148058dd551c241abf86de4"
  package static let restorationRamdiskStart: UInt64 = 121_634_816
  package static let restorationRamdiskBytes: UInt64 = 4 * 1024 * 1024
  package static let supportedOperations: Set<String> = [
    "flash.verify@1", "flash.restore-boot-loop@1",
  ]

  package static func isMaintenanceOperation(_ reference: String) -> Bool {
    supportedOperations.contains(reference)
  }
}

// MARK: - Complete-overwrite recovery & recommission readback validation

package struct ArkForgeFullReadbackMeasurement: Equatable, Sendable {
  package let target: String
  package let rangeStart: UInt64
  package let rangeLength: UInt64
  package let sha256: String

  package init(target: String, rangeStart: UInt64, rangeLength: UInt64, sha256: String) {
    self.target = target
    self.rangeStart = rangeStart
    self.rangeLength = rangeLength
    self.sha256 = sha256
  }
}

package struct ArkForgeSealedPublicStep: Codable, Equatable, Sendable {
  package let stepID: String
  package let kind: String
  package let semanticTarget: String
  package let contentSHA256: String

  package init(stepID: String, kind: String, semanticTarget: String, contentSHA256: String) {
    self.stepID = stepID
    self.kind = kind
    self.semanticTarget = semanticTarget
    self.contentSHA256 = contentSHA256
  }
}

package struct ArkForgeSealedPersistentEffect: Codable, Equatable, Sendable {
  package let kind: String
  package let target: String
  package let rangeStart: UInt64
  package let rangeLength: UInt64
  package let contentSHA256: String

  package init(
    kind: String, target: String, rangeStart: UInt64, rangeLength: UInt64, contentSHA256: String
  ) {
    self.kind = kind
    self.target = target
    self.rangeStart = rangeStart
    self.rangeLength = rangeLength
    self.contentSHA256 = contentSHA256
  }
}

package struct ArkForgeSealedPlanProjection: Codable, Equatable, Sendable {
  package let planID: String
  package let planSHA256: String
  package let executionPurpose: String
  package let publicSteps: [ArkForgeSealedPublicStep]
  package let persistentEffects: [ArkForgeSealedPersistentEffect]

  package init(
    planID: String,
    planSHA256: String,
    executionPurpose: String,
    publicSteps: [ArkForgeSealedPublicStep],
    persistentEffects: [ArkForgeSealedPersistentEffect]
  ) {
    self.planID = planID
    self.planSHA256 = planSHA256
    self.executionPurpose = executionPurpose
    self.publicSteps = publicSteps
    self.persistentEffects = persistentEffects
  }
}

package struct ArkForgeRecoverySourceSnapshot: Sendable {
  package let plan: ArkForgeSealedPlanProjection
  package let job: ArkForgeJobSummary
  package let receipts: [ArkForgeActionReceiptSummary]
  package let activeJobs: Int

  package init(
    plan: ArkForgeSealedPlanProjection,
    job: ArkForgeJobSummary,
    receipts: [ArkForgeActionReceiptSummary],
    activeJobs: Int
  ) {
    self.plan = plan
    self.job = job
    self.receipts = receipts
    self.activeJobs = activeJobs
  }
}

package enum ArkForgeRecoveryCompletionError: Error, Equatable, Sendable, CustomStringConvertible {
  case fullReadbackMissing(String)

  package var description: String {
    switch self {
    case .fullReadbackMissing(let detail): detail
    }
  }
}

package enum ArkForgeRecoveryCompletionValidator {
  private static let refusalMessage =
    "flash.recoveryFullReadbackMissing: sealed plan and all partition receipts must prove complete write/readback/reboot/postflight"

  package static func validate(
    executionPurpose: String,
    artifactProfileID: String,
    planID: String,
    planSHA256: String,
    daemonJobID: String,
    source: ArkForgeRecoverySourceSnapshot,
    independentReads: [ArkForgeFullReadbackMeasurement]? = nil,
    isRestoration: Bool = false
  ) throws {
    func refuse() -> ArkForgeRecoveryCompletionError {
      .fullReadbackMissing(refusalMessage)
    }
    guard SHA256Hex.isLowercaseSHA256(planSHA256) else { throw refuse() }
    let expectedPurpose = isRestoration ? "primaryFlash" : "supersedingRecovery"
    let requiredTargets: Set<String> =
      isRestoration ? ["ramdisk"] : Set(RockchipFlashPartitionVerifier.allowedTargets)
    let plan = source.plan
    let job = source.job
    guard executionPurpose == expectedPurpose,
      artifactProfileID == "org.openharmony.dayu200@1.0.0",
      plan.executionPurpose == executionPurpose,
      plan.planID == planID,
      plan.planSHA256 == planSHA256,
      job.jobID == daemonJobID,
      job.planID == plan.planID,
      SHA256Hex.string(of: Data(job.planSHA256)) == planSHA256,
      job.state == "succeeded",
      job.terminal,
      job.completedSteps == job.totalSteps,
      job.totalSteps == UInt64(plan.publicSteps.count),
      source.activeJobs == 0,
      source.receipts.count == plan.publicSteps.count,
      plan.publicSteps.count >= 2,
      plan.publicSteps[plan.publicSteps.count - 2].kind == "reboot",
      plan.publicSteps.last?.kind == "postflightProbe"
    else { throw refuse() }

    var seenSteps: Set<String> = []
    for step in plan.publicSteps {
      guard seenSteps.insert(step.stepID).inserted else { throw refuse() }
      let matching = source.receipts.filter { $0.stepID == step.stepID }
      guard matching.count == 1, let receipt = matching.first else { throw refuse() }
      let boundedSkip =
        independentReads != nil
        && step.kind == "verifyTarget"
        && receipt.verificationOutcome == "typedSkip"
        && receipt.typedSkipReason == "skipped-lba-read-window"
        && receipt.verificationStrength.isEmpty
      guard receipt.jobID == job.jobID,
        receipt.planID == plan.planID,
        receipt.disposition == "semanticSuccess",
        receipt.failureClassification.isEmpty,
        boundedSkip
          || (receipt.typedSkipReason.isEmpty
            && (receipt.verificationOutcome.isEmpty || receipt.verificationOutcome == "verified"))
      else { throw refuse() }
    }

    var seenTargets: Set<String> = []
    for effect in plan.persistentEffects {
      guard effect.kind == "writePartition",
        requiredTargets.contains(effect.target),
        seenTargets.insert(effect.target).inserted,
        SHA256Hex.isLowercaseSHA256(effect.contentSHA256),
        effect.rangeLength > 0,
        effect.rangeStart % 512 == 0,
        !effect.rangeStart.addingReportingOverflow(effect.rangeLength).overflow
      else { throw refuse() }
      if isRestoration {
        guard effect.rangeStart == FlashMaintenanceConstants.restorationRamdiskStart,
          effect.rangeLength == FlashMaintenanceConstants.restorationRamdiskBytes,
          effect.contentSHA256 == FlashMaintenanceConstants.restorationRamdiskSHA256
        else { throw refuse() }
      }
      if let reads = independentReads {
        let matched = reads.filter { $0.target == effect.target }
        guard matched.count == 1, let read = matched.first,
          read.rangeStart == effect.rangeStart,
          read.rangeLength == effect.rangeLength,
          read.sha256 == effect.contentSHA256
        else { throw refuse() }
      }
      for kind in ["writeTarget", "verifyTarget"] {
        let matching = plan.publicSteps.filter {
          $0.kind == kind && $0.semanticTarget == "partition:\(effect.target)"
            && $0.contentSHA256 == effect.contentSHA256
        }
        guard matching.count == 1, let step = matching.first else { throw refuse() }
        if kind == "verifyTarget" {
          guard let receipt = source.receipts.first(where: { $0.stepID == step.stepID }) else {
            throw refuse()
          }
          let full =
            receipt.verificationOutcome == "verified"
            && receipt.verificationStrength == "fullHash"
            && receipt.verifiedRangeStart == effect.rangeStart
            && receipt.verifiedRangeLength == effect.rangeLength
            && SHA256Hex.string(of: Data(receipt.evidenceSHA256)) == effect.contentSHA256
          let independentlyMeasured =
            independentReads != nil
            && receipt.verificationOutcome == "typedSkip"
            && receipt.typedSkipReason == "skipped-lba-read-window"
            && receipt.verificationStrength.isEmpty
          guard full || independentlyMeasured else { throw refuse() }
        }
      }
    }

    guard seenTargets == requiredTargets,
      independentReads.map({ $0.count == requiredTargets.count }) ?? true,
      ["writeTarget", "verifyTarget"].allSatisfy({ kind in
        plan.publicSteps.filter { $0.kind == kind }.count == requiredTargets.count
      })
    else { throw refuse() }
  }
}
