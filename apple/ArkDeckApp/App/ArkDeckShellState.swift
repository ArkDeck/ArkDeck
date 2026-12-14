import AppKit
import ArkDeckClientKit
import Foundation
import Observation
import SwiftUI
import os

/// Lightweight `@MainActor` observation bridge for AppKit controllers reading
/// `@Observable` models without polling or Combine boilerplate.
@MainActor
final class MainActorObservation {
  private let cancelled = OSAllocatedUnfairLock(initialState: false)
  private let apply: @MainActor () -> Void

  init(_ apply: @escaping @MainActor () -> Void) {
    self.apply = apply
    observe()
  }

  deinit {
    cancelled.withLock { $0 = true }
  }

  nonisolated func cancel() {
    cancelled.withLock { $0 = true }
  }

  private func observe() {
    guard !cancelled.withLock({ $0 }) else { return }
    withObservationTracking {
      apply()
    } onChange: { [weak self] in
      Task { @MainActor [weak self] in
        self?.observe()
      }
    }
  }
}

/// Shell navigation is presentation vocabulary owned by the App target; the
/// domain package deliberately knows nothing about it.
enum ArkDeckNavigationItem: String, CaseIterable, Hashable, Identifiable, Sendable {
  case overview
  case flash
  case debug
  case uiDump
  case trace
  case device
  case diagnostics
  case history

  var id: String { rawValue }

  var localizationKey: String {
    switch self {
    case .overview: "app.navigation.overview"
    case .flash: "app.navigation.flash"
    case .debug: "app.navigation.debug"
    case .uiDump: "app.navigation.uiDump"
    case .trace: "app.navigation.trace"
    case .device: "app.navigation.device"
    case .diagnostics: "app.navigation.diagnostics"
    case .history: "app.navigation.history"
    }
  }

  var localizedTitle: String {
    String(localized: String.LocalizationValue(localizationKey))
  }

  /// §14: every route names its stable product capability. The switch is
  /// exhaustive, so a new route cannot ship without an entry in the shared
  /// registry that the coverage manifest is generated from.
  var productCapability: AppNavigationCapability {
    switch self {
    case .overview: .overview
    case .flash: .flash
    case .debug: .debug
    case .uiDump: .uiDump
    case .trace: .trace
    case .device: .device
    case .diagnostics: .diagnostics
    case .history: .history
    }
  }

  var systemImageName: String {
    switch self {
    case .overview: "rectangle.grid.2x2"
    case .flash: "bolt"
    case .debug: "terminal"
    case .uiDump: "rectangle.3.group"
    case .trace: "waveform.path.ecg"
    case .device: "iphone"
    case .diagnostics: "waveform.path"
    case .history: "clock.arrow.circlepath"
    }
  }

  var shortcutKey: String {
    switch self {
    case .overview: "1"
    case .flash: "2"
    case .debug: "3"
    case .uiDump: "4"
    case .trace: "5"
    case .device: "6"
    case .diagnostics: "7"
    case .history: "8"
    }
  }

  var accessibilityIdentifier: String { "app.navigation.\(rawValue)" }
}

/// A sidebar choice: one of the fixed workspaces, or a device row. A device
/// row is a navigation destination for that device's detail. It never becomes
/// an implicit target scope for a workflow workspace.
enum ShellSelection: Hashable {
  case navigation(ArkDeckNavigationItem)
  case device(connectKey: String)

  var storageValue: String {
    switch self {
    case .navigation(let item): return item.rawValue
    case .device(let connectKey): return "device:\(connectKey)"
    }
  }

  init(storageValue: String) {
    if storageValue.hasPrefix("device:") {
      self = .device(connectKey: String(storageValue.dropFirst("device:".count)))
    } else if storageValue == "toolkit" {
      self = .navigation(.device)
    } else {
      self = .navigation(ArkDeckNavigationItem(rawValue: storageValue) ?? .overview)
    }
  }
}

/// Bridges menu-bar and toolbar keyboard actions between AppKit windows and
/// whichever workspace (AppKit or SwiftUI) is currently visible.
@Observable
final class WorkspaceCommandCenter {
  var searchAction: WorkspaceKeyboardAction?
  var refreshAction: WorkspaceKeyboardAction?
  var rightInspectorToggleAction: (() -> Void)?
  var isRightInspectorVisible: Bool = true
  var canToggleRightInspector: Bool = false

  private var searchOwner: ObjectIdentifier?
  private var refreshOwner: ObjectIdentifier?
  private var inspectorOwner: ObjectIdentifier?

  func setSearch(_ action: WorkspaceKeyboardAction?, owner: ObjectIdentifier? = nil) {
    searchOwner = owner
    searchAction = action
  }

  func clearSearch(owner: ObjectIdentifier) {
    guard searchOwner == owner else { return }
    searchAction = nil
    searchOwner = nil
  }

  func setRefresh(_ action: WorkspaceKeyboardAction?, owner: ObjectIdentifier? = nil) {
    refreshOwner = owner
    refreshAction = action
  }

  func clearRefresh(owner: ObjectIdentifier) {
    guard refreshOwner == owner else { return }
    refreshAction = nil
    refreshOwner = nil
  }

  func setRightInspector(
    available: Bool,
    visible: Bool = true,
    owner: ObjectIdentifier? = nil,
    toggle: (() -> Void)?
  ) {
    inspectorOwner = owner
    canToggleRightInspector = available
    isRightInspectorVisible = visible
    rightInspectorToggleAction = toggle
  }

  func clearRightInspector(owner: ObjectIdentifier) {
    guard inspectorOwner == owner else { return }
    canToggleRightInspector = false
    rightInspectorToggleAction = nil
    inspectorOwner = nil
  }

  func clearWorkspaceScopedCommands() {
    searchAction = nil
    searchOwner = nil
    refreshAction = nil
    refreshOwner = nil
    canToggleRightInspector = false
    rightInspectorToggleAction = nil
    inspectorOwner = nil
  }
}

/// Coordinates opening auxiliary AppKit windows (Settings, Trace Viewer,
/// Trace Keyboard Shortcuts, Main Window) from both AppKit and SwiftUI views.
@MainActor
final class ArkDeckWindowRouter {
  static let shared = ArkDeckWindowRouter()

  var onOpenMainWindow: (() -> Void)?
  var onOpenSettings: (() -> Void)?
  var onOpenTraceViewer: (() -> Void)?
  var onOpenTraceShortcuts: (() -> Void)?
  var onOpenTraceFile: ((URL) -> Void)?
  var commandCenter: WorkspaceCommandCenter?

  func openMainWindow() { onOpenMainWindow?() }
  func openSettings() { onOpenSettings?() }
  func openTraceViewer() { onOpenTraceViewer?() }
  func openTraceShortcuts() { onOpenTraceShortcuts?() }
  func openTraceFile(_ url: URL) { onOpenTraceFile?(url) }
}

private struct WorkspaceCommandRegistrationModifier: ViewModifier {
  let search: WorkspaceKeyboardAction?
  let refresh: WorkspaceKeyboardAction?
  @State private var ownerToken = NSObject()

  func body(content: Content) -> some View {
    content
      .onAppear { publish() }
      .onChange(of: search?.title) { _, _ in publish() }
      .onChange(of: search?.isEnabled) { _, _ in publish() }
      .onChange(of: refresh?.title) { _, _ in publish() }
      .onChange(of: refresh?.isEnabled) { _, _ in publish() }
      .onDisappear {
        let id = ObjectIdentifier(ownerToken)
        ArkDeckWindowRouter.shared.commandCenter?.clearSearch(owner: id)
        ArkDeckWindowRouter.shared.commandCenter?.clearRefresh(owner: id)
      }
  }

  private func publish() {
    let id = ObjectIdentifier(ownerToken)
    if let search {
      ArkDeckWindowRouter.shared.commandCenter?.setSearch(search, owner: id)
    } else {
      ArkDeckWindowRouter.shared.commandCenter?.clearSearch(owner: id)
    }
    if let refresh {
      ArkDeckWindowRouter.shared.commandCenter?.setRefresh(refresh, owner: id)
    } else {
      ArkDeckWindowRouter.shared.commandCenter?.clearRefresh(owner: id)
    }
  }
}

extension View {
  func registerWorkspaceCommands(
    search: WorkspaceKeyboardAction? = nil,
    refresh: WorkspaceKeyboardAction? = nil
  ) -> some View {
    modifier(WorkspaceCommandRegistrationModifier(search: search, refresh: refresh))
  }
}

/// Central `@Observable` coordinator for the main window shell. Preserves all
/// lazy model initialization, startup timing, device observation fan-out, and
/// history continuation semantics while driving native AppKit controllers.
@Observable
final class ArkDeckShellController {
  private static let selectionDefaultsKey = "app.shell.selection"
  private static let resetsShellSelection = ProcessInfo.processInfo.arguments.contains(
    "--ui-test-reset-shell-selection")

  let models: ArkDeckAppModelStore
  let commandCenter = WorkspaceCommandCenter()

  private(set) var selection: ShellSelection
  var isJobInspectorExpanded = false
  var requestedHistoryJobID: String?
  var preparedContinuation: RuntimeWorkspaceContinuation?
  var forwardedTraceContextID: String?
  var forwardedDiagnosticsContextID: String?

  @ObservationIgnored private var startupCompleted = false
  @ObservationIgnored private var observations: [MainActorObservation] = []

  init(models: ArkDeckAppModelStore) {
    self.models = models
    if Self.resetsShellSelection {
      selection = .navigation(.overview)
    } else if let saved = UserDefaults.standard.string(forKey: Self.selectionDefaultsKey) {
      selection = ShellSelection(storageValue: saved)
    } else {
      selection = .navigation(.overview)
    }
    ArkDeckWindowRouter.shared.commandCenter = commandCenter
    installObservers()
  }

  var selectedNavigationItem: ArkDeckNavigationItem {
    if case .navigation(let item) = selection { return item }
    return .overview
  }

  var detailTitle: String {
    if case .device(let connectKey) = selection {
      let candidate = models.deviceList.candidate(forConnectKey: connectKey)
      return candidate.map(models.deviceList.displayName(for:)) ?? connectKey
    }
    return selectedNavigationItem.localizedTitle
  }

  var visibleHistoryContext: RuntimeHistoryWorkspaceContext? {
    guard let context = models.reopenedHistoryContext,
      navigationItem(for: context.workspaceKind) == selectedNavigationItem
        || (selectedNavigationItem == .trace && forwardedTraceContextID == context.id)
        || (selectedNavigationItem == .diagnostics && forwardedDiagnosticsContextID == context.id)
    else { return nil }
    return context
  }

  func select(_ newSelection: ShellSelection) {
    guard newSelection != selection else { return }
    let previous = selection
    selection = newSelection
    if !Self.resetsShellSelection {
      UserDefaults.standard.set(newSelection.storageValue, forKey: Self.selectionDefaultsKey)
    }
    commandCenter.clearWorkspaceScopedCommands()
    cancelAuthorizationWaitIfLeaving(previous: previous, current: newSelection)
    if models.deviceList.presentation.availability != .checking {
      refreshVisibleProjection(for: newSelection)
    }
  }

  func selectNavigation(_ item: ArkDeckNavigationItem) {
    select(.navigation(item))
  }

  func toggleJobInspector() {
    isJobInspectorExpanded.toggle()
  }

  func openHistory() {
    requestedHistoryJobID = nil
    select(.navigation(.history))
  }

  func openHistoryJob(_ jobID: String) {
    requestedHistoryJobID = jobID
    select(.navigation(.history))
  }

  func dismissHistoryContext(_ context: RuntimeHistoryWorkspaceContext) {
    if context.workspaceKind == .device {
      models.deviceWorkspace.dismissHistoryContext()
    }
    models.reopenedHistoryContext = nil
  }

  func prepareContinuation(_ draft: RuntimeWorkspaceContinuation) {
    preparedContinuation = draft
    models.reopenedHistoryContext = nil
    select(.navigation(navigationItem(for: draft.workspaceKind)))
  }

  func openHistoryWorkspace(_ context: RuntimeHistoryWorkspaceContext) {
    forwardedTraceContextID = nil
    forwardedDiagnosticsContextID = nil
    models.reopenedHistoryContext = context
    let item = navigationItem(for: context.workspaceKind)
    select(.navigation(item))

    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, self.visibleHistoryContext?.id == context.id else { return }
      switch context.workspaceKind {
      case .flash:
        self.models.flashWorkspace.focusHistoryContext(context)
      case .viewer:
        self.models.uiDumpWorkspace.openHistoryContext(context)
      case .trace:
        self.models.traceWorkspace.openHistoryContext(context)
      case .debug:
        self.models.debugWorkspace.rememberHistoryContext(context)
      case .device:
        self.models.deviceWorkspace.openHistoryContext(context)
      case .diagnostics:
        self.models.diagnosticsWorkspace.openHistoryContext(context)
      }
    }
  }

  func openHistoryDiagnostics(_ context: RuntimeHistoryWorkspaceContext) {
    guard context.operationReference == "capture.diagnostics@1" else { return }
    forwardedTraceContextID = nil
    forwardedDiagnosticsContextID = context.id
    models.reopenedHistoryContext = context
    select(.navigation(.diagnostics))
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, self.selectedNavigationItem == .diagnostics,
        self.visibleHistoryContext == context
      else { return }
      self.models.diagnosticsWorkspace.openHistoryContext(context)
    }
  }

  func openForwardedTraceContext(_ context: RuntimeHistoryWorkspaceContext) {
    forwardedTraceContextID = context.id
    models.reopenedHistoryContext = context
    select(.navigation(.trace))
    Task { @MainActor [weak self] in
      await Task.yield()
      guard let self, self.selectedNavigationItem == .trace,
        self.visibleHistoryContext == context
      else { return }
      self.models.traceWorkspace.openHistoryContext(context)
    }
  }

  func navigationItem(for kind: RuntimeWorkspaceKind) -> ArkDeckNavigationItem {
    switch kind {
    case .flash: .flash
    case .viewer: .uiDump
    case .trace: .trace
    case .diagnostics: .diagnostics
    case .debug: .debug
    case .device: .device
    }
  }

  func refreshCurrentWorkspace() {
    if let registered = commandCenter.refreshAction, registered.isEnabled {
      registered.perform()
      return
    }
    switch selection {
    case .device:
      models.deviceList.refresh()
    case .navigation(.overview):
      models.refreshHDCDiagnostics()
      models.refreshOverviewCapabilities()
      models.overviewRemoteServer.load(targetID: models.overviewCapabilityTargetID)
      models.runtimeHistory.refresh()
    case .navigation(.flash):
      models.flashWorkspace.refresh()
      models.runtimeHistory.refresh()
    case .navigation(.debug):
      models.debugWorkspace.refresh()
    case .navigation(.uiDump):
      models.uiDumpWorkspace.refresh()
    case .navigation(.trace):
      models.traceWorkspace.refresh()
    case .navigation(.device):
      models.deviceList.refresh()
    case .navigation(.diagnostics):
      models.deviceList.refresh()
    case .navigation(.history):
      models.runtimeHistory.refresh()
    }
  }

  var isCurrentWorkspaceRefreshing: Bool {
    switch selection {
    case .device:
      return models.deviceList.isRefreshing
    case .navigation(.overview):
      return models.isHDCDiagnosticsRefreshing
        || models.isOverviewCapabilitiesRefreshing
        || models.runtimeHistory.isRefreshInFlight
    case .navigation(.flash):
      return models.flashWorkspace.isRefreshing
        || models.flashWorkspace.isPreparingPlan
        || models.runtimeHistory.isRefreshInFlight
    case .navigation(.debug):
      return models.debugWorkspace.isRefreshing
    case .navigation(.uiDump):
      return models.uiDumpWorkspace.isRefreshing || models.uiDumpWorkspace.isCapturing
    case .navigation(.trace):
      return models.traceWorkspace.isRefreshing
    case .navigation(.device), .navigation(.diagnostics):
      return models.deviceList.isRefreshing
    case .navigation(.history):
      return models.runtimeHistory.isRefreshInFlight
    }
  }

  var currentRefreshAccessibilityIdentifier: String {
    switch selection {
    case .navigation(.overview): "hdc.devices.refresh"
    case .navigation(.flash): "flash.refresh"
    case .navigation(.debug): "debug.refresh"
    case .navigation(.uiDump): "viewer.refresh"
    case .navigation(.trace): "trace.refresh"
    case .navigation(.history): "history.refresh"
    case .navigation(.device), .navigation(.diagnostics), .device: "device.toolbar.refresh"
    }
  }

  var currentRefreshTitle: String {
    switch selection {
    case .navigation(.overview): String(localized: "hdc.devices.refresh")
    case .navigation(.flash): flashText("flash.action.refresh")
    case .navigation(.debug): DebugL10n.text("debug.action.refresh")
    case .navigation(.uiDump): viewerText("viewer.toolbar.refresh")
    case .navigation(.trace): traceString("trace.action.refresh")
    case .navigation(.history):
      String(localized: String.LocalizationValue("history.action.refresh"), table: "HistoryLocalizable")
    case .navigation(.device), .navigation(.diagnostics), .device:
      String(localized: "app.toolbar.deviceCapsule.refreshDevices")
    }
  }

  func presentRenameSheet(for candidate: DeviceCandidatePresentation, in window: NSWindow?) {
    select(.device(connectKey: candidate.connectKey))
    let alert = NSAlert()
    alert.messageText = deviceString("device.rename.title")
    alert.informativeText = deviceString("device.rename.message")
    let commitButton = alert.addButton(withTitle: deviceString("device.rename.commit"))
    commitButton.setAccessibilityIdentifier("device.rename.commit")
    alert.addButton(withTitle: deviceString("device.rename.cancel"))

    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.placeholderString = deviceString("device.rename.field")
    field.stringValue = models.deviceList.displayName(for: candidate)
    field.setAccessibilityIdentifier("device.rename.name")
    field.setAccessibilityLabel(deviceString("device.rename.field"))
    alert.accessoryView = field

    let validator = RenameFieldValidator(
      field: field,
      commitButton: commitButton,
      validate: { [deviceList = models.deviceList] text in
        deviceList.canUseDisplayName(text)
      })
    field.delegate = validator
    commitButton.isEnabled = models.deviceList.canUseDisplayName(field.stringValue)

    let complete: (NSApplication.ModalResponse) -> Void = { [weak self, validator] response in
      _ = validator
      guard response == .alertFirstButtonReturn, let self else { return }
      let value = String(field.stringValue.prefix(DeviceListViewModel.maximumDisplayNameLength))
      _ = self.models.deviceList.renameCandidate(withConnectKey: candidate.connectKey, to: value)
    }

    if let window {
      alert.beginSheetModal(for: window, completionHandler: complete)
      window.makeFirstResponder(field)
    } else {
      complete(alert.runModal())
    }
  }

  func notifyWindowAppeared() {
    if let request = models.consumeRequestedNavigation() {
      select(.navigation(request))
    }
    AppStartupPerformance.firstWindowAppeared()
  }

  func notifyWindowClosing() {
    models.deviceList.stopLiveObservation()
    for token in observations { token.cancel() }
    observations.removeAll()
  }

  func deviceDisplayNames(_ observation: DeviceListPresentation) -> [String: String] {
    var names: [String: String] = [:]
    for candidate in observation.candidates {
      guard let targetID = candidate.adoptedTargetID else { continue }
      names[targetID] = models.deviceList.displayName(for: candidate)
    }
    return names
  }

  func publishDeviceObservation(_ observation: DeviceListPresentation) {
    let effective = ViewerUIFixture.deviceObservation() ?? observation
    if models.hasInitializedOverviewCapabilities {
      models.applyOverviewDeviceObservation(observation)
    }
    if models.hasInitializedUIDumpWorkspace {
      models.uiDumpWorkspace.applyDeviceObservation(
        effective, names: deviceDisplayNames(effective))
    }
    if models.hasInitializedHDCDiagnostics {
      models.applyHDCDiagnosticsDeviceObservation(observation)
    }
    if case .navigation(.trace) = selection {
      models.traceWorkspace.applyDeviceObservation(
        observation, names: deviceDisplayNames(observation))
    }
    if models.hasInitializedDeviceWorkspace {
      models.deviceWorkspace.publish(deviceObservation: observation)
    }
    if models.hasInitializedDiagnosticsWorkspace {
      models.diagnosticsWorkspace.publish(deviceObservation: observation)
    }
  }

  func refreshVisibleProjection(for targetSelection: ShellSelection) {
    let observation = models.deviceList.presentation
    switch targetSelection {
    case .device:
      break
    case .navigation(.overview):
      models.applyHDCDiagnosticsDeviceObservation(observation)
      models.applyOverviewDeviceObservation(observation)
      models.refreshHDCDiagnostics()
      models.refreshOverviewCapabilities()
      models.runtimeHistory.refresh()
    case .navigation(.history):
      models.runtimeHistory.refresh()
    case .navigation(.flash):
      models.flashWorkspace.refresh()
    case .navigation(.debug):
      models.debugWorkspace.refresh()
    case .navigation(.uiDump):
      let effective = ViewerUIFixture.deviceObservation() ?? observation
      models.uiDumpWorkspace.applyDeviceObservation(
        effective, names: deviceDisplayNames(effective))
      models.uiDumpWorkspace.refresh()
    case .navigation(.trace):
      models.traceWorkspace.applyDeviceObservation(
        observation, names: deviceDisplayNames(observation))
      models.traceWorkspace.refresh()
    case .navigation(.device):
      models.deviceWorkspace.publish(deviceObservation: observation)
    case .navigation(.diagnostics):
      models.diagnosticsWorkspace.publish(deviceObservation: observation)
    }
  }

  private func cancelAuthorizationWaitIfLeaving(previous: ShellSelection, current: ShellSelection) {
    let waitedKey: String?
    switch models.deviceList.authorizationWait {
    case .idle: waitedKey = nil
    case .polling(let key, _), .timedOut(let key), .unavailable(let key, _): waitedKey = key
    }
    guard let waitedKey else { return }
    if case .device(waitedKey) = current { return }
    models.deviceList.cancelAuthorizationWait()
  }

  private func installObservers() {
    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      if let request = self.models.requestedNavigation {
        self.select(.navigation(request))
        _ = self.models.consumeRequestedNavigation()
      }
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let observation = self.models.deviceList.presentation
      self.publishDeviceObservation(observation)
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      guard self.models.deviceList.startupInformationReady, !self.startupCompleted else { return }
      self.startupCompleted = true
      Task { @MainActor [weak self] in
        guard let self else { return }
        if Self.resetsShellSelection {
          self.selection = .navigation(.overview)
        }
        await Task.yield()
        self.models.runtimeHistory.refresh()
        self.models.autoUpdate.startup()
        ApplicationIconChoice.applyStoredSelection()
        self.publishDeviceObservation(self.models.deviceList.presentation)
        self.refreshVisibleProjection(for: self.selection)
        // The toolbar is visible even when the last workspace was not Overview.
        if !self.models.hasInitializedHDCDiagnostics {
          self.models.applyHDCDiagnosticsDeviceObservation(self.models.deviceList.presentation)
          self.models.refreshHDCDiagnostics()
        }
        self.models.deviceList.startLiveObservation()
      }
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let viewerCapturing = self.models.hasInitializedUIDumpWorkspace
        ? self.models.uiDumpWorkspace.isCapturing : false
      let deviceCapturing = self.models.hasInitializedDeviceWorkspace
        ? self.models.deviceWorkspace.isCapturing : false
      self.models.deviceList.setLiveObservationPaused(viewerCapturing || deviceCapturing)
    })
  }
}

private final class RenameFieldValidator: NSObject, NSTextFieldDelegate {
  private weak var field: NSTextField?
  private weak var commitButton: NSButton?
  private let validate: (String) -> Bool

  init(field: NSTextField, commitButton: NSButton, validate: @escaping (String) -> Bool) {
    self.field = field
    self.commitButton = commitButton
    self.validate = validate
  }

  func controlTextDidChange(_ obj: Notification) {
    guard let field else { return }
    if field.stringValue.count > DeviceListViewModel.maximumDisplayNameLength {
      field.stringValue = String(
        field.stringValue.prefix(DeviceListViewModel.maximumDisplayNameLength))
    }
    commitButton?.isEnabled = validate(field.stringValue)
  }
}
