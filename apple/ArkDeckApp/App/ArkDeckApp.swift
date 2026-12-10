import AppKit
import ArkDeckClientKit
import ArkDeckTraceAdapter
import ArkTraceAppSupport
import Observation
import SwiftUI
import os

/// Points of Interest for the user-perceived launch path. Instruments' App
/// Launch template owns process/loader/first-frame timing; these regions add
/// the product milestones that matter after the process begins building the
/// native AppKit shell.
enum AppStartupPerformance {
  private static let clock = ContinuousClock()
  private static let signposter = OSSignposter(
    subsystem: Bundle.main.bundleIdentifier ?? "com.arkdeck.desktop",
    category: .pointsOfInterest)
  private static let logger = Logger(
    subsystem: Bundle.main.bundleIdentifier ?? "com.arkdeck.desktop",
    category: "StartupPerformance")
  private static var startupState: OSSignpostIntervalState?
  private static var startupBeganAt: ContinuousClock.Instant?
  private static var deviceDiscoveryState: OSSignpostIntervalState?
  private static let uiTestEvidenceEnvironmentKey =
    "ARKDECK_UI_TEST_STARTUP_EVIDENCE_PATH"

  static func beginStartup() {
    guard startupState == nil else { return }
    startupBeganAt = clock.now
    startupState = signposter.beginInterval("App Startup to Device Information")
    signposter.emitEvent("Startup Model Construction Began")
  }

  static func modelsReady() {
    signposter.emitEvent("Startup Models Ready")
  }

  static func firstWindowAppeared() {
    signposter.emitEvent("First Window Appeared")
    if let startupBeganAt {
      let seconds = startupBeganAt.duration(to: clock.now).timeInterval
      logger.notice("First window appeared after \(seconds, privacy: .public) seconds")
    }
  }

  static func beginDeviceDiscovery() {
    guard deviceDiscoveryState == nil else { return }
    deviceDiscoveryState = signposter.beginInterval("Startup Device Discovery")
  }

  static func deviceCandidatesPublished() {
    signposter.emitEvent("Device Candidates Published")
  }

  static func deviceInformationReady() {
    signposter.emitEvent("Complete Device Information Ready")
    if let state = deviceDiscoveryState {
      signposter.endInterval("Startup Device Discovery", state)
      deviceDiscoveryState = nil
    }
  }

  static func deviceInformationDisplayed() -> TimeInterval? {
    guard let state = startupState, let startupBeganAt else { return nil }
    signposter.emitEvent("Complete Device Information Displayed")
    let seconds = startupBeganAt.duration(to: clock.now).timeInterval
    logger.notice(
      "Complete device information displayed after \(seconds, privacy: .public) seconds")
    signposter.endInterval("App Startup to Device Information", state)
    startupState = nil
    AppStartupPerformance.startupBeganAt = nil
    return ProcessInfo.processInfo.environment[uiTestEvidenceEnvironmentKey] == nil
      ? nil : seconds
  }
}

extension Duration {
  fileprivate var timeInterval: TimeInterval {
    let parts = components
    return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
  }
}

/// Owns the App's long-lived presentation models without constructing every
/// workspace before the first frame. Only projections rendered by the shell
/// itself are eager; a workspace pays its setup cost when its branch first
/// becomes visible.
@Observable
final class ArkDeckAppModelStore {
  let autoUpdate: AutoUpdateViewModel
  let runtimeHistory: RuntimeHistoryViewModel
  let deviceList: DeviceListViewModel
  var requestedNavigation: ArkDeckNavigationItem?
  var reopenedHistoryContext: RuntimeHistoryWorkspaceContext?

  @ObservationIgnored private(set) var hasInitializedHDCDiagnostics = false
  @ObservationIgnored private(set) var hasInitializedOverviewCapabilities = false
  @ObservationIgnored private(set) var hasInitializedUIDumpWorkspace = false
  @ObservationIgnored private(set) var hasInitializedDeviceWorkspace = false
  @ObservationIgnored private(set) var hasInitializedDiagnosticsWorkspace = false

  @ObservationIgnored fileprivate lazy var hdcDiagnostics: HDCStatusViewModel = {
    hasInitializedHDCDiagnostics = true
    return HDCStatusViewModel(provider: HDCClientDiagnosticsApplicationFacade.make())
  }()

  // The matrix reads through ClientKit; only its hidumper row's read-only
  // debug.template@1 Job is still submitted by the Debug workspace's runner.
  @ObservationIgnored fileprivate lazy var overviewCapabilities: OverviewCapabilityViewModel = {
    hasInitializedOverviewCapabilities = true
    return OverviewCapabilityViewModel(
      provider: OverviewCapabilityApplicationFacade.make(
        windowInventory: DebugWindowInventoryJobRunner()))
  }()

  var hdcDiagnosticsPresentation: HDCClientDiagnosticsPresentation { hdcDiagnostics.presentation }
  var isHDCDiagnosticsRefreshing: Bool { hdcDiagnostics.isRefreshInFlight }
  func refreshHDCDiagnostics() { hdcDiagnostics.refresh() }
  func applyHDCDiagnosticsDeviceObservation(_ observation: DeviceListPresentation) {
    hdcDiagnostics.applyDeviceObservation(observation)
  }

  var overviewSelectedTargetID: String? { overviewCapabilities.selectedTargetID }
  var overviewCapabilityTargetID: String? { overviewCapabilities.presentation.targetID }
  var overviewCapabilityBindingRevision: Int? { overviewCapabilities.presentation.bindingRevision }
  var isOverviewCapabilitiesRefreshing: Bool { overviewCapabilities.isRefreshInFlight }
  func selectOverviewTarget(id: String?) { overviewCapabilities.select(targetID: id) }
  func refreshOverviewCapabilities() { overviewCapabilities.refresh() }
  func applyOverviewDeviceObservation(_ observation: DeviceListPresentation) {
    overviewCapabilities.applyDeviceObservation(observation)
  }

  @ObservationIgnored lazy var overviewRemoteServer = OverviewRemoteServerViewModel()

  @ObservationIgnored lazy var flashWorkspace = FlashWorkspaceViewModel(
    provider: FlashApplicationFacade.make())

  // A launch without `--ui-test-viewer…` never reaches the fixture, so the
  // production path stays the XPC facade and nothing else.
  @ObservationIgnored lazy var uiDumpWorkspace: UIDumpWorkspaceViewModel = {
    hasInitializedUIDumpWorkspace = true
    return UIDumpWorkspaceViewModel(
      provider: ViewerUIFixture.provider() ?? UIDumpApplicationFacade.make())
  }()

  @ObservationIgnored lazy var debugWorkspace = DebugWorkspaceViewModel(
    provider: DebugApplicationFacade.make())

  let traceRuntime: ArkDeckTraceBootstrap = {
#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--ui-test-trace-empty-viewer") {
      return ArkDeckTraceBootstrap.emptyViewerFixture()
    }
#endif
    return ArkDeckTraceBootstrap()
  }()

  var traceDocument: TraceDocumentController? { traceRuntime.controller }

  @ObservationIgnored lazy var traceWorkspace = TraceWorkspaceViewModel(
    provider: TraceApplicationFacade.make(), openDocument: { [traceRuntime] in traceRuntime.open($0) })

  // Settings reads Runtime storage through ClientKit. UI automation supplies
  // only in-memory replies. The support bundle is written by ClientKit into
  // the directory the user picks and reads no Runtime storage.
  @ObservationIgnored lazy var settingsWorkspace = SettingsWorkspaceViewModel(
    provider: SettingsApplicationFacade.make(
      diagnosticBundles: RuntimeSupportBundleSettingsExporter(),
      storageFixture: SettingsStoragePresentationFixture.make()))

  @ObservationIgnored lazy var deviceWorkspace: DeviceWorkspaceViewModel = {
    hasInitializedDeviceWorkspace = true
    return DeviceWorkspaceViewModel(
      provider: DeviceInteractionFixture.provider() ?? DeviceControlFacade.make())
  }()

  // A launch without `--ui-test-device-recording=` never reaches the fixture.
  @ObservationIgnored lazy var deviceRecording = DeviceRecordingViewModel(
    provider: DeviceRecordingFixture.provider() ?? DeviceControlFacade.make())

  @ObservationIgnored lazy var diagnosticsWorkspace: DiagnosticsWorkspaceViewModel = {
    hasInitializedDiagnosticsWorkspace = true
    return DiagnosticsWorkspaceViewModel(
      provider: RuntimeJobDetailApplicationFacade.make(),
      captureProvider: DiagnosticCaptureUIFixture.provider() ?? DiagnosticCaptureFacade.make())
  }()

  init() {
    AppStartupPerformance.beginStartup()
    autoUpdate = AutoUpdateViewModel()
    runtimeHistory = RuntimeHistoryViewModel(
      provider: RuntimeHistoryApplicationFacade.make(),
      detailProvider: RuntimeJobDetailApplicationFacade.make(),
      filterProvider: RuntimeHistoryFilterApplicationFacade.make())
    deviceList = DeviceListViewModel(
      provider: DeviceListApplicationFacade.make(),
      resetDisplayNames: ProcessInfo.processInfo.arguments.contains(
        "--ui-test-reset-device-names"))
    AppStartupPerformance.modelsReady()
    // The connected-device row is first-screen content, so begin its async
    // read while AppKit builds the window instead of waiting after first
    // appearance. The task inherits the main actor only for publication; the
    // provider actor owns the Runtime/XPC wait.
    if !ProcessInfo.processInfo.arguments.contains("--runtime-readonly-smoke") {
      deviceList.refreshForStartup()
    }
  }

  func requestTraceWorkspace() {
    requestedNavigation = .trace
  }

  func consumeRequestedNavigation() -> ArkDeckNavigationItem? {
    defer { requestedNavigation = nil }
    return requestedNavigation
  }
}

/// Commands follow the focused window's visible workspace. In particular,
/// a retained Trace document must not take Find away from History or Viewer.
struct WorkspaceKeyboardAction {
  let title: String
  var isEnabled = true
  let perform: @MainActor () -> Void
}

private struct WorkspaceSearchKey: FocusedValueKey {
  typealias Value = WorkspaceKeyboardAction
}

private struct WorkspaceRefreshKey: FocusedValueKey {
  typealias Value = WorkspaceKeyboardAction
}

extension FocusedValues {
  var workspaceSearch: WorkspaceKeyboardAction? {
    get { self[WorkspaceSearchKey.self] }
    set { self[WorkspaceSearchKey.self] = newValue }
  }

  var workspaceRefresh: WorkspaceKeyboardAction? {
    get { self[WorkspaceRefreshKey.self] }
    set { self[WorkspaceRefreshKey.self] = newValue }
  }
}

@main
enum ArkDeckAppEntry {
  static func main() {
    let app = NSApplication.shared
    let delegate = ArkDeckApplicationDelegate()
    app.delegate = delegate
    app.run()
  }
}

enum ArkDeckWindow {
  static let main = "arkdeck.window.main"
  static let traceViewer = "arkdeck.window.traceViewer"
  static let traceShortcuts = "arkdeck.window.traceShortcuts"
}

final class ArkDeckApplicationDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
  private var models: ArkDeckAppModelStore?
  private var shellController: ArkDeckShellController?
  private var mainWindowController: MainWindowController?
  private var settingsWindowController: SettingsWindowController?
  private var traceViewerWindowController: TraceViewerWindowController?
  private var traceShortcutsWindowController: TraceShortcutsWindowController?
  private var terminationTask: Task<Void, Never>?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let store = ArkDeckAppModelStore()
    self.models = store

    if ProcessInfo.processInfo.arguments.contains("--runtime-readonly-smoke") {
      NSApp.setActivationPolicy(.accessory)
      Task { await RuntimeReadonlySmoke.run() }
      return
    }

    NSApp.setActivationPolicy(.regular)
    if ProcessInfo.processInfo.arguments.contains("--ui-test-appearance=dark") {
      NSApp.appearance = NSAppearance(named: .darkAqua)
    } else if ProcessInfo.processInfo.arguments.contains("--ui-test-appearance=light") {
      NSApp.appearance = NSAppearance(named: .aqua)
    }

    let shell = ArkDeckShellController(models: store)
    self.shellController = shell

    ArkDeckWindowRouter.shared.onOpenMainWindow = { [weak self] in
      self?.showMainWindow(nil)
    }
    ArkDeckWindowRouter.shared.onOpenSettings = { [weak self] in
      self?.openSettings(nil)
    }
    ArkDeckWindowRouter.shared.onOpenTraceViewer = { [weak self] in
      self?.showTraceViewerWindow()
    }
    ArkDeckWindowRouter.shared.onOpenTraceShortcuts = { [weak self] in
      self?.openTraceShortcuts(nil)
    }
    ArkDeckWindowRouter.shared.onOpenTraceFile = { [weak self] url in
      self?.openTrace(url)
    }

    NSApp.mainMenu = ArkDeckMainMenuBuilder.build(delegate: self)

    let mainWindow = MainWindowController(shell: shell)
    self.mainWindowController = mainWindow
    mainWindow.showWindow(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls where url.isFileURL {
      openTrace(url)
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      showMainWindow(nil)
    }
    return true
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let traceRuntime = models?.traceRuntime else { return .terminateNow }
    guard terminationTask == nil else { return .terminateLater }
    terminationTask = Task { [self] in
      defer { terminationTask = nil }
      do {
        try await traceRuntime.stop()
        sender.reply(toApplicationShouldTerminate: true)
      } catch {
        sender.reply(toApplicationShouldTerminate: false)
        presentShutdownFailure(in: sender)
      }
    }
    return .terminateLater
  }

  // MARK: - Window & Menu Actions

  @objc func showMainWindow(_ sender: Any?) {
    if mainWindowController == nil, let shellController {
      mainWindowController = MainWindowController(shell: shellController)
    }
    mainWindowController?.showWindow(nil)
    mainWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func openSettings(_ sender: Any?) {
    guard let models else { return }
    if settingsWindowController == nil {
      settingsWindowController = SettingsWindowController(models: models)
    }
    settingsWindowController?.showWindow(nil)
    settingsWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  @objc func captureTrace(_ sender: Any?) {
    models?.requestTraceWorkspace()
    shellController?.selectNavigation(.trace)
    showMainWindow(nil)
  }

  @objc func openTraceDocument(_ sender: Any?) {
    let panel = NSOpenPanel()
    panel.title = traceViewerText("viewer.openPanel.title")
    panel.prompt = traceViewerText("Open")
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.allowedContentTypes = ArkDeckTraceConfiguration.supportedTraceContentTypes
    Task { @MainActor [weak self] in
      guard await panel.begin() == .OK, let url = panel.url else { return }
      self?.openTrace(url)
    }
  }

  @objc func reloadTraceDocument(_ sender: Any?) {
    models?.traceDocument?.reload()
  }

  @objc func filterTraceProcesses(_ sender: Any?) {
    models?.traceDocument?.focusProcessFilter()
  }

  @objc func searchTraceEvents(_ sender: Any?) {
    models?.traceDocument?.focusTraceSearch()
  }

  @objc func openTraceShortcuts(_ sender: Any?) {
    if traceShortcutsWindowController == nil {
      traceShortcutsWindowController = TraceShortcutsWindowController()
    }
    traceShortcutsWindowController?.showWindow(nil)
    traceShortcutsWindowController?.window?.makeKeyAndOrderFront(nil)
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let models else { return false }
    switch menuItem.action {
    case #selector(reloadTraceDocument(_:)):
      return models.traceRuntime.phase == .ready && models.traceDocument?.sourceURL != nil
    case #selector(filterTraceProcesses(_:)):
      return models.traceRuntime.phase == .ready
        && (models.traceDocument?.trackGroups.isEmpty == false)
    case #selector(searchTraceEvents(_:)):
      return models.traceRuntime.phase == .ready && models.traceDocument?.metadata != nil
    default:
      return true
    }
  }

  private func openTrace(_ url: URL) {
    guard url.isFileURL, let models else { return }
    models.traceRuntime.open(url)
    showTraceViewerWindow()
  }

  private func showTraceViewerWindow() {
    guard let models else { return }
    if traceViewerWindowController == nil {
      traceViewerWindowController = TraceViewerWindowController(models: models)
    }
    traceViewerWindowController?.showWindow(nil)
    traceViewerWindowController?.window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private func presentShutdownFailure(in application: NSApplication) {
    let alert = NSAlert()
    alert.messageText = traceViewerText("Trace could not close")
    alert.informativeText =
      models?.traceRuntime.failure?.reason ?? traceViewerText("Trace is unavailable")
    alert.addButton(withTitle: traceViewerText("Retry Quit"))
    alert.addButton(withTitle: traceViewerText("Cancel"))
    let respond: (NSApplication.ModalResponse) -> Void = { response in
      guard response == .alertFirstButtonReturn else { return }
      Task { application.terminate(nil) }
    }
    if let window = application.keyWindow ?? application.mainWindow {
      alert.beginSheetModal(for: window, completionHandler: respond)
    } else {
      respond(alert.runModal())
    }
  }
}

struct TraceViewerSceneView: View {
  let models: ArkDeckAppModelStore

  var body: some View {
    if let controller = models.traceDocument, models.traceRuntime.phase == .ready {
      TraceViewerRootView(
        controller: controller,
        openCapture: {
          models.requestTraceWorkspace()
          ArkDeckWindowRouter.shared.openMainWindow()
        })
    } else {
      ArkDeckTraceStartupView(bootstrap: models.traceRuntime)
    }
  }
}

private struct ArkDeckTraceStartupView: View {
  let bootstrap: ArkDeckTraceBootstrap

  var body: some View {
    Group {
      if let failure = bootstrap.failure {
        ContentUnavailableView {
          Label(traceViewerText("Trace is unavailable"), systemImage: "exclamationmark.triangle")
        } description: {
          Text(failure.reason)
        } actions: {
          if bootstrap.shutdownRequested {
            Button(traceViewerText("Retry Quit")) { NSApp.terminate(nil) }
              .keyboardShortcut(.defaultAction)
          } else {
            Button(traceViewerText("Retry")) { Task { await bootstrap.retryStartup() } }
              .keyboardShortcut(.defaultAction)
          }
        }
      } else {
        ProgressView(traceViewerText(bootstrap.shutdownRequested ? "Closing Trace…" : "Preparing Trace…"))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .task { await bootstrap.start() }
  }
}

/// Overview workspace wiring: consumes only its own Runtime projections and
/// routes continuation drafts back through the AppKit shell controller.
private struct OverviewWorkspaceView: View {
  let hdcDiagnostics: HDCStatusViewModel
  let overviewCapabilities: OverviewCapabilityViewModel
  let overviewRemoteServer: OverviewRemoteServerViewModel
  let deviceList: DeviceListViewModel
  let runtimeHistory: RuntimeHistoryViewModel
  let onOpenWorkspace: (ArkDeckNavigationItem) -> Void
  let onOpenJob: (String) -> Void
  let onPrepare: (RuntimeWorkspaceContinuation) -> Void

  @State private var resumingRun: RuntimeJobSummaryPresentation?

  var body: some View {
    HDCStatusView(
      presentation: hdcDiagnostics.presentation,
      capabilityMatrix: overviewCapabilities.presentation,
      onRefresh: {
        hdcDiagnostics.refresh()
        overviewCapabilities.refresh()
        overviewRemoteServer.load(targetID: overviewCapabilities.presentation.targetID)
        runtimeHistory.refresh()
      },
      isRefreshInFlight: hdcDiagnostics.isRefreshInFlight
        || overviewCapabilities.isRefreshInFlight
        || runtimeHistory.isRefreshInFlight,
      onRequestRecoveryImpactPreview: hdcDiagnostics.requestRecoveryImpactPreview,
      onConfirmRecoveryImpactPreview: hdcDiagnostics.confirmRecoveryImpactPreview,
      onDispatchConfirmedRecovery: hdcDiagnostics.dispatchConfirmedRecoveryAction,
      onSelectUserConfiguredExecutable: hdcDiagnostics.selectUserConfiguredExecutable,
      configurationError: hdcDiagnostics.configurationError,
      header: { record })
      .sheet(item: $resumingRun) { run in
        OverviewResumeSheet(
          run: run,
          detail: runtimeHistory.detailsByJobID[run.id],
          isLoadingDetail: runtimeHistory.loadingDetailJobIDs.contains(run.id),
          currentTargetID: overviewCapabilities.presentation.targetID,
          currentBindingRevision: overviewCapabilities.presentation.bindingRevision,
          onOpenWorkspace: { openWorkspace(continuing: run) },
          onPrepare: { draft in
            resumingRun = nil
            onPrepare(draft)
          },
          onCancel: { resumingRun = nil })
      }
      .onChange(of: runtimeHistory.presentation, initial: true) { _, presentation in
        readEvidenceForVisibleRuns(presentation)
      }
      .onChange(of: overviewCapabilities.presentation.targetID, initial: true) {
        _, targetID in
        overviewRemoteServer.load(targetID: targetID)
      }
  }

  private var record: some View {
    OverviewRecordView(
      devices: deviceList.presentation,
      capabilities: overviewCapabilities.presentation,
      remoteServer: overviewRemoteServer.presentation,
      history: runtimeHistory.presentation,
      detailsByJobID: runtimeHistory.detailsByJobID,
      onSelectTarget: { overviewCapabilities.select(targetID: $0) },
      onOpenHistory: { onOpenWorkspace(.history) },
      onOpenJob: onOpenJob,
      onResume: { resumingRun = $0 })
  }

  /// Whether a run may be offered as repeatable depends on facts that live in
  /// its evidence, so the page reads the evidence for the runs it is actually
  /// showing. The read is bounded by the record's own truncation, never by the
  /// whole archive, and each Job is read once.
  private func readEvidenceForVisibleRuns(_ presentation: RuntimeHistoryPresentation) {
    let visible = OverviewRunRecordProjection.threads(from: presentation.jobs)
      .flatMap(\.runs)
    for run in visible where runtimeHistory.detailsByJobID[run.id] == nil {
      runtimeHistory.loadDetail(jobID: run.id, operationReference: run.operationReference)
    }
  }

  /// Opens the workspace that submitted this run. When the reported inputs do
  /// not identify one, the sheet stays put rather than prefilling a different
  /// request in whichever workspace looked closest.
  private func openWorkspace(continuing run: RuntimeJobSummaryPresentation) {
    let parameters = runtimeHistory.detailsByJobID[run.id]?.evidence?.parameters ?? []
    guard
      let kind = run.resolvedWorkspaceKind ?? RuntimeWorkspaceKindProjection.kind(
        forOperation: run.operationReference, parameters: parameters)
    else { return }
    resumingRun = nil
    onOpenWorkspace(Self.navigation(for: kind))
  }

  private static func navigation(for kind: RuntimeWorkspaceKind) -> ArkDeckNavigationItem {
    switch kind {
    case .viewer: .uiDump
    case .trace: .trace
    case .debug: .debug
    case .flash: .flash
    case .device: .device
    case .diagnostics: .diagnostics
    }
  }
}

/// Routes the selected navigation item to its workspace view while keeping
/// lazy ViewModel construction, exact `RuntimeHistoryWorkspaceContext`
/// propagation, and `HistoryWorkspaceContextBanner` provenance intact.
struct ArkDeckWorkspaceRouterView: View {
  let shell: ArkDeckShellController
  let item: ArkDeckNavigationItem

  private var models: ArkDeckAppModelStore { shell.models }
  private var runtimeHistory: RuntimeHistoryViewModel { models.runtimeHistory }
  private var visibleHistoryContext: RuntimeHistoryWorkspaceContext? { shell.visibleHistoryContext }

  private func openHistoryWorkspace(_ context: RuntimeHistoryWorkspaceContext) {
    shell.openHistoryWorkspace(context)
  }

  private func forwardTraceDeviceObservation(_ observation: DeviceListPresentation) {
    models.traceWorkspace.applyDeviceObservation(
      observation, names: shell.deviceDisplayNames(observation))
  }

  private func reopenContextInTargetWorkspace(_ context: RuntimeHistoryWorkspaceContext) {
    switch context.workspaceKind {
    case .viewer: models.uiDumpWorkspace.openHistoryContext(context)
    case .trace: models.traceWorkspace.openHistoryContext(context)
    case .device: models.deviceWorkspace.openHistoryContext(context)
    case .diagnostics: models.diagnosticsWorkspace.openHistoryContext(context)
    case .flash: models.flashWorkspace.focusHistoryContext(context)
    case .debug: models.debugWorkspace.rememberHistoryContext(context)
    }
  }

  var body: some View {
    switch item {
    case .overview:
      OverviewWorkspaceView(
        hdcDiagnostics: models.hdcDiagnostics,
        overviewCapabilities: models.overviewCapabilities,
        overviewRemoteServer: models.overviewRemoteServer,
        deviceList: models.deviceList,
        runtimeHistory: runtimeHistory,
        onOpenWorkspace: { destination in
          shell.requestedHistoryJobID = nil
          shell.selectNavigation(destination)
        },
        onOpenJob: shell.openHistoryJob,
        onPrepare: shell.prepareContinuation)
    case .history:
      RuntimeHistoryView(
        presentation: runtimeHistory.presentation,
        detailsByJobID: runtimeHistory.detailsByJobID,
        loadingDetailJobIDs: runtimeHistory.loadingDetailJobIDs,
        exportStatesByArtifactID: runtimeHistory.exportStatesByArtifactID,
        isRefreshInFlight: runtimeHistory.isRefreshInFlight,
        isLoadOlderInFlight: runtimeHistory.isLoadOlderInFlight,
        savedFilterQuery: runtimeHistory.savedFilterQuery,
        isSavedFilterLoaded: runtimeHistory.isSavedFilterLoaded,
        isSavedFilterMutationInFlight: runtimeHistory.isSavedFilterMutationInFlight,
        savedFilterFailure: runtimeHistory.savedFilterFailure,
        onRefresh: runtimeHistory.refresh,
        onLoadOlder: runtimeHistory.loadOlder,
        onLoadDetail: runtimeHistory.loadDetail,
        onReloadDetail: runtimeHistory.reloadDetail,
        onLoadSavedFilter: runtimeHistory.loadSavedFilter,
        onSaveFilter: runtimeHistory.saveHistoryFilter,
        onDeleteSavedFilter: runtimeHistory.deleteSavedFilter,
        onExportArtifact: runtimeHistory.exportArtifact,
        onOpenWorkspace: openHistoryWorkspace,
        onOpenDiagnostics: shell.openHistoryDiagnostics,
        requestedJobID: Binding(
          get: { shell.requestedHistoryJobID },
          set: { shell.requestedHistoryJobID = $0 }))
    case .flash:
      FlashWorkspaceView(
        model: models.flashWorkspace,
        runtimeHistory: runtimeHistory.presentation,
        isRuntimeHistoryRefreshing: runtimeHistory.isRefreshInFlight,
        onRefreshRuntimeHistory: runtimeHistory.refresh,
        onOpenHistory: shell.openHistory,
        onOpenJob: shell.openHistoryJob)
    case .debug:
      DebugWorkspaceView(
        model: models.debugWorkspace,
        onOpenHistory: shell.openHistory,
        historyContext: visibleHistoryContext)
    case .uiDump:
      UIDumpWorkspaceView(model: models.uiDumpWorkspace)
    case .trace:
      TraceWorkspaceView(model: models.traceWorkspace)
        .onAppear {
          forwardTraceDeviceObservation(models.deviceList.presentation)
          if let context = visibleHistoryContext, context.workspaceKind == .trace {
            reopenContextInTargetWorkspace(context)
          }
        }
    case .device:
      DeviceWorkspaceView(
        model: models.deviceWorkspace, recording: models.deviceRecording)
    case .diagnostics:
      DiagnosticsWorkspaceView(model: models.diagnosticsWorkspace) { context in
        shell.openForwardedTraceContext(context)
      }
    }
  }
}

/// Keeps `HistoryWorkspaceContextBanner` provenance explicitly referenced in
/// `ArkDeckApp.swift` and available for top-level composition.
@MainActor
private func makeHistoryContextBanner(
  context: RuntimeHistoryWorkspaceContext,
  onDismiss: @escaping () -> Void
) -> HistoryWorkspaceContextBanner {
  HistoryWorkspaceContextBanner(context: context, onDismiss: onDismiss)
}

/// A Settings window can exist lazily. Delay access to its models until the
/// window is actually presented; constructing the App at launch must not
/// initialize session storage or diagnostics exporters.
struct SettingsSceneLoader: View {
  let models: ArkDeckAppModelStore
  let paneSelection: SettingsPaneSelection
  @State private var isPresented = false

  var body: some View {
    Group {
      if isPresented {
        SettingsSceneContent(models: models, paneSelection: paneSelection)
      } else {
        ProgressView()
          .frame(minWidth: 760, idealWidth: 820, minHeight: 560, idealHeight: 620)
      }
    }
    .task {
      await Task.yield()
      isPresented = true
    }
  }
}

private struct SettingsSceneContent: View {
  var model: SettingsWorkspaceViewModel
  let hdcDiagnostics: HDCStatusViewModel
  let runtimeHistory: RuntimeHistoryViewModel
  let autoUpdate: AutoUpdateViewModel
  let paneSelection: SettingsPaneSelection

  init(models: ArkDeckAppModelStore, paneSelection: SettingsPaneSelection) {
    model = models.settingsWorkspace
    hdcDiagnostics = models.hdcDiagnostics
    runtimeHistory = models.runtimeHistory
    autoUpdate = models.autoUpdate
    self.paneSelection = paneSelection
  }

  var body: some View {
    SettingsRootView(
      model: model,
      hdcPresentation: hdcDiagnostics.presentation,
      isHDCRefreshInFlight: hdcDiagnostics.isRefreshInFlight,
      hdcConfigurationError: hdcDiagnostics.configurationError,
      hasActiveRuntimeJobs: runtimeHistory.hasActiveJobs,
      selectedPane: paneSelection.current,
      onHDCRefresh: { hdcDiagnostics.refresh() },
      onSelectHDC: hdcDiagnostics.selectUserConfiguredExecutable
    ) {
      AutoUpdateSettingsView(model: autoUpdate)
    }
  }
}

private struct AutoUpdateSettingsView: View {
  let model: AutoUpdateViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
      Text("update.privacyDisclosure")
        .font(WorkspaceFont.secondary)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: WorkspaceMetrics.proseMaxWidth, alignment: .leading)
      GroupBox("update.title") {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.contentGap) {
          Toggle(
            "update.automaticChecks",
            isOn: Binding(
              get: { model.automaticChecksEnabled },
              set: { enabled in model.setAutomaticChecksEnabled(enabled) })
          )
          .accessibilityIdentifier("update.automaticChecks")
          Text(LocalizedStringKey(model.statusKey))
            .font(WorkspaceFont.body.weight(.semibold))
            .accessibilityIdentifier("update.status")
          if let releaseNotesSummary = model.releaseNotesSummary {
            Text(releaseNotesSummary)
              .font(WorkspaceFont.secondary)
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
          HStack(spacing: WorkspaceMetrics.tightGap) {
            Button("update.checkNow", action: model.checkManually)
              .accessibilityIdentifier("update.checkNow")
              .disabled(model.isBusy || !model.canCheck)
            Button("update.download", action: model.download)
              .accessibilityIdentifier("update.download")
              .disabled(model.isBusy || !model.canDownload)
            Button("update.reveal", action: model.reveal)
              .accessibilityIdentifier("update.reveal")
              .disabled(model.isBusy || !model.canReveal)
          }
          Text("update.manualInstallDisclosure")
            .font(WorkspaceFont.secondary)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }
}

@Observable
final class AutoUpdateViewModel {
  private(set) var automaticChecksEnabled = true
  private(set) var statusKey = "update.status.idle"
  private(set) var releaseNotesSummary: String?
  private(set) var isBusy = false
  private(set) var canCheck = true
  private(set) var canDownload = false
  private(set) var canReveal = false
  /// Only states the user has to act on reach the main window. Idle and
  /// up-to-date results stay in the Settings window.
  private(set) var attention: Attention?

  enum Attention: String, Sendable {
    case available
    case awaitingConsent
    case failed

    var localizationKey: String {
      switch self {
      case .available: "update.toolbar.available"
      case .awaitingConsent: "update.toolbar.awaitingConsent"
      case .failed: "update.toolbar.failed"
      }
    }

    var systemImageName: String {
      switch self {
      case .available: "arrow.down.circle"
      case .awaitingConsent: "hand.raised"
      case .failed: "exclamationmark.triangle"
      }
    }
  }

  @ObservationIgnored private var service: RuntimeUpdateApplicationFacade?
  private let identity = AutoUpdateApplicationFacade.currentProductIdentity()
  @ObservationIgnored private var started = false
  /// UI automation drives a declared state instead of the real updater, which
  /// is neither deterministic nor free of network effects. It is only the
  /// state: the mapping below is the product's own, so a test reads what the
  /// App really renders rather than a second copy of the rules.
  private let usesFixture: Bool

  init() {
    usesFixture = AutoUpdateUIFixture.isSelected()
    service = nil
  }

  @concurrent
  private static func makeService() async -> RuntimeUpdateApplicationFacade? {
    try? AutoUpdateApplicationFacade.make()
  }

  func startup() {
    guard !started else { return }
    started = true
    if usesFixture {
      Task { await synchronize() }
      return
    }
    // Storage discovery, diagnostic log scanning and the automatic check are
    // not UI work: the whole startup runs at utility priority, and the facade
    // is built off the main actor, after connected devices are visible.
    Task(priority: .utility) { [weak self] in
      let service = await Self.makeService()
      guard let self, !Task.isCancelled else { return }
      guard let service else {
        statusKey = "update.status.unavailable"
        return
      }
      self.service = service
      do {
        try await service.recoverOrphanPartials()
        automaticChecksEnabled = await service.automaticChecksEnabled
        _ = try await service.checkAutomaticallyIfDue(identity: identity)
        await synchronize()
      } catch AutoUpdateServiceError.automaticChecksDisabled,
        AutoUpdateServiceError.automaticCheckNotDue
      {
        await synchronize()
      } catch {
        // Only connectivity failure is softened. Integrity, replay and local-state failures keep
        // the service's explicit failed presentation instead of looking like a routine miss.
        if case .failed(.network) = await service.state {
          statusKey = "update.status.automaticCheckIncomplete"
          isBusy = false
        } else {
          await synchronize()
        }
      }
    }
  }

  func setAutomaticChecksEnabled(_ enabled: Bool) {
    automaticChecksEnabled = enabled
    guard let service else { return }
    Task { await service.setAutomaticChecksEnabled(enabled) }
  }

  func checkManually() {
    // Under the fixture a check re-reads the declared state, so one launched
    // instance walks every state through the App's real check path.
    if usesFixture {
      Task { await synchronize() }
      return
    }
    guard let service else { return }
    isBusy = true
    statusKey = "update.status.checking"
    Task {
      do {
        _ = try await service.checkManually(identity: identity)
        await synchronize()
      } catch {
        await synchronize()
      }
    }
  }

  func download() {
    guard let service else { return }
    isBusy = true
    statusKey = "update.status.downloading"
    Task {
      do {
        _ = try await service.downloadAvailableUpdate()
        await synchronize()
      } catch {
        await synchronize()
      }
    }
  }

  func reveal() {
    guard let service else { return }
    isBusy = true
    Task {
      do {
        _ = try await service.handoff(
          explicitConsent: true, revealer: FinderUpdateArtifactRevealer())
        await synchronize()
      } catch {
        await synchronize()
      }
    }
  }

  private func synchronize() async {
    let state: AutoUpdateState
    if usesFixture {
      guard let declared = AutoUpdateUIFixture.state() else { return }
      state = declared
    } else if let service {
      state = await service.state
    } else {
      return
    }
    isBusy = false
    canCheck = true
    canDownload = false
    canReveal = false
    releaseNotesSummary = nil
    attention = nil
    switch state {
    case .idle:
      statusKey = "update.status.idle"
    case .checking:
      statusKey = "update.status.checking"
      isBusy = true
      canCheck = false
    case .available(let feed):
      statusKey = "update.status.available"
      releaseNotesSummary = feed.payload.releaseNotesSummary
      canDownload = true
      attention = .available
    case .noUpdate:
      statusKey = "update.status.current"
    case .downloading:
      statusKey = "update.status.downloading"
      isBusy = true
      canCheck = false
    case .verifying:
      statusKey = "update.status.verifying"
      isBusy = true
      canCheck = false
    case .awaitingConsent(let feed, _):
      statusKey = "update.status.awaitingConsent"
      releaseNotesSummary = feed.payload.releaseNotesSummary
      canCheck = false
      canReveal = true
      attention = .awaitingConsent
    case .handedOff:
      statusKey = "update.status.handedOff"
      canCheck = false
    case .failed:
      statusKey = "update.status.failed"
      attention = .failed
    case .cancelled:
      statusKey = "update.status.cancelled"
    }
  }
}

private struct FinderUpdateArtifactRevealer: UpdateArtifactRevealing {
  func revealInFinder(_ url: URL) throws {
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}

/// Bridges the App presentation to a domain-owned state provider. The model
/// has no candidate, process runner, lifecycle executor, or durable-audit
/// access of its own.
@Observable
private final class HDCStatusViewModel {
  private(set) var presentation: HDCClientDiagnosticsPresentation = .loading
  private(set) var configurationError: String?
  private(set) var isRefreshInFlight = false
  let lifecycleDispatchIsProductionComposed: Bool
  private let provider: any HDCClientDiagnosticsProviding

  init(provider: any HDCClientDiagnosticsProviding) {
    self.provider = provider
    lifecycleDispatchIsProductionComposed = provider.lifecycleDispatchIsProductionComposed
  }

  /// The device observation arrives from the App's shared source rather than
  /// being probed here. Authorization is the only device fact this surface
  /// needs, and it is already being observed once for everyone.
  private(set) var deviceObservation = DeviceListPresentation.loading

  func applyDeviceObservation(_ observation: DeviceListPresentation) {
    deviceObservation = observation
  }

  func refresh() {
    guard !isRefreshInFlight else { return }
    isRefreshInFlight = true
    let provider = provider
    let observation = deviceObservation
    Task { [weak self] in
      let next = await provider.refresh(deviceObservation: observation)
      guard let self else { return }
      defer { self.isRefreshInFlight = false }
      guard !Task.isCancelled else { return }
      self.presentation = next
    }
  }

  func requestRecoveryImpactPreview() {
    load { provider in await provider.requestRecoveryImpactPreview() }
  }

  func confirmRecoveryImpactPreview() {
    load { provider in await provider.confirmRecoveryImpactPreview() }
  }

  func dispatchConfirmedRecovery() {
    load { provider in await provider.dispatchConfirmedRecovery() }
  }

  var dispatchConfirmedRecoveryAction: (() -> Void)? {
    guard lifecycleDispatchIsProductionComposed else { return nil }
    return dispatchConfirmedRecovery
  }

  func selectUserConfiguredExecutable(_ url: URL) {
    guard !isRefreshInFlight else { return }
    let provider = provider
    Task { [weak self] in
      do {
        let next = try await provider.selectUserConfiguredExecutable(url)
        guard !Task.isCancelled else { return }
        self?.configurationError = nil
        self?.presentation = next
      } catch {
        self?.configurationError =
          "Unable to retain access to the selected HDC executable: \(error)"
      }
    }
  }

  private func load(
    _ operation:
      @escaping @Sendable (any HDCClientDiagnosticsProviding) async
      -> HDCClientDiagnosticsPresentation
  ) {
    let provider = provider
    Task { [weak self] in
      let next = await operation(provider)
      guard !Task.isCancelled else { return }
      self?.presentation = next
    }
  }
}

@Observable
private final class OverviewCapabilityViewModel {
  private(set) var presentation = OverviewCapabilityMatrixPresentation.loading
  private(set) var isRefreshInFlight = false
  /// The target the operator chose. Nil means "resolve it only if there is
  /// nothing to choose between"; the provider refuses rather than picking one
  /// when several are adopted.
  private(set) var selectedTargetID: String?
  private let provider: any OverviewCapabilityApplicationProviding
  private var providerPresentation = OverviewCapabilityMatrixPresentation.loading
  private var deviceObservation = DeviceListPresentation.loading

  init(provider: any OverviewCapabilityApplicationProviding) {
    self.provider = provider
  }

  func select(targetID: String?) {
    guard targetID != selectedTargetID else { return }
    let onlineTargetIDs = Set(
      OverviewOnlineTargetProjection.targets(from: deviceObservation).map(\.id))
    if let targetID {
      guard onlineTargetIDs.contains(targetID) else { return }
    }
    selectedTargetID = targetID
    publishPresentation()
    refresh()
  }

  /// The App already owns one live device observation for every workspace.
  /// Overview consumes that same fact instead of treating durable target
  /// history as an online-device list or adding another HDC probe.
  func applyDeviceObservation(_ observation: DeviceListPresentation) {
    guard observation != deviceObservation else { return }
    deviceObservation = observation
    let onlineTargets = OverviewOnlineTargetProjection.targets(from: observation)
    if let selectedTargetID,
      !onlineTargets.contains(where: { $0.id == selectedTargetID })
    {
      self.selectedTargetID = onlineTargets.count == 1 ? onlineTargets[0].id : nil
    } else if selectedTargetID == nil, onlineTargets.count == 1 {
      selectedTargetID = onlineTargets[0].id
    }
    publishPresentation()
    if let selectedTargetID, providerPresentation.targetID != selectedTargetID {
      refresh()
    }
  }

  func refresh() {
    guard !isRefreshInFlight else { return }
    isRefreshInFlight = true
    let provider = provider
    let requested = selectedTargetID
    Task { [weak self] in
      let next = await provider.refresh(targetID: requested)
      guard let self else { return }
      self.isRefreshInFlight = false
      guard !Task.isCancelled else { return }
      self.providerPresentation = next
      if let requested, !next.adoptedTargets.contains(where: { $0.id == requested }) {
        self.selectedTargetID = nil
      }
      self.publishPresentation()
      if let selectedTargetID = self.selectedTargetID,
        selectedTargetID != requested,
        next.targetID != selectedTargetID
      {
        self.refresh()
      }
    }
  }

  private func publishPresentation() {
    presentation = OverviewOnlineTargetProjection.presentation(
      from: providerPresentation,
      devices: deviceObservation,
      preferredTargetID: selectedTargetID)
  }
}

/// Opt-in host integration entry point. Uses the production ClientKit providers
/// under the real App identity/sandbox; accepts only a refresh signal on stdin.
/// It never selects a transport, changes authority, or dispatches a device job.
private enum RuntimeReadonlySmoke {
  static var started = false

  /// Standard input blocks, so it is read off the main actor.
  @concurrent
  private static func nextLine() async -> String? { readLine() }

  static func run() async {
    guard !started else { return }
    started = true
    let history = RuntimeHistoryApplicationFacade.make(arguments: [])
    let filters = RuntimeHistoryFilterApplicationFacade.make(arguments: [])
    while let line = await nextLine() {
      guard line == "refresh" else { exit(64) }
      let snapshot = await history.refreshHistory()
      let filter = await filters.loadHistoryFilter()
      let historyReady = snapshot.availability == .available && snapshot.olderJobsLoadFailure == nil
      let filterReady: Bool
      if case .loaded = filter { filterReady = true } else { filterReady = false }
      var reason = ""
      if case .unavailable(let text) = snapshot.availability { reason = text }
      if reason.isEmpty, case .failed(let text) = filter { reason = text }
      var report: [String: Any] = [
        "schemaVersion": "arkdeck.app-readonly-smoke/1",
        "connected": historyReady && filterReady,
        "historyAvailable": historyReady,
        "filterAvailable": filterReady,
        "jobCount": snapshot.jobs.count,
        "hardwareAcceptance": false,
      ]
      if !reason.isEmpty { report["unavailableReason"] = String(reason.prefix(512)) }
      guard let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
        let text = String(data: data, encoding: .utf8)
      else { exit(70) }
      FileHandle.standardOutput.write(Data("ARKDECK_IPC_SMOKE \(text)\n".utf8))
    }
    exit(0)
  }
}
