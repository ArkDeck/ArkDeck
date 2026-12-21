import AppKit
import ArkDeckClientKit
import SwiftUI

/// Three-region IDE split skeleton:
///
/// 1. Left collapsible Source List sidebar (`minThickness: 210, maxThickness: 280`, `⌘0`)
/// 2. Right vertical split holding the active edge-to-edge workspace (with top
///    recovery/context banner slot) above the collapsible/draggable
///    `GlobalJobInspector` drawer (`⇧⌘Y` / `⇧⌘J`).
final class MainSplitViewController: NSSplitViewController {
  private let shell: ArkDeckShellController
  let sidebarController: SidebarSourceListViewController
  let verticalWorkspaceController: WorkspaceVerticalSplitViewController

  private(set) var sidebarItem: NSSplitViewItem!
  private(set) var contentItem: NSSplitViewItem!

  private static let disablesAutosave = ProcessInfo.processInfo.arguments.contains {
    $0.hasPrefix("--ui-test-window-frame=")
  }

  init(shell: ArkDeckShellController) {
    self.shell = shell
    self.sidebarController = SidebarSourceListViewController(shell: shell)
    self.verticalWorkspaceController = WorkspaceVerticalSplitViewController(shell: shell)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()

    splitView.isVertical = true
    splitView.dividerStyle = .thin

    sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarController)
    sidebarItem.minimumThickness = 210
    sidebarItem.maximumThickness = 280
    sidebarItem.canCollapse = true
    sidebarItem.allowsFullHeightLayout = true
    sidebarItem.holdingPriority = .defaultHigh

    contentItem = NSSplitViewItem(viewController: verticalWorkspaceController)
    contentItem.minimumThickness = 620
    contentItem.holdingPriority = .defaultLow

    addSplitViewItem(sidebarItem)
    addSplitViewItem(contentItem)

    if !Self.disablesAutosave {
      splitView.autosaveName = "ArkDeckMainHorizontalSplit"
    }
  }

  func toggleSidebarCollapsed() {
    sidebarItem.animator().isCollapsed.toggle()
  }

  var isSidebarCollapsed: Bool {
    sidebarItem.isCollapsed
  }
}

/// Vertical `NSSplitViewController` pairing the active workspace pane above the
/// global Job Inspector bottom drawer.
///
/// The workspace host controller stays alive across drawer toggles, preserving
/// unsaved filters, selections, and scroll state inside every workspace.
final class WorkspaceVerticalSplitViewController: NSSplitViewController {
  private let shell: ArkDeckShellController
  private let workspaceContainer: WorkspaceContainerViewController
  private let jobInspectorController: GlobalJobInspectorHostController

  private var workspaceItem: NSSplitViewItem!
  private var inspectorItem: NSSplitViewItem!
  private var expandedObservation: MainActorObservation?

  private var lastExpandedHeight: CGFloat = 260
  private var isApplyingDrawerState = false
  private var appliedExpandedState: Bool?

  private static let collapsedBarHeight: CGFloat = 30
  private static let minimumExpandedHeight: CGFloat = 210
  private static let maximumExpandedHeight: CGFloat = 460

  init(shell: ArkDeckShellController) {
    self.shell = shell
    self.workspaceContainer = WorkspaceContainerViewController(shell: shell)
    self.jobInspectorController = GlobalJobInspectorHostController(shell: shell)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    expandedObservation?.cancel()
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    splitView.isVertical = false
    splitView.dividerStyle = .thin

    workspaceItem = NSSplitViewItem(viewController: workspaceContainer)
    workspaceItem.minimumThickness = 260
    workspaceItem.holdingPriority = .defaultLow

    inspectorItem = NSSplitViewItem(viewController: jobInspectorController)
    inspectorItem.minimumThickness = Self.collapsedBarHeight
    inspectorItem.maximumThickness = Self.collapsedBarHeight
    inspectorItem.canCollapse = false
    inspectorItem.holdingPriority = .defaultHigh

    addSplitViewItem(workspaceItem)
    addSplitViewItem(inspectorItem)

    expandedObservation = MainActorObservation { [weak self] in
      guard let self else { return }
      self.applyJobInspectorState(expanded: self.shell.isJobInspectorExpanded)
    }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    applyJobInspectorState(expanded: shell.isJobInspectorExpanded, force: true)
  }

  override func splitViewDidResizeSubviews(_ notification: Notification) {
    super.splitViewDidResizeSubviews(notification)
    guard !isApplyingDrawerState, shell.isJobInspectorExpanded else { return }
    let currentHeight = jobInspectorController.view.frame.height
    if currentHeight >= Self.minimumExpandedHeight - 2 {
      lastExpandedHeight = min(Self.maximumExpandedHeight, max(Self.minimumExpandedHeight, currentHeight))
    }
  }

  private func applyJobInspectorState(expanded: Bool, force: Bool = false) {
    guard force || appliedExpandedState != expanded else { return }
    appliedExpandedState = expanded
    isApplyingDrawerState = true
    defer { isApplyingDrawerState = false }

    let totalHeight = splitView.bounds.height
    if expanded {
      inspectorItem.minimumThickness = Self.minimumExpandedHeight
      inspectorItem.maximumThickness = Self.maximumExpandedHeight
      let targetDrawerHeight = min(
        Self.maximumExpandedHeight,
        max(Self.minimumExpandedHeight, lastExpandedHeight))
      if totalHeight > targetDrawerHeight + 220 {
        let dividerPosition = max(220, totalHeight - targetDrawerHeight)
        splitView.setPosition(dividerPosition, ofDividerAt: 0)
      }
    } else {
      inspectorItem.minimumThickness = Self.collapsedBarHeight
      inspectorItem.maximumThickness = Self.collapsedBarHeight
      if totalHeight > Self.collapsedBarHeight + 100 {
        splitView.setPosition(totalHeight - Self.collapsedBarHeight, ofDividerAt: 0)
      }
    }
    splitView.adjustSubviews()
  }
}

/// Hosts the top banner slot (`RuntimeRecoveryBanner`, `WorkspaceContinuationCard`,
/// `HistoryWorkspaceContextBanner`) above the edge-to-edge active workspace view
/// controller.
///
/// Workspaces may be either native AppKit `NSViewController`s or SwiftUI
/// `NSHostingController`s; each workspace route creates its ViewModel lazily
/// on first visit.
final class WorkspaceContainerViewController: NSViewController {
  private let shell: ArkDeckShellController
  private var routeObservation: MainActorObservation?

  private let bannerSize = BannerSize()
  private let bannerHostController: NSHostingController<WorkspaceTopBannersView>
  private let workspaceSlotView = NSView()
  private var activeRouteKey: String?
  private var activeChild: NSViewController?

  init(shell: ArkDeckShellController) {
    self.shell = shell
    self.bannerHostController = NSHostingController(rootView: WorkspaceTopBannersView(shell: shell, size: bannerSize))
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    routeObservation?.cancel()
  }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false

    bannerHostController.sizingOptions = [.intrinsicContentSize]
    addChild(bannerHostController)
    let bannerView = bannerHostController.view
    bannerView.translatesAutoresizingMaskIntoConstraints = false
    bannerView.setContentHuggingPriority(.required, for: .vertical)
    bannerView.setContentCompressionResistancePriority(.required, for: .vertical)

    workspaceSlotView.translatesAutoresizingMaskIntoConstraints = false

    root.addSubview(bannerView)
    root.addSubview(workspaceSlotView)

    NSLayoutConstraint.activate([
      bannerView.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
      bannerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      bannerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),

      workspaceSlotView.topAnchor.constraint(equalTo: bannerView.bottomAnchor),
      workspaceSlotView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      workspaceSlotView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      workspaceSlotView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])

    self.view = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    routeObservation = MainActorObservation { [weak self] in
      self?.syncActiveWorkspace()
    }
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    let size = view.safeAreaRect.size
    if size.width > 0, size.height > 0, bannerSize.available != size {
      bannerSize.available = size
    }
  }

  private func syncActiveWorkspace() {
    let isCheckingDevices = shell.models.deviceList.presentation.availability == .checking
    let nextKey: String
    if isCheckingDevices {
      nextKey = "checking"
    } else {
      switch shell.selection {
      case .device(let connectKey):
        nextKey = "device:\(connectKey)"
      case .navigation(let item):
        nextKey = "nav:\(item.rawValue)"
      }
    }

    guard nextKey != activeRouteKey else { return }
    activeRouteKey = nextKey

    let nextController = makeWorkspaceController(
      isCheckingDevices: isCheckingDevices,
      selection: shell.selection)
    installChild(nextController)
  }

  private func installChild(_ controller: NSViewController) {
    if let existing = activeChild {
      existing.view.removeFromSuperview()
      existing.removeFromParent()
    }
    addChild(controller)
    let childView = controller.view
    childView.translatesAutoresizingMaskIntoConstraints = false
    workspaceSlotView.addSubview(childView)
    NSLayoutConstraint.activate([
      childView.topAnchor.constraint(equalTo: workspaceSlotView.topAnchor),
      childView.leadingAnchor.constraint(equalTo: workspaceSlotView.leadingAnchor),
      childView.trailingAnchor.constraint(equalTo: workspaceSlotView.trailingAnchor),
      childView.bottomAnchor.constraint(equalTo: workspaceSlotView.bottomAnchor),
    ])
    activeChild = controller
  }

  private func makeWorkspaceController(
    isCheckingDevices: Bool,
    selection: ShellSelection
  ) -> NSViewController {
    if !isCheckingDevices, case .navigation(.uiDump) = selection {
      return UIDumpSplitWorkspaceController(
        model: shell.models.uiDumpWorkspace,
        commandCenter: shell.commandCenter)
    }
    let hosting = NSHostingController(
      rootView: WorkspaceRouteHostView(
        shell: shell,
        isCheckingDevices: isCheckingDevices,
        selection: selection))
    hosting.sizingOptions = []
    return hosting
  }
}

/// Hosts `GlobalJobInspectorView` inside the bottom split pane with zero
/// SwiftUI-proposed frame fights against AppKit's `NSSplitView` dragging.
private final class GlobalJobInspectorHostController: NSViewController {
  private let hostingController: NSHostingController<GlobalJobInspectorBridgeView>

  init(shell: ArkDeckShellController) {
    self.hostingController = NSHostingController(
      rootView: GlobalJobInspectorBridgeView(shell: shell))
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let container = NSView()
    container.translatesAutoresizingMaskIntoConstraints = false

    hostingController.sizingOptions = []
    addChild(hostingController)
    let hosted = hostingController.view
    hosted.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(hosted)
    NSLayoutConstraint.activate([
      hosted.topAnchor.constraint(equalTo: container.topAnchor),
      hosted.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      hosted.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      hosted.bottomAnchor.constraint(equalTo: container.bottomAnchor),
    ])
    self.view = container
  }
}

private struct GlobalJobInspectorBridgeView: View {
  let shell: ArkDeckShellController

  var body: some View {
    GlobalJobInspectorView(
      presentation: shell.models.runtimeHistory.presentation,
      isRefreshInFlight: shell.models.runtimeHistory.isRefreshInFlight,
      onRefresh: shell.models.runtimeHistory.refresh,
      onOpenHistory: shell.openHistory,
      onOpenJob: shell.openHistoryJob,
      isExpanded: Binding(
        get: { shell.isJobInspectorExpanded },
        set: { shell.isJobInspectorExpanded = $0 }))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

@MainActor @Observable
private final class BannerSize {
  var available = CGSize(width: 900, height: 680)
}

private struct WorkspaceTopBannersView: View {
  let shell: ArkDeckShellController
  let size: BannerSize

  var body: some View {
    VStack(spacing: 0) {
      GlobalRecoveryBannerView(
        presentation: shell.models.runtimeHistory.presentation,
        onOpenJob: shell.openHistoryJob,
        availableSize: size.available)
      if let draft = shell.preparedContinuation,
        shell.navigationItem(for: draft.workspaceKind) == shell.selectedNavigationItem
      {
        WorkspaceContinuationCard(
          draft: draft,
          currentTargetID: shell.models.overviewCapabilityTargetID,
          currentBindingRevision: shell.models.overviewCapabilityBindingRevision,
          onOpenJob: shell.openHistoryJob,
          onClose: { shell.preparedContinuation = nil })
          .id(draft.id)
      }
      if let context = shell.visibleHistoryContext {
        HistoryWorkspaceContextBanner(context: context) {
          shell.dismissHistoryContext(context)
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

/// Hosts the SwiftUI workspace branch for the selected route. Native AppKit
/// workspaces in Layers 3 & 4 replace their corresponding route branch in
/// `WorkspaceContainerViewController.makeWorkspaceController`.
private struct WorkspaceRouteHostView: View {
  let shell: ArkDeckShellController
  let isCheckingDevices: Bool
  let selection: ShellSelection

  var body: some View {
    Group {
      if isCheckingDevices {
        ProgressView()
          .controlSize(.large)
          .accessibilityIdentifier("app.devices.checking")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if case .device(let connectKey) = selection {
        DeviceDetailRouteView(shell: shell, connectKey: connectKey)
      } else if case .navigation(let item) = selection {
        ArkDeckWorkspaceRouterView(shell: shell, item: item)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }
}

private struct DeviceDetailRouteView: View {
  let shell: ArkDeckShellController
  let connectKey: String

  var body: some View {
    let deviceList = shell.models.deviceList
    if case .unavailable(let reason) = deviceList.presentation.availability {
      ContentUnavailableView {
        Label("app.devices.unavailable", systemImage: "antenna.radiowaves.left.and.right.slash")
      } description: {
        Text(verbatim: reason)
          .textSelection(.enabled)
          .accessibilityIdentifier("app.devices.unavailable.detailReason")
      } actions: {
        Button(deviceString("device.action.recheck"), action: deviceList.refresh)
          .disabled(deviceList.isRefreshing)
          .accessibilityIdentifier("device.action.recheck")
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let candidate = deviceList.candidate(forConnectKey: connectKey) {
      DeviceDetailView(
        candidate: candidate,
        displayName: deviceList.displayName(for: candidate),
        isRefreshing: deviceList.isRefreshing,
        waitState: deviceList.authorizationWaitState(forConnectKey: connectKey),
        onRecheck: deviceList.refresh,
        onBeginWait: { deviceList.beginAuthorizationWait(forConnectKey: connectKey) },
        onOpenOverview: {
          deviceList.cancelAuthorizationWait()
          shell.selectNavigation(.overview)
        })
    } else {
      ContentUnavailableView {
        Label {
          Text("app.devices.gone")
            .accessibilityIdentifier("app.devices.gone")
        } icon: {
          Image(systemName: "cable.connector.slash")
        }
      } description: {
        Text("app.devices.goneDetail")
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
