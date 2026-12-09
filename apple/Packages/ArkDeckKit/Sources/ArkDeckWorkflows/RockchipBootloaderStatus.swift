import ArkDeckCore
import CryptoKit
import Foundation

public protocol RockchipBootloaderStatusObserving: Sendable {
  func observeBootloaderStatus() throws -> RockchipBootloaderStatus
}

/// Product composition backed only by IOKit and owner-only durable stores.
/// It cannot spawn a process, dispatch a device effect, adopt a target or
/// advance a binding.
package struct ProductRockchipBootloaderStatusObserver:
  RockchipBootloaderStatusObserving, Sendable
{
  private let targetStore: RuntimeTargetStore
  private let bindingStore: RockchipProductBindingStore
  private let postFlashHDCBindingStore: RockchipPostFlashHDCBindingStore
  private let usbProbe: RockchipProductUSBProbe

  public init(targetStore: RuntimeTargetStore, applicationSupportRoot: URL) {
    self.targetStore = targetStore
    self.bindingStore = RockchipProductBindingStore(rootURL: applicationSupportRoot)
    self.postFlashHDCBindingStore = RockchipPostFlashHDCBindingStore(
      rootURL: applicationSupportRoot)
    self.usbProbe = RockchipProductUSBProbe()
  }

  init(
    targetStore: RuntimeTargetStore,
    bindingStore: RockchipProductBindingStore,
    postFlashHDCBindingStore: RockchipPostFlashHDCBindingStore? = nil,
    usbProbe: RockchipProductUSBProbe
  ) {
    self.targetStore = targetStore
    self.bindingStore = bindingStore
    self.postFlashHDCBindingStore =
      postFlashHDCBindingStore
      ?? RockchipPostFlashHDCBindingStore(rootURL: bindingStore.rootURL)
    self.usbProbe = usbProbe
  }

  package func observeBootloaderStatus() throws -> RockchipBootloaderStatus {
    let identities = try usbProbe.registeredDAYU200Identities()
    guard identities.count == 1, let identity = identities.first else {
      return RockchipBootloaderStatus(
        disposition: identities.isEmpty ? .absent : .ambiguous,
        observationCount: identities.count,
        mode: nil,
        targetID: nil,
        bindingRevision: nil)
    }

    let digest = SHA256Hex.string(of: Data(identity.serial.utf8))
    let binding = try bindingStore.loadIfPresent()
    if identity.isHDCNormal,
      let binding,
      let routed = try postFlashHDCBindingStore.loadIfPresent(),
      let target = try targetStore.find(targetID: routed.targetID),
      try routed.covers(target: target, binding: binding),
      routed.hdcIdentitySHA256 == digest,
      routed.usbTopology == identity.topology
    {
      guard
        try !targetStore.hasConflictingHDCAliasOwner(
          canonicalTargetID: target.targetID,
          connectKey: routed.hdcConnectKey,
          identitySHA256: routed.hdcIdentitySHA256,
          establishingFlashJobID: routed.jobID)
      else {
        return RockchipBootloaderStatus(
          disposition: .ambiguous,
          observationCount: 1,
          mode: Self.mode(of: identity),
          targetID: nil,
          bindingRevision: nil)
      }
      return RockchipBootloaderStatus(
        disposition: .exactBoundTarget,
        observationCount: 1,
        mode: Self.mode(of: identity),
        targetID: target.targetID,
        bindingRevision: target.bindingRevision)
    }
    let matchingTargets = try targetStore.list().filter {
      $0.stablePhysicalIdentitySHA256 == digest
    }
    guard matchingTargets.count <= 1 else {
      return RockchipBootloaderStatus(
        disposition: .ambiguous,
        observationCount: 1,
        mode: Self.mode(of: identity),
        targetID: nil,
        bindingRevision: nil)
    }
    guard let target = matchingTargets.first else {
      return RockchipBootloaderStatus(
        disposition: .unbound,
        observationCount: 1,
        mode: Self.mode(of: identity),
        targetID: nil,
        bindingRevision: nil)
    }

    let covered: Bool
    if let binding {
      do {
        covered =
          try binding.coversRuntimeTarget(target)
          && binding.matchesConfirmedLiveIdentity(identity)
      } catch {
        // A decoded historical or otherwise incomplete binding is a safe,
        // actionable onboarding state. Do not turn it into an RPC failure and
        // do not claim it covers the live target.
        covered = false
      }
    } else {
      covered = false
    }
    return RockchipBootloaderStatus(
      disposition: covered ? .exactBoundTarget : .targetBindingUnprepared,
      observationCount: 1,
      mode: Self.mode(of: identity),
      targetID: target.targetID,
      bindingRevision: target.bindingRevision)
  }

  private static func mode(of identity: RockchipProductUSBIdentity) -> String? {
    if identity.isLoader { return "loader" }
    if identity.isHDCNormal { return "hdcNormal" }
    return nil
  }
}

public struct RockchipLoaderBindingReceipt: Sendable, Equatable {
  public let targetID: String
  public let previousRevision: Int
  public let currentRevision: Int
  public let updated: Bool
  public let selectionEvidenceSHA256: String

  public init(
    targetID: String,
    previousRevision: Int,
    currentRevision: Int,
    updated: Bool,
    selectionEvidenceSHA256: String
  ) {
    self.targetID = targetID
    self.previousRevision = previousRevision
    self.currentRevision = currentRevision
    self.updated = updated
    self.selectionEvidenceSHA256 = selectionEvidenceSHA256
  }
}

public protocol RockchipLoaderBindingCoordinating: Sendable {
  func bindCurrentLoader(
    targetID: String,
    expectedBindingRevision: Int
  ) throws -> RockchipLoaderBindingReceipt

  func adoptCurrentLoader(
    unsettledFlashJobIDs: () throws -> [String]
  ) throws -> RockchipLoaderBindingReceipt
}

extension RockchipLoaderBindingCoordinating {
  public func adoptCurrentLoader(
    unsettledFlashJobIDs _: () throws -> [String]
  ) throws -> RockchipLoaderBindingReceipt {
    throw RockchipFlashExecutionError.admissionRejected(
      "Loader-first adoption is not configured for this coordinator")
  }
}

/// Runtime-owned proof that an already-adopted target's latest Loader binding
/// was previously used with one exact HDC route. The proof is reconstructed
/// only from correlated owner-only typed intents/receipts; it is not an App or
/// caller assertion and it never claims that a missing adjacent lineage edge
/// was persisted.
package struct RockchipBindingReactivationProof: Sendable, Equatable {
  package let targetID: String
  package let bindingRevision: Int
  package let stableLoaderIdentitySHA256: String
  package let hdcConnectKey: String
  package let hdcIdentitySHA256: String
  package let hdcUSBTopology: String
  package let currentBindingIntentSHA256: String
  package let hdcRouteReceiptSHA256: String

  package init(
    targetID: String,
    bindingRevision: Int,
    stableLoaderIdentitySHA256: String,
    hdcConnectKey: String,
    hdcIdentitySHA256: String,
    hdcUSBTopology: String,
    currentBindingIntentSHA256: String,
    hdcRouteReceiptSHA256: String
  ) {
    self.targetID = targetID
    self.bindingRevision = bindingRevision
    self.stableLoaderIdentitySHA256 = stableLoaderIdentitySHA256
    self.hdcConnectKey = hdcConnectKey
    self.hdcIdentitySHA256 = hdcIdentitySHA256
    self.hdcUSBTopology = hdcUSBTopology
    self.currentBindingIntentSHA256 = currentBindingIntentSHA256
    self.hdcRouteReceiptSHA256 = hdcRouteReceiptSHA256
  }
}

package protocol RockchipBindingReactivationProving: Sendable {
  func proof(
    for target: RuntimeTargetRecord
  ) throws -> RockchipBindingReactivationProof?
}

/// Runtime-owned DAYU200 onboarding. The caller selects only an already
/// adopted target and its expected revision; Runtime obtains every candidate
/// identity/topology fact afresh, applies Core's manual USB rebind policy, and
/// either activates an exact revision-1 target or advances the same target's
/// HDC-to-Loader lineage.
/// Host-local repair of a post-flash alias whose revision was issued by a
/// target store that no longer exists. It dispatches nothing to the device: the
/// only facts it uses are the durable target record and the USB identities the
/// host can see right now.
public protocol RockchipPostFlashAliasReconciling: Sendable {
  func reconcileReissuedAlias(
    targetID: String,
    expectedBindingRevision: Int
  ) throws -> RockchipPostFlashAliasReconciliationReceipt
}

/// What the Runtime did, and to which route. Never carries the raw connect key.
public struct RockchipPostFlashAliasReconciliationReceipt: Sendable, Equatable {
  public let targetID: String
  public let reconciled: Bool
  public let archivedBindingRevision: Int?
  public let bindingRevision: Int
  public let hdcIdentitySHA256: String

  public init(
    targetID: String, reconciled: Bool, archivedBindingRevision: Int?,
    bindingRevision: Int, hdcIdentitySHA256: String
  ) {
    self.targetID = targetID
    self.reconciled = reconciled
    self.archivedBindingRevision = archivedBindingRevision
    self.bindingRevision = bindingRevision
    self.hdcIdentitySHA256 = hdcIdentitySHA256
  }
}

package struct ProductRockchipPostFlashAliasReconciler:
  RockchipPostFlashAliasReconciling, Sendable
{
  private let targetStore: RuntimeTargetStore
  private let postFlashStore: RockchipPostFlashHDCBindingStore
  private let usbProbe: RockchipProductUSBProbe
  private let nowUTC: @Sendable () -> String

  public init(
    targetStore: RuntimeTargetStore,
    applicationSupportRoot: URL,
    nowUTC: @escaping @Sendable () -> String = {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime]
      return formatter.string(from: Date())
    }
  ) {
    self.targetStore = targetStore
    self.postFlashStore = RockchipPostFlashHDCBindingStore(rootURL: applicationSupportRoot)
    self.usbProbe = RockchipProductUSBProbe()
    self.nowUTC = nowUTC
  }

  init(
    targetStore: RuntimeTargetStore,
    postFlashStore: RockchipPostFlashHDCBindingStore,
    usbProbe: RockchipProductUSBProbe,
    nowUTC: @escaping @Sendable () -> String
  ) {
    self.targetStore = targetStore
    self.postFlashStore = postFlashStore
    self.usbProbe = usbProbe
    self.nowUTC = nowUTC
  }

  public func reconcileReissuedAlias(
    targetID: String,
    expectedBindingRevision: Int
  ) throws -> RockchipPostFlashAliasReconciliationReceipt {
    // Compare-and-swap on the caller's view of the target, exactly as the
    // Loader binding leaf does. A caller working from a stale revision must
    // not reconcile anything.
    guard !targetID.isEmpty, expectedBindingRevision > 0,
      let target = try targetStore.find(targetID: targetID),
      target.bindingRevision == expectedBindingRevision
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "selected target or binding revision is stale")
    }
    // The board has to be here, in its hdc-normal personality, and be the only
    // registered DAYU200 attached. A Loader-mode board cannot answer for the
    // hdc-normal alias this store describes.
    let identities = try usbProbe.registeredDAYU200Identities()
    guard identities.count == 1, let identity = identities.first,
      identity.isRegisteredDAYU200Mode, !identity.isLoader
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "exactly one registered DAYU200 in hdc-normal mode is required to reconcile its alias")
    }
    guard
      let outcome = try postFlashStore.reconcileReissuedLineage(
        target: target,
        observedHDCIdentitySHA256: SHA256Hex.string(of: Data(identity.serial.utf8)),
        observedHDCConnectKey: identity.serial,
        observedUSBTopology: identity.topology,
        nowUTC: nowUTC())
    else {
      // Either there is nothing to reconcile, or the stored alias does not
      // describe what is attached. Both keep the store exactly as it is; the
      // original refusal continues to govern admission.
      throw RockchipFlashExecutionError.admissionRejected(
        "the stored post-flash alias is not a reissued lineage of the attached device; "
          + "its target, Loader identity, HDC identity, connect key and USB topology must all "
          + "match fresh facts and its revision must be ahead of the live target")
    }
    return RockchipPostFlashAliasReconciliationReceipt(
      targetID: outcome.targetID, reconciled: true,
      archivedBindingRevision: outcome.archivedRevision,
      bindingRevision: outcome.publishedRevision,
      hdcIdentitySHA256: outcome.hdcIdentitySHA256)
  }
}

package struct ProductRockchipLoaderBindingCoordinator:
  RockchipLoaderBindingCoordinating, Sendable
{
  /// The readback this product writes when it has seen the board answer in its
  /// hdc-normal personality. Named once: the cross-mode alias below decides on
  /// it, and a second spelling would let that decision drift from what the
  /// evidence writers actually record.
  static let hdcNormalReadbackEvidence = "product:e0-iokit-single-dayu200-readback"

  private let targetStore: RuntimeTargetStore
  private let bindingStore: RockchipProductBindingStore
  private let usbProbe: RockchipProductUSBProbe
  private let loaderObserver: any ArkForgeLoaderObserving
  private let reactivationProofSource: any RockchipBindingReactivationProving

  public init(targetStore: RuntimeTargetStore, applicationSupportRoot: URL) {
    self.targetStore = targetStore
    self.bindingStore = RockchipProductBindingStore(rootURL: applicationSupportRoot)
    self.usbProbe = RockchipProductUSBProbe()
    self.loaderObserver = ProductArkForgeLoaderObserver(
      runtimeDirectory: applicationSupportRoot
        .appending(path: "Agentd", directoryHint: .isDirectory)
        .appending(path: "arkforge", directoryHint: .isDirectory))
    self.reactivationProofSource = RockchipRuntimeBindingReactivationProofSource(
      rootURL:
        applicationSupportRoot
        .appending(path: "Agentd", directoryHint: .isDirectory)
        .appending(path: "rockchip-runtime", directoryHint: .isDirectory))
  }

  init(
    targetStore: RuntimeTargetStore,
    bindingStore: RockchipProductBindingStore,
    usbProbe: RockchipProductUSBProbe,
    loaderObserver: any ArkForgeLoaderObserving = RefusingArkForgeLoaderObserver(
      reason: "no ArkForge Loader observation source was composed"),
    reactivationProofSource: (any RockchipBindingReactivationProving)? = nil
  ) {
    self.targetStore = targetStore
    self.bindingStore = bindingStore
    self.usbProbe = usbProbe
    self.loaderObserver = loaderObserver
    self.reactivationProofSource =
      reactivationProofSource
      ?? RockchipRuntimeBindingReactivationProofSource(
        rootURL: bindingStore.rootURL
          .appending(path: "Agentd", directoryHint: .isDirectory)
          .appending(path: "rockchip-runtime", directoryHint: .isDirectory))
  }

  static let loaderFirstEvidence = "binding:initial-mode=loader"

  public func adoptCurrentLoader(
    unsettledFlashJobIDs: () throws -> [String]
  ) throws -> RockchipLoaderBindingReceipt {
    if let unsettledJob = try unsettledFlashJobIDs().first {
      throw RockchipFlashExecutionError.admissionRejected(
        "Job \(unsettledJob) retains unsettled Flash state; first Loader adoption cannot "
          + "create a different Target around an unproved physical association; nothing was written"
      )
    }
    let identity = try freshInitialLoader()
    let currentIdentity = SHA256Hex.string(of: Data(identity.serial.utf8))
    let records = try targetStore.list()
    let matching = records.filter { $0.stablePhysicalIdentitySHA256 == currentIdentity }
    let targetID: String
    if matching.count == 1, let existingTarget = matching.first,
      existingTarget.isLoaderAdoption,
      existingTarget.bindingRevision == 1,
      existingTarget.connectKey == identity.serial
    {
      targetID = existingTarget.targetID
    } else if matching.isEmpty {
      let formatter = ISO8601DateFormatter()
      formatter.formatOptions = [.withInternetDateTime]
      let nowUTC = formatter.string(from: Date())
      let adopted = try targetStore.adoptLoaderIdentity(
        stableIdentitySHA256: currentIdentity,
        serial: identity.serial,
        nowUTC: nowUTC
      ) {
        try self.revalidateInitialLoader(expected: identity)
      }
      targetID = adopted.targetID
    } else {
      throw RockchipFlashExecutionError.admissionRejected(
        "the Loader identity already belongs to a Target; select that Target and its exact revision"
      )
    }
    try revalidateInitialLoader(expected: identity)
    return try publishInitialLoader(targetID: targetID, identity: identity)
  }

  private func freshInitialLoader() throws -> RockchipProductUSBIdentity {
    let identities = try usbProbe.registeredDAYU200Identities()
    guard identities.count == 1, let identity = identities.first else {
      throw RockchipFlashExecutionError.admissionRejected(
        "exactly one registered Loader is required for first adoption")
    }
    let serialBytes = Array(identity.serial.utf8)
    guard identity.isLoader,
      serialBytes.count == 16,
      serialBytes.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }),
      !serialBytes.allSatisfy({ $0 == 48 }),
      !serialBytes.allSatisfy({ $0 == 102 })
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "first adoption requires an exact Loader with a supported hardware serial")
    }
    let currentIdentity = SHA256Hex.string(of: Data(serialBytes))
    try Self.authorizeSelectedTarget(identity: identity, currentIdentity: currentIdentity)
    do {
      let confirmed = try loaderObserver.observeLoader(
        stableIdentitySHA256: currentIdentity,
        expectedUSBTopology: identity.topology,
        requestID: "adopt-current-loader-\(currentIdentity.prefix(12))")
      guard confirmed.serialDigestSHA256 == currentIdentity,
        confirmed.topology == identity.topology
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "Loader sources disagree during adoption")
      }
    } catch let error as RockchipFlashExecutionError {
      throw error
    } catch {
      throw RockchipFlashExecutionError.admissionRejected(
        "ArkForge could not confirm the exact Loader for adoption")
    }
    return identity
  }

  private func revalidateInitialLoader(expected: RockchipProductUSBIdentity) throws {
    guard try freshInitialLoader() == expected else {
      throw RockchipFlashExecutionError.admissionRejected(
        "Loader attachment changed during adoption")
    }
  }

  private func publishInitialLoader(
    targetID: String,
    identity: RockchipProductUSBIdentity
  ) throws -> RockchipLoaderBindingReceipt {
    let currentIdentity = SHA256Hex.string(of: Data(identity.serial.utf8))
    let records = try targetStore.list()
    guard let target = records.first(where: { $0.targetID == targetID }) else {
      throw RockchipFlashExecutionError.admissionRejected("adopted Loader Target is missing")
    }
    let matching = records.filter {
      $0.bindingRevision == 1 && $0.stablePhysicalIdentitySHA256 == currentIdentity
    }
    guard matching.map(\.targetID) == [targetID],
      target.isLoaderAdoption,
      target.connectKey == identity.serial
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "adopted Loader Target changed before binding")
    }
    let existing = try bindingStore.loadIfPresent()
    if let existing, SHA256Hex.string(of: Data(existing.serial.utf8)) == currentIdentity {
      guard existing.revision == 1,
        existing.evidence.contains(Self.loaderFirstEvidence),
        try existing.coversRuntimeTarget(target),
        try existing.matchesConfirmedLiveIdentity(identity)
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "an existing binding cannot be converted to first Loader adoption")
      }
      let selection =
        existing.evidence.compactMap { entry -> String? in
          let prefix = "rebind:user-selection-sha256="
          return entry.hasPrefix(prefix) ? String(entry.dropFirst(prefix.count)) : nil
        }.first
        ?? Self.selectionDigest(
          targetID: targetID,
          previousRevision: 1,
          currentRevision: 1,
          previousIdentity: currentIdentity,
          currentIdentity: currentIdentity,
          currentTopology: identity.topology)
      return RockchipLoaderBindingReceipt(
        targetID: targetID,
        previousRevision: 1,
        currentRevision: 1,
        updated: false,
        selectionEvidenceSHA256: selection)
    }
    let selection = Self.selectionDigest(
      targetID: targetID,
      previousRevision: 1,
      currentRevision: 1,
      previousIdentity: currentIdentity,
      currentIdentity: currentIdentity,
      currentTopology: identity.topology)
    var evidence = [
      "product:e0-iokit-single-loader-readback",
      "usb:vendor=\(RockchipProbeEvidence.rockUSBVendorID),profile=dayu200-cross-mode",
      Self.loaderFirstEvidence,
      "identity:serial-sha256=\(currentIdentity)",
      "binding:selected-target-id=\(targetID)",
      "rebind:user-selection-sha256=\(selection)",
    ]
    if let existing {
      evidence.append("binding:replaced-active-revision=\(existing.revision)")
      evidence.append(
        "identity:replaced-active-serial-sha256=\(SHA256Hex.string(of: Data(existing.serial.utf8)))"
      )
    }
    let candidate = RockchipProductBindingSnapshot(
      revision: 1,
      serial: identity.serial,
      usbTopology: identity.topology,
      evidence: evidence)
    try revalidateInitialLoader(expected: identity)
    let stored: RockchipProductBindingSnapshot
    if let existing {
      stored = try bindingStore.activateSelectedInitialTarget(
        expectedRevision: existing.revision,
        expectedSerialSHA256: SHA256Hex.string(of: Data(existing.serial.utf8)),
        with: candidate)
    } else {
      stored = try bindingStore.install(candidate, rebind: false).snapshot
    }
    guard try stored.coversRuntimeTarget(target),
      try stored.matchesConfirmedLiveIdentity(identity)
    else {
      throw RockchipFlashExecutionError.productionConfigurationUnavailable(
        "initial Loader binding did not cover the adopted Target")
    }
    return RockchipLoaderBindingReceipt(
      targetID: targetID,
      previousRevision: 1,
      currentRevision: 1,
      updated: true,
      selectionEvidenceSHA256: selection)
  }

  public func bindCurrentLoader(
    targetID: String,
    expectedBindingRevision: Int
  ) throws -> RockchipLoaderBindingReceipt {
    guard !targetID.isEmpty, expectedBindingRevision > 0,
      let target = try targetStore.find(targetID: targetID),
      target.bindingRevision == expectedBindingRevision
        || target.bindingRevision == expectedBindingRevision + 1
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "selected target or binding revision is stale")
    }
    let identities = try usbProbe.registeredDAYU200Identities()
    guard identities.count == 1, let identity = identities.first,
      identity.isRegisteredDAYU200Mode
    else {
      throw RockchipFlashExecutionError.admissionRejected(
        "exactly one registered DAYU200 USB identity is required for binding")
    }
    let currentIdentity = SHA256Hex.string(of: Data(identity.serial.utf8))
    if identity.isLoader {
      do {
        let confirmed = try loaderObserver.observeLoader(
          stableIdentitySHA256: currentIdentity,
          expectedUSBTopology: identity.topology,
          requestID: "bind-current-loader-\(targetID)-r\(expectedBindingRevision)")
        guard confirmed.serialDigestSHA256 == currentIdentity,
          confirmed.topology == identity.topology
        else {
          throw ArkForgeLoaderObservationFailure.identityMismatch
        }
      } catch {
        throw RockchipFlashExecutionError.admissionRejected(
          "ArkForge dual-source Loader observation is required for binding: \(error)")
      }
    }
    let existing = try bindingStore.loadExisting()
    let existingIdentity = SHA256Hex.string(of: Data(existing.serial.utf8))

    // A newly adopted board can coexist with an older board's singleton
    // active binding. Selecting that exact revision-1 target in the App is
    // the explicit switch: Runtime still requires one fresh USB identity,
    // exact target identity/connect-key equality, and a unique target record.
    // Historical same-identity bindings are deliberately excluded and remain
    // byte-for-byte unprepared as required by the compatibility contract.
    if target.bindingRevision == expectedBindingRevision,
      target.bindingRevision == 1,
      currentIdentity != existingIdentity,
      currentIdentity == target.stablePhysicalIdentitySHA256
    {
      let connectIdentity = SHA256Hex.string(of: Data(target.connectKey.utf8))
      let matchingTargets = try targetStore.list().filter {
        $0.bindingRevision == 1
          && $0.stablePhysicalIdentitySHA256 == currentIdentity
      }
      guard connectIdentity == currentIdentity,
        matchingTargets.map(\.targetID) == [targetID]
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "selected target does not uniquely match the current DAYU200 identity")
      }

      try Self.authorizeSelectedTarget(identity: identity, currentIdentity: currentIdentity)
      let selectionDigest = Self.selectionDigest(
        targetID: targetID,
        previousRevision: existing.revision,
        currentRevision: target.bindingRevision,
        previousIdentity: existingIdentity,
        currentIdentity: currentIdentity,
        currentTopology: identity.topology)
      let next = RockchipProductBindingSnapshot(
        revision: target.bindingRevision,
        serial: identity.serial,
        usbTopology: identity.topology,
        evidence: [
          Self.hdcNormalReadbackEvidence,
          "usb:vendor=\(RockchipProbeEvidence.rockUSBVendorID),profile=dayu200-cross-mode",
          "identity:serial-sha256=\(currentIdentity)",
          "binding:selected-target-id=\(targetID)",
          "binding:replaced-active-revision=\(existing.revision)",
          "identity:replaced-active-serial-sha256=\(existingIdentity)",
          "rebind:user-selection-sha256=\(selectionDigest)",
        ])
      let stored = try bindingStore.activateSelectedInitialTarget(
        expectedRevision: existing.revision,
        expectedSerialSHA256: existingIdentity,
        with: next)
      guard try stored.coversRuntimeTarget(target),
        try stored.matchesConfirmedLiveIdentity(identity)
      else {
        throw RockchipFlashExecutionError.productionConfigurationUnavailable(
          "selected target activation did not cover the fresh DAYU200 identity")
      }
      return RockchipLoaderBindingReceipt(
        targetID: targetID,
        previousRevision: target.bindingRevision,
        currentRevision: target.bindingRevision,
        updated: true,
        selectionEvidenceSHA256: selectionDigest)
    }

    if target.bindingRevision == expectedBindingRevision,
      existing.revision == expectedBindingRevision,
      existingIdentity == target.stablePhysicalIdentitySHA256,
      currentIdentity == existingIdentity,
      identity.topology == existing.usbTopology
    {
      let alreadyCovered =
        (try? existing.coversRuntimeTarget(target)) == true
        && (try? existing.matchesConfirmedLiveIdentity(identity)) == true
      let initialSelections = existing.evidence.compactMap { value -> String? in
        let prefix = "rebind:user-selection-sha256="
        return value.hasPrefix(prefix) ? String(value.dropFirst(prefix.count)) : nil
      }
      if alreadyCovered,
        existing.revision == 1,
        existing.evidence.contains("binding:selected-target-id=\(targetID)"),
        initialSelections.count == 1,
        let selection = initialSelections.first,
        RockchipDigestValidation.isCanonicalSHA256(selection)
      {
        return RockchipLoaderBindingReceipt(
          targetID: targetID,
          previousRevision: expectedBindingRevision,
          currentRevision: expectedBindingRevision,
          updated: false,
          selectionEvidenceSHA256: selection)
      }
      if alreadyCovered,
        let proof = try existing.loaderBindingRecoveryProof(),
        proof.currentRevision == expectedBindingRevision
      {
        return RockchipLoaderBindingReceipt(
          targetID: targetID,
          previousRevision: expectedBindingRevision,
          currentRevision: expectedBindingRevision,
          updated: false,
          selectionEvidenceSHA256: proof.selectionEvidenceSHA256)
      }
      if alreadyCovered,
        let selection = try existing.reactivationSelectionEvidence(targetID: targetID)
      {
        return RockchipLoaderBindingReceipt(
          targetID: targetID,
          previousRevision: expectedBindingRevision,
          currentRevision: expectedBindingRevision,
          updated: false,
          selectionEvidenceSHA256: selection)
      }

      throw RockchipFlashExecutionError.admissionRejected(
        "selected Loader binding does not carry current Runtime attestation")
    }

    guard identity.isLoader else {
      throw RockchipFlashExecutionError.admissionRejected(
        "the selected HDC-normal target has no active cross-mode binding")
    }

    // Switching the singleton binding away from an already-advanced target
    // used to make that target permanently unselectable even when its exact
    // Loader returned. Reactivation is not a legacy-binding migration: the
    // old binding bytes are absent and are never guessed. Runtime instead
    // requires (1) one fresh exact Loader, (2) one unique current target, and
    // (3) correlated owner-only typed history proving that this same target,
    // revision and Loader identity previously carried the retained HDC route.
    if target.bindingRevision == expectedBindingRevision,
      target.bindingRevision > 1,
      currentIdentity != existingIdentity,
      currentIdentity == target.stablePhysicalIdentitySHA256
    {
      _ = try existing.runtimeTargetLineageAdvance()
      let matchingTargets = try targetStore.list().filter {
        $0.bindingRevision == target.bindingRevision
          && $0.stablePhysicalIdentitySHA256 == currentIdentity
      }
      guard matchingTargets.map(\.targetID) == [targetID],
        let proof = try reactivationProofSource.proof(for: target)
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "selected historical target has no complete Runtime reactivation proof")
      }
      let connectIdentity = SHA256Hex.string(of: Data(target.connectKey.utf8))
      guard proof.targetID == targetID,
        proof.bindingRevision == target.bindingRevision,
        proof.stableLoaderIdentitySHA256 == currentIdentity,
        proof.hdcConnectKey == target.connectKey,
        proof.hdcIdentitySHA256 == connectIdentity,
        RockchipDigestValidation.isCanonicalSHA256(
          proof.currentBindingIntentSHA256),
        RockchipDigestValidation.isCanonicalSHA256(
          proof.hdcRouteReceiptSHA256),
        !proof.hdcUSBTopology.isEmpty,
        proof.hdcUSBTopology.utf8.allSatisfy({ (48...57).contains($0) })
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "selected historical target Runtime proof does not match its current binding")
      }

      try Self.authorizeSelectedTarget(identity: identity, currentIdentity: currentIdentity)
      let selectionDigest = Self.selectionDigest(
        targetID: targetID,
        previousRevision: existing.revision,
        currentRevision: target.bindingRevision,
        previousIdentity: existingIdentity,
        currentIdentity: currentIdentity,
        currentTopology: identity.topology)
      let next = RockchipProductBindingSnapshot(
        revision: target.bindingRevision,
        serial: identity.serial,
        usbTopology: identity.topology,
        evidence: [
          "product:e0-iokit-single-loader-readback",
          "usb:vendor=\(RockchipProbeEvidence.rockUSBVendorID),profile=dayu200-cross-mode",
          "identity:serial-sha256=\(currentIdentity)",
          "identity:hdc-normal-alias-sha256=\(proof.hdcIdentitySHA256)",
          "binding:hdc-normal-alias-usb-topology=\(proof.hdcUSBTopology)",
          "binding:reactivated-target-id=\(targetID)",
          "binding:reactivation-current-intent-sha256=\(proof.currentBindingIntentSHA256)",
          "binding:reactivation-route-receipt-sha256=\(proof.hdcRouteReceiptSHA256)",
          "binding:replaced-active-revision=\(existing.revision)",
          "identity:replaced-active-serial-sha256=\(existingIdentity)",
          "rebind:user-selection-sha256=\(selectionDigest)",
        ])
      let stored = try bindingStore.activateSelectedTarget(
        expectedRevision: existing.revision,
        expectedSerialSHA256: existingIdentity,
        with: next)
      guard try stored.coversRuntimeTarget(target),
        try stored.matchesConfirmedLiveIdentity(identity),
        try stored.confirmedHDCNormalAlias()?.identitySHA256 == connectIdentity
      else {
        throw RockchipFlashExecutionError.productionConfigurationUnavailable(
          "reactivated target binding did not cover its fresh Loader and durable HDC route")
      }
      return RockchipLoaderBindingReceipt(
        targetID: targetID,
        previousRevision: target.bindingRevision,
        currentRevision: target.bindingRevision,
        updated: true,
        selectionEvidenceSHA256: selectionDigest)
    }

    if target.bindingRevision == expectedBindingRevision + 1,
      existing.revision == target.bindingRevision,
      currentIdentity == target.stablePhysicalIdentitySHA256,
      try existing.coversRuntimeTarget(target),
      try existing.matchesConfirmedLiveIdentity(identity),
      let lineage = try existing.runtimeTargetLineageAdvance()
    {
      let evidence = Self.selectionDigest(
        targetID: targetID,
        previousRevision: expectedBindingRevision,
        currentRevision: target.bindingRevision,
        previousIdentity: lineage.previousStableIdentitySHA256,
        currentIdentity: currentIdentity,
        currentTopology: identity.topology)
      return RockchipLoaderBindingReceipt(
        targetID: targetID,
        previousRevision: expectedBindingRevision,
        currentRevision: target.bindingRevision,
        updated: false,
        selectionEvidenceSHA256: evidence)
    }

    // The HDC-normal alias this binding will carry.
    //
    // Taken from the binding being replaced when it has one, and otherwise
    // established from the target's own connect key. That second path is what
    // makes a cross-mode binding reachable at all after identity drift.
    //
    // A DAYU200's identities are not stable facts. Measured on one board over
    // one bench session: the Loader serial moved 718d93bab7… → 94a25a89c9…,
    // the hdc-normal connect key …834a7c4900 → …874bbf4900, and the USB
    // topology 18874368 → 17956864 on a replug. Every one of those is matched
    // by equality somewhere, so any of them drifting refuses every later
    // admission — and the only path that republishes the binding used to
    // require `confirmedHDCNormalAlias()`, which is its own output. A board
    // whose identity moved could therefore never be rebound: the repair
    // needed the thing that was broken.
    //
    // Refusing drift stays the default everywhere else. What this adds is a
    // way to say yes, from any state, with the replaced values recorded.
    let priorAlias = try existing.confirmedHDCNormalAlias()
    let hdcAlias: (identitySHA256: String, usbTopology: String)
    if let priorAlias {
      guard target.bindingRevision == expectedBindingRevision,
        existing.revision == expectedBindingRevision,
        existingIdentity == target.stablePhysicalIdentitySHA256,
        currentIdentity != existingIdentity
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "selected target has no migratable HDC-to-Loader binding lineage")
      }
      hdcAlias = priorAlias
    } else {
      // First cross-mode binding for this target. Both halves of the alias
      // describe the board's hdc-normal personality, so both must be read from
      // an hdc-normal observation: the identity from the target's own connect
      // key — the address the device answers on in hdc-normal — and the
      // topology from the binding this call is replacing, which recorded the
      // port while the board was in hdc-normal.
      //
      // `identity.topology` is the wrong source here even though it is the
      // freshest reading, because `identity` is the Loader that is attached
      // right now and a DAYU200 changes both its serial and its IOKit topology
      // between the two personalities (see `RockchipDeviceBinding`). Measured
      // on the bench board 2026-09-07 while it sat in Loader: hdc-normal
      // 150100424a544434520325874bbf4900 at port 2097152, Loader
      // 1160102311220451 at port 1179648. Writing the Loader port under
      // `binding:hdc-normal-alias-usb-topology=` makes it the post-flash
      // hdc-normal reconnect expectation, so the restore would look for the
      // board at a port it only ever occupies while in Loader.
      //
      // A binding that never saw this board in hdc-normal has no such port to
      // offer and is refused rather than guessed at, which keeps a Loader-only
      // board blocked before any write instead of after the reboot.
      guard target.bindingRevision == expectedBindingRevision,
        !target.connectKey.isEmpty,
        existing.evidence.contains(Self.hdcNormalReadbackEvidence),
        !existing.usbTopology.isEmpty,
        existing.usbTopology.utf8.allSatisfy({ (48...57).contains($0) })
      else {
        throw RockchipFlashExecutionError.admissionRejected(
          "first cross-mode binding needs a matching binding revision and an hdc-normal port "
            + "observed under this binding")
      }
      hdcAlias = (
        identitySHA256: SHA256Hex.string(of: Data(target.connectKey.utf8)),
        usbTopology: existing.usbTopology
      )
    }
    let targetConnectIdentity = SHA256Hex.string(of: Data(target.connectKey.utf8))
    guard targetConnectIdentity == hdcAlias.identitySHA256 else {
      throw RockchipFlashExecutionError.admissionRejected(
        "selected target connect key does not match its durable HDC-normal alias")
    }
    // Which identity names the target being migrated.
    //
    // On a lineage migration it is the binding's own previous identity: the
    // point of the check is that exactly one target sat at that identity, so
    // the edge being drawn is unambiguous. On a first cross-mode bind the
    // binding and the target were never linked, so that identity says nothing
    // about this target — the unambiguity that matters is the target's own.
    let lineageIdentity = priorAlias == nil
      ? target.stablePhysicalIdentitySHA256
      : existingIdentity
    let matchingLineageTargets = try targetStore.list().filter {
      $0.bindingRevision == expectedBindingRevision
        && $0.stablePhysicalIdentitySHA256 == lineageIdentity
    }
    guard matchingLineageTargets.map(\.targetID) == [targetID] else {
      throw RockchipFlashExecutionError.admissionRejected(
        "selected target binding lineage is missing or ambiguous")
    }

    try Self.authorizeSelectedTarget(identity: identity, currentIdentity: currentIdentity)

    // The revision this replaces is the binding's own, which is the target's
    // only when a lineage already links them. On a first cross-mode bind the
    // two are independent, and using the target's number here would make the
    // store's compare-and-swap fail against a binding that is simply younger.
    let replacedRevision = existing.revision
    // The published revision must be one past the edge this binding describes,
    // because `runtimeTargetLineageAdvance` re-derives the edge from the
    // document and requires `revision == previousRevision + 1`.
    //
    // On a migration those are the same number: the binding's own history is
    // the edge. On a first cross-mode bind the edge is the *target's*, so the
    // published revision follows the target — otherwise the document says
    // "revision 2 follows revision 3", which is not a lineage anyone can read.
    // The binding's own version: strictly one past the document it replaces,
    // which is what the store's compare-and-swap requires.
    let nextRevision = replacedRevision + 1
    // The target-side edge this bind draws. On a migration it is the same
    // pair; on a first cross-mode bind the target has its own numbering and
    // recording it separately is what keeps the two from contradicting.
    let targetPreviousRevision = target.bindingRevision
    let targetCurrentRevision = target.bindingRevision + 1
    let selectionDigest = Self.selectionDigest(
      targetID: targetID,
      previousRevision: replacedRevision,
      currentRevision: nextRevision,
      previousIdentity: existingIdentity,
      currentIdentity: currentIdentity,
      currentTopology: identity.topology)
    let next = RockchipProductBindingSnapshot(
      revision: nextRevision,
      serial: identity.serial,
      usbTopology: identity.topology,
      evidence: [
        "product:e0-iokit-single-loader-readback",
        "usb:vendor=\(RockchipProbeEvidence.rockUSBVendorID),profile=dayu200-cross-mode",
        "identity:serial-sha256=\(currentIdentity)",
        // On a first cross-mode bind the edge being drawn is the target's,
        // not the replaced binding's: `advanceBindingLineage` looks the
        // previous identity up in the target store and requires its revision
        // to match, so describing the younger binding here would name a
        // target state that never existed.
        "identity:previous-serial-sha256=\(priorAlias == nil ? target.stablePhysicalIdentitySHA256 : existingIdentity)",
        "binding:previous-revision=\(replacedRevision)",
        "binding:target-previous-revision=\(targetPreviousRevision)",
        "binding:target-current-revision=\(targetCurrentRevision)",
        "binding:previous-usb-topology=\(existing.usbTopology)",
        "identity:hdc-normal-alias-sha256=\(hdcAlias.identitySHA256)",
        "binding:hdc-normal-alias-usb-topology=\(hdcAlias.usbTopology)",
        "rebind:user-selection-sha256=\(selectionDigest)",
      ])
    let stored = try bindingStore.replace(
      expectedRevision: replacedRevision,
      expectedSerialSHA256: existingIdentity,
      with: next)
    guard let advance = try stored.runtimeTargetLineageAdvance() else {
      throw RockchipFlashExecutionError.productionConfigurationUnavailable(
        "persisted Loader binding did not produce an adjacent target advance")
    }
    let advanced = try targetStore.advanceBindingLineage(advance)
    guard advanced.record.targetID == targetID,
      // The target advances on its own numbering, which is the edge this bind
      // drew — not the binding document's version.
      advanced.record.bindingRevision == targetCurrentRevision,
      advanced.record.stablePhysicalIdentitySHA256 == currentIdentity
    else {
      throw RockchipFlashExecutionError.productionConfigurationUnavailable(
        "Runtime target did not advance to the persisted Loader binding")
    }
    return RockchipLoaderBindingReceipt(
      targetID: targetID,
      previousRevision: expectedBindingRevision,
      currentRevision: nextRevision,
      updated: true,
      selectionEvidenceSHA256: selectionDigest)
  }

  private static func selectionDigest(
    targetID: String,
    previousRevision: Int,
    currentRevision: Int,
    previousIdentity: String,
    currentIdentity: String,
    currentTopology: String
  ) -> String {
    SHA256Hex.string(
      of: Data(
        [
          "rockchip-loader-user-selection",
          targetID,
          String(previousRevision),
          String(currentRevision),
          previousIdentity,
          currentIdentity,
          currentTopology,
        ].joined(separator: "\n").utf8))
  }

  private static func authorizeSelectedTarget(
    identity: RockchipProductUSBIdentity,
    currentIdentity: String
  ) throws {
    let mode = identity.isLoader ? "loader" : "hdc-normal"
    let candidateID = "dayu200-\(mode)-\(currentIdentity.prefix(12))"
    let candidateEvidence = [
      Self.hdcNormalReadbackEvidence,
      "identity:serial-sha256=\(currentIdentity)",
      "binding:usb-topology=\(identity.topology)",
      "mode:\(mode)",
    ]
    let snapshot = try DeviceIdentitySnapshot(attributes: [
      "serial": .string(identity.serial),
      "usbTopology": .string(identity.topology),
      "mode": .string(mode),
    ])
    let candidate = try DeviceRebindCandidate(
      candidateID: candidateID,
      connectKey: identity.topology,
      transport: .usb,
      identitySnapshot: snapshot,
      evidence: candidateEvidence,
      usbEvidence: USBRebindEvidence(
        serialMatches: false,
        daemonFingerprintMatches: false,
        topologyMatches: false,
        expectedModeMatches: true,
        modelBuildMatches: false))
    let context = DeviceRebindContext(
      transport: .usb,
      disconnected: true,
      endpointExplicitlyAdded: true,
      expectedModeTransition: true,
      candidates: [candidate],
      userConfirmedCandidateID: candidateID)
    try DeviceRebindPolicy.authorizePersistence(
      context: context, selectedCandidate: candidate, confirmedBy: .user)
  }
}
