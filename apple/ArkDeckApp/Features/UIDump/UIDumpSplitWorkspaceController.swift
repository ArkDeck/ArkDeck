import AppKit
import ArkDeckClientKit
import Observation
import SwiftUI

/// Observable focus token allowing the native `WorkspaceCommandCenter` `⌘F`
/// handler to target `AdvancedDumpInspectorView`'s search box when that tab is
/// active, without fighting the tree's `NSSearchField`.
@Observable
final class UIDumpAdvancedSearchFocusToken {
  private(set) var requestID: UInt64 = 0

  func requestFocus() {
    requestID &+= 1
  }
}

/// Top-level edge-to-edge Reveal-grade UI Dump workbench controller.
///
/// Composes a compact native AppKit control strip, a 3-column horizontal
/// `NSSplitViewController` (Screenshot Stage | `NSOutlineView` Component Tree |
/// collapsible Xcode-style Properties Inspector), and the stage-timing footer.
final class UIDumpSplitWorkspaceController: NSViewController {
  private let model: UIDumpWorkspaceViewModel
  private let commandCenter: WorkspaceCommandCenter
  private let advancedSearchFocus = UIDumpAdvancedSearchFocusToken()
  private var observations: [MainActorObservation] = []

  // Top control strip
  private let topBarView = NSView()
  private let targetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let rootPopup = NSPopUpButton(frame: .zero, pullsDown: false)
  private let timestampLabel = NSTextField(labelWithString: "")
  private let showBoundsCheckbox = NSButton(checkboxWithTitle: "", target: nil, action: nil)
  private let recaptureButton = NSButton(title: "", target: nil, action: nil)
  private let topSeparator = NSBox()

  // Content container
  private let contentContainer = NSView()
  private let splitController: UIDumpThreeColumnSplitController
  private let emptyHostController: NSHostingController<UIDumpEmptyStateView>
  private let loadingHostController: NSHostingController<UIDumpHistoryLoadingView>

  // Footer
  private let footerSeparator = NSBox()
  private let footerHostController: NSHostingController<UIDumpFooterContainerView>
  private var footerHeightConstraint: NSLayoutConstraint?

  private var targetIDs: [String] = []
  private var rootIDs: [String] = []
  private var activeMode: ContentMode?
  private var didStartInitialRefresh = false

  private enum ContentMode: Equatable {
    case loadingHistory
    case empty
    case capture
  }

  init(
    model: UIDumpWorkspaceViewModel,
    commandCenter: WorkspaceCommandCenter? = nil
  ) {
    self.model = model
    self.commandCenter = commandCenter
      ?? ArkDeckWindowRouter.shared.commandCenter
      ?? WorkspaceCommandCenter()
    self.splitController = UIDumpThreeColumnSplitController(
      model: model,
      advancedSearchFocus: advancedSearchFocus)
    self.emptyHostController = NSHostingController(rootView: UIDumpEmptyStateView(model: model))
    self.loadingHostController = NSHostingController(rootView: UIDumpHistoryLoadingView())
    self.footerHostController = NSHostingController(rootView: UIDumpFooterContainerView(model: model))
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    for observation in observations {
      observation.cancel()
    }
  }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

    configureTopBar()
    contentContainer.translatesAutoresizingMaskIntoConstraints = false

    footerSeparator.translatesAutoresizingMaskIntoConstraints = false
    footerSeparator.boxType = .separator
    footerSeparator.isHidden = true

    addChild(footerHostController)
    footerHostController.sizingOptions = []
    let footerView = footerHostController.view
    footerView.translatesAutoresizingMaskIntoConstraints = false
    footerView.isHidden = true

    // Mount all three content children upfront and toggle visibility so pane
    // split geometry survives transient state changes cleanly.
    addChild(splitController)
    addChild(emptyHostController)
    addChild(loadingHostController)
    emptyHostController.sizingOptions = []
    loadingHostController.sizingOptions = []

    for childView in [splitController.view, emptyHostController.view, loadingHostController.view] {
      childView.translatesAutoresizingMaskIntoConstraints = false
      childView.isHidden = true
      contentContainer.addSubview(childView)
      NSLayoutConstraint.activate([
        childView.topAnchor.constraint(equalTo: contentContainer.topAnchor),
        childView.leadingAnchor.constraint(equalTo: contentContainer.leadingAnchor),
        childView.trailingAnchor.constraint(equalTo: contentContainer.trailingAnchor),
        childView.bottomAnchor.constraint(equalTo: contentContainer.bottomAnchor),
      ])
    }

    root.addSubview(topBarView)
    root.addSubview(topSeparator)
    root.addSubview(contentContainer)
    root.addSubview(footerSeparator)
    root.addSubview(footerView)

    let footerHeight = footerView.heightAnchor.constraint(equalToConstant: 0)
    footerHeight.isActive = true
    footerHeightConstraint = footerHeight

    NSLayoutConstraint.activate([
      topBarView.topAnchor.constraint(equalTo: root.topAnchor),
      topBarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      topBarView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      topBarView.heightAnchor.constraint(equalToConstant: 36),

      topSeparator.topAnchor.constraint(equalTo: topBarView.bottomAnchor),
      topSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      topSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      topSeparator.heightAnchor.constraint(equalToConstant: 1),

      contentContainer.topAnchor.constraint(equalTo: topSeparator.bottomAnchor),
      contentContainer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      contentContainer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      contentContainer.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor),

      footerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      footerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      footerSeparator.bottomAnchor.constraint(equalTo: footerView.topAnchor),
      footerSeparator.heightAnchor.constraint(equalToConstant: 1),

      footerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      footerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      footerView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])

    self.view = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    installObservers()
    if !didStartInitialRefresh {
      didStartInitialRefresh = true
      model.refresh()
    }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    registerCommands()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    let owner = ObjectIdentifier(self)
    commandCenter.clearSearch(owner: owner)
    commandCenter.clearRefresh(owner: owner)
    commandCenter.clearRightInspector(owner: owner)
  }

  // MARK: - Top Control Strip

  private func configureTopBar() {
    topBarView.translatesAutoresizingMaskIntoConstraints = false
    topBarView.wantsLayer = true
    topBarView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

    targetPopup.translatesAutoresizingMaskIntoConstraints = false
    targetPopup.controlSize = .small
    targetPopup.font = .systemFont(ofSize: 11.5)
    targetPopup.target = self
    targetPopup.action = #selector(targetSelectionChanged(_:))
    targetPopup.setAccessibilityIdentifier("viewer.target")
    targetPopup.setAccessibilityLabel(viewerText("viewer.toolbar.device"))

    rootPopup.translatesAutoresizingMaskIntoConstraints = false
    rootPopup.controlSize = .small
    rootPopup.font = .systemFont(ofSize: 11.5)
    rootPopup.target = self
    rootPopup.action = #selector(rootSelectionChanged(_:))
    rootPopup.isHidden = true
    rootPopup.setAccessibilityIdentifier("viewer.root")
    rootPopup.setAccessibilityLabel(viewerText("viewer.toolbar.currentScreen"))

    timestampLabel.translatesAutoresizingMaskIntoConstraints = false
    timestampLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    timestampLabel.textColor = .secondaryLabelColor
    timestampLabel.lineBreakMode = .byTruncatingTail
    timestampLabel.isHidden = true

    showBoundsCheckbox.translatesAutoresizingMaskIntoConstraints = false
    showBoundsCheckbox.title = viewerText("viewer.pane.showBounds")
    showBoundsCheckbox.controlSize = .small
    showBoundsCheckbox.font = .systemFont(ofSize: 11.5)
    showBoundsCheckbox.target = self
    showBoundsCheckbox.action = #selector(showBoundsToggled(_:))
    showBoundsCheckbox.isHidden = true
    showBoundsCheckbox.setAccessibilityIdentifier("viewer.showBounds")

    recaptureButton.translatesAutoresizingMaskIntoConstraints = false
    recaptureButton.bezelStyle = .push
    recaptureButton.bezelColor = .controlAccentColor
    recaptureButton.controlSize = .small
    recaptureButton.font = .systemFont(ofSize: 11.5, weight: .medium)
    recaptureButton.image = NSImage(
      systemSymbolName: "camera.viewfinder",
      accessibilityDescription: nil)
    recaptureButton.imagePosition = .imageLeading
    recaptureButton.target = self
    recaptureButton.action = #selector(recaptureAction(_:))
    recaptureButton.setAccessibilityIdentifier("viewer.recapture")

    let leadingStack = NSStackView(views: [targetPopup, rootPopup, timestampLabel])
    leadingStack.translatesAutoresizingMaskIntoConstraints = false
    leadingStack.orientation = .horizontal
    leadingStack.alignment = .centerY
    leadingStack.spacing = 8

    let trailingStack = NSStackView(views: [showBoundsCheckbox, recaptureButton])
    trailingStack.translatesAutoresizingMaskIntoConstraints = false
    trailingStack.orientation = .horizontal
    trailingStack.alignment = .centerY
    trailingStack.spacing = 10

    topBarView.addSubview(leadingStack)
    topBarView.addSubview(trailingStack)

    topSeparator.translatesAutoresizingMaskIntoConstraints = false
    topSeparator.boxType = .separator

    NSLayoutConstraint.activate([
      targetPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
      targetPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 230),
      rootPopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 120),
      rootPopup.widthAnchor.constraint(lessThanOrEqualToConstant: 200),

      leadingStack.leadingAnchor.constraint(equalTo: topBarView.leadingAnchor, constant: 12),
      leadingStack.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
      leadingStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingStack.leadingAnchor, constant: -12),

      trailingStack.trailingAnchor.constraint(equalTo: topBarView.trailingAnchor, constant: -12),
      trailingStack.centerYAnchor.constraint(equalTo: topBarView.centerYAnchor),
    ])
  }

  // MARK: - Observation & Command Registration

  private func installObservers() {
    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      self.syncTopBarAndMode()
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      _ = self.model.inspectorTab
      _ = self.model.advancedDumpFields.count
      _ = self.model.capture?.identity.jobID
      _ = self.model.isRefreshing
      _ = self.model.isCapturing
      if unsafe self.view.superview != nil {
        self.registerCommands()
      }
    })
  }

  private func syncTopBarAndMode() {
    // 1. Target picker
    let targets = model.targets
    let nextTargetIDs = [""] + targets.map(\.id)
    let targetTitles = [viewerText("viewer.toolbar.noDevice")] + targets.map { model.deviceTitle($0) }
    if targetIDs != nextTargetIDs || targetPopup.itemTitles != targetTitles {
      targetIDs = nextTargetIDs
      targetPopup.removeAllItems()
      targetPopup.addItems(withTitles: targetTitles)
    }
    if let selectedIndex = targetIDs.firstIndex(of: model.selectedTargetID) {
      targetPopup.selectItem(at: selectedIndex)
    } else {
      targetPopup.selectItem(at: 0)
    }

    // 2. Capture-dependent controls
    if let capture = model.capture {
      let nextRoots = capture.roots
      let rootTitles = nextRoots.map {
        model.nodeTitle($0) ?? viewerText("viewer.toolbar.currentScreen")
      }
      if rootIDs != nextRoots || rootPopup.itemTitles != rootTitles {
        rootIDs = nextRoots
        rootPopup.removeAllItems()
        rootPopup.addItems(withTitles: rootTitles)
      }
      if let idx = rootIDs.firstIndex(of: model.selectedRootIdentity) {
        rootPopup.selectItem(at: idx)
      }
      rootPopup.isHidden = nextRoots.isEmpty

      timestampLabel.stringValue = capture.identity.capturedAtUTC
      timestampLabel.toolTip = capture.identity.capturedAtUTC
      timestampLabel.isHidden = false

      showBoundsCheckbox.state = model.showBounds ? .on : .off
      showBoundsCheckbox.isHidden = false
    } else {
      rootIDs = []
      rootPopup.removeAllItems()
      rootPopup.isHidden = true
      timestampLabel.isHidden = true
      showBoundsCheckbox.isHidden = true
    }

    // 3. Recapture button
    let captureTitle = model.isCapturing
      ? viewerText("viewer.toolbar.capturing")
      : viewerText(model.capture == nil ? "viewer.toolbar.capture" : "viewer.toolbar.recapture")
    recaptureButton.title = captureTitle
    recaptureButton.setAccessibilityLabel(captureTitle)
    recaptureButton.isEnabled = model.canRecapture

    // 4. Content mode
    let nextMode: ContentMode
    if model.isOpeningHistoryCapture {
      nextMode = .loadingHistory
    } else if model.capture != nil {
      nextMode = .capture
    } else {
      nextMode = .empty
    }
    if activeMode != nextMode {
      activeMode = nextMode
      loadingHostController.view.isHidden = nextMode != .loadingHistory
      emptyHostController.view.isHidden = nextMode != .empty
      splitController.view.isHidden = nextMode != .capture
    }

    // 5. Footer visibility
    let showFooter = model.capture != nil
    footerSeparator.isHidden = !showFooter
    footerHostController.view.isHidden = !showFooter
    footerHeightConstraint?.constant = showFooter ? 26 : 0
  }

  private func registerCommands() {
    let owner = ObjectIdentifier(self)
    commandCenter.setRefresh(
      WorkspaceKeyboardAction(
        title: viewerText("viewer.toolbar.refresh"),
        isEnabled: !(model.isRefreshing || model.isCapturing),
        perform: { [weak model] in model?.refresh() }),
      owner: owner)

    let useAdvancedSearch = model.inspectorTab == .advancedDump && !model.advancedDumpFields.isEmpty
    if useAdvancedSearch {
      commandCenter.setSearch(
        WorkspaceKeyboardAction(
          title: viewerText("viewer.advancedDump.search"),
          isEnabled: true,
          perform: { [weak advancedSearchFocus] in
            advancedSearchFocus?.requestFocus()
          }),
        owner: owner)
    } else {
      commandCenter.setSearch(
        WorkspaceKeyboardAction(
          title: viewerText("viewer.search.commandTitle"),
          isEnabled: model.capture != nil,
          perform: { [weak splitController] in
            splitController?.focusTreeSearch()
          }),
        owner: owner)
    }

    commandCenter.setRightInspector(
      available: model.capture != nil,
      visible: !splitController.isInspectorCollapsed,
      owner: owner,
      toggle: { [weak self] in
        guard let self else { return }
        self.splitController.toggleInspector()
        self.registerCommands()
      })
  }

  // MARK: - Actions

  @objc private func targetSelectionChanged(_ sender: NSPopUpButton) {
    let idx = sender.indexOfSelectedItem
    guard idx >= 0, idx < targetIDs.count else { return }
    model.setTargetID(targetIDs[idx])
  }

  @objc private func rootSelectionChanged(_ sender: NSPopUpButton) {
    let idx = sender.indexOfSelectedItem
    guard idx >= 0, idx < rootIDs.count else { return }
    model.setRoot(rootIDs[idx])
  }

  @objc private func showBoundsToggled(_ sender: NSButton) {
    model.setShowBounds(sender.state == .on)
  }

  @objc private func recaptureAction(_ sender: Any?) {
    model.recapture()
  }
}

/// Three-column horizontal `NSSplitViewController` for UI Dump:
/// `[Screenshot Stage | Native NSOutlineView Component Tree | Collapsible Inspector]`
final class UIDumpThreeColumnSplitController: NSSplitViewController {
  private let model: UIDumpWorkspaceViewModel
  private let screenshotController: UIDumpScreenshotStageViewController
  private let treeController: UIDumpOutlineTreeViewController
  private let inspectorHostController: NSHostingController<UIDumpInspectorPaneView>

  private var screenshotItem: NSSplitViewItem!
  private var treeItem: NSSplitViewItem!
  private var inspectorItem: NSSplitViewItem!
  private var didApplyInitialProportions = false

  private let customSplitView = UIDumpThreeColumnSplitView()

  init(
    model: UIDumpWorkspaceViewModel,
    advancedSearchFocus: UIDumpAdvancedSearchFocusToken
  ) {
    self.model = model
    self.screenshotController = UIDumpScreenshotStageViewController(model: model)
    self.treeController = UIDumpOutlineTreeViewController(model: model)
    self.inspectorHostController = NSHostingController(
      rootView: UIDumpInspectorPaneView(
        model: model,
        advancedSearchFocus: advancedSearchFocus))
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    self.splitView = customSplitView
    super.loadView()
  }

  override func viewDidLoad() {
    super.viewDidLoad()

    splitView.isVertical = true
    splitView.dividerStyle = .thin
    splitView.setAccessibilityIdentifier("viewer.split")
    if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test-window-frame=") }) {
      splitView.autosaveName = "ArkDeckUIDumpThreeColumnSplit"
    }

    screenshotItem = NSSplitViewItem(viewController: screenshotController)
    screenshotItem.minimumThickness = 250
    screenshotItem.holdingPriority = .defaultLow

    treeItem = NSSplitViewItem(viewController: treeController)
    treeItem.minimumThickness = 260
    treeItem.holdingPriority = .defaultLow

    inspectorHostController.sizingOptions = []
    inspectorItem = NSSplitViewItem(viewController: inspectorHostController)
    inspectorItem.minimumThickness = 260
    inspectorItem.maximumThickness = 520
    inspectorItem.canCollapse = true
    inspectorItem.holdingPriority = .defaultHigh

    addSplitViewItem(screenshotItem)
    addSplitViewItem(treeItem)
    addSplitViewItem(inspectorItem)
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    if !didApplyInitialProportions, splitView.bounds.width >= 800 {
      didApplyInitialProportions = true
      let total = splitView.bounds.width
      let firstDivider = floor(total * 0.34)
      let secondDivider = floor(total * 0.68)
      splitView.setPosition(firstDivider, ofDividerAt: 0)
      splitView.setPosition(secondDivider, ofDividerAt: 1)
    }
  }

  var isInspectorCollapsed: Bool {
    inspectorItem?.isCollapsed ?? false
  }

  func toggleInspector() {
    guard let inspectorItem else { return }
    inspectorItem.animator().isCollapsed.toggle()
  }

  func focusTreeSearch() {
    treeController.focusSearchField()
  }
}

private final class UIDumpThreeColumnSplitView: NSSplitView {
  override var dividerColor: NSColor { .separatorColor }
}
