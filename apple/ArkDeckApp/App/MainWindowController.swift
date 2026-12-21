import AppKit
import ArkDeckClientKit
import ArkDeckTraceAdapter
import ArkTraceAppSupport
import SwiftUI

private extension NSToolbarItem.Identifier {
  static let deviceStatusCapsule = NSToolbarItem.Identifier("arkdeck.toolbar.deviceStatusCapsule")
  static let workspaceRefresh = NSToolbarItem.Identifier("arkdeck.toolbar.workspaceRefresh")
  static let toggleRightInspector = NSToolbarItem.Identifier("arkdeck.toolbar.toggleRightInspector")
  static let toggleJobInspector = NSToolbarItem.Identifier("arkdeck.toolbar.toggleJobInspector")
  static let updateOrSettings = NSToolbarItem.Identifier("arkdeck.toolbar.updateOrSettings")
}

/// Native AppKit main window controller owning `.fullSizeContentView` +
/// `.unifiedCompact` `NSToolbar`, frame persistence, Xcode Scheme-style device
/// status capsule, and deterministic responder-chain keyboard shortcuts.
final class MainWindowController: NSWindowController, NSToolbarDelegate, NSWindowDelegate,
  NSMenuItemValidation
{
  let shell: ArkDeckShellController
  let splitController: MainSplitViewController

  private let deviceStatusCapsule: DeviceStatusCapsuleControl
  private let refreshButton: NSButton
  private let rightInspectorButton: NSButton
  private let jobInspectorButton: NSButton
  private let updateOrSettingsButton: NSButton

  private var observations: [MainActorObservation] = []
  private var didReportAppearance = false

  private static let requestedFrameSize: CGSize? = {
    let prefix = "--ui-test-window-frame="
    guard let flag = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) else {
      return nil
    }
    let parts = flag.dropFirst(prefix.count).split(separator: "x")
    guard parts.count == 2,
      let width = Double(parts[0]),
      let height = Double(parts[1]),
      width > 0, height > 0
    else { return nil }
    return CGSize(width: width, height: height)
  }()

  private static let requestedAppearance: NSAppearance? = {
    let arguments = ProcessInfo.processInfo.arguments
    if arguments.contains("--ui-test-appearance=dark") {
      return NSAppearance(named: .darkAqua)
    }
    if arguments.contains("--ui-test-appearance=light") {
      return NSAppearance(named: .aqua)
    }
    return nil
  }()

  init(shell: ArkDeckShellController) {
    self.shell = shell
    self.splitController = MainSplitViewController(shell: shell)
    self.deviceStatusCapsule = DeviceStatusCapsuleControl(shell: shell)
    self.refreshButton = NSButton(
      image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
        ?? NSImage(),
      target: nil,
      action: nil)
    self.rightInspectorButton = NSButton(
      image: NSImage(systemSymbolName: "sidebar.trailing", accessibilityDescription: nil)
        ?? NSImage(),
      target: nil,
      action: nil)
    self.jobInspectorButton = NSButton(
      image: NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled", accessibilityDescription: nil)
        ?? NSImage(),
      target: nil,
      action: nil)
    self.updateOrSettingsButton = NSButton(title: "", target: nil, action: nil)

    let defaultSize = Self.requestedFrameSize ?? CGSize(width: 1180, height: 760)
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: defaultSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false)
    window.toolbarStyle = .unifiedCompact
    window.titleVisibility = .visible
    window.titlebarAppearsTransparent = false
    window.isReleasedWhenClosed = false
    window.contentViewController = splitController
    if let appearance = Self.requestedAppearance {
      window.appearance = appearance
    }

    super.init(window: window)
    window.delegate = self

    configureToolbarControls()
    let toolbar = NSToolbar(identifier: "ArkDeckMainToolbar")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    window.toolbar = toolbar
    // Installing the compact toolbar changes the frame-to-content insets.
    // Apply the minimum to the finished window so it remains a frame size.
    window.minSize = NSSize(width: 900, height: 600)

    establishInitialFrame(for: window, requestedSize: Self.requestedFrameSize)
    installObservers()
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    for token in observations { token.cancel() }
  }

  override func showWindow(_ sender: Any?) {
    super.showWindow(sender)
    if !didReportAppearance {
      didReportAppearance = true
      shell.notifyWindowAppeared()
    }
  }

  private func establishInitialFrame(for window: NSWindow, requestedSize: CGSize?) {
    if let requestedSize {
      if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
        let frame = NSRect(
          x: visible.minX,
          y: visible.maxY - requestedSize.height,
          width: requestedSize.width,
          height: requestedSize.height)
        window.setFrame(frame, display: true)
      } else {
        window.setContentSize(requestedSize)
      }
      return
    }

    let skipAutosave = ProcessInfo.processInfo.arguments.contains("--ui-test-reset-shell-selection")
    let restored = skipAutosave ? false : window.setFrameUsingName("ArkDeckMainWindow")
    if !restored {
      let targetSize = CGSize(width: 1180, height: 760)
      if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
        let width = min(targetSize.width, visible.width)
        let height = min(targetSize.height, visible.height)
        let origin = NSPoint(
          x: visible.midX - width / 2,
          y: visible.midY - height / 2)
        window.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: height)), display: false)
      } else {
        window.center()
      }
    }
    if !skipAutosave {
      window.setFrameAutosaveName("ArkDeckMainWindow")
    }
  }

  private func configureToolbarControls() {
    refreshButton.bezelStyle = .toolbar
    refreshButton.isBordered = true
    refreshButton.target = self
    refreshButton.action = #selector(performWorkspaceRefresh(_:))

    rightInspectorButton.bezelStyle = .toolbar
    rightInspectorButton.isBordered = true
    rightInspectorButton.target = self
    rightInspectorButton.action = #selector(toggleRightInspectorPane(_:))
    rightInspectorButton.toolTip = String(localized: "app.toolbar.toggleInspector")
    rightInspectorButton.setAccessibilityIdentifier("app.toolbar.toggleInspector")
    rightInspectorButton.setAccessibilityLabel(String(localized: "app.toolbar.toggleInspector"))

    jobInspectorButton.bezelStyle = .toolbar
    jobInspectorButton.isBordered = true
    jobInspectorButton.target = self
    jobInspectorButton.action = #selector(toggleJobInspectorDrawer(_:))
    jobInspectorButton.toolTip = String(localized: "app.toolbar.toggleJobInspector")
    jobInspectorButton.setAccessibilityIdentifier("app.toolbar.toggleJobInspector")
    jobInspectorButton.setAccessibilityLabel(String(localized: "app.toolbar.toggleJobInspector"))

    updateOrSettingsButton.bezelStyle = .toolbar
    updateOrSettingsButton.isBordered = true
    updateOrSettingsButton.target = self
    updateOrSettingsButton.action = #selector(openSettingsWindow(_:))
  }

  private func installObservers() {
    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      self.window?.title = self.shell.detailTitle
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let title = self.shell.currentRefreshTitle
      let identifier = self.shell.currentRefreshAccessibilityIdentifier
      let busy = self.shell.isCurrentWorkspaceRefreshing
      self.window?.toolbar?.items.first { $0.itemIdentifier == .workspaceRefresh }?.label = title
      self.refreshButton.toolTip = title
      self.refreshButton.setAccessibilityLabel(title)
      self.refreshButton.setAccessibilityIdentifier(identifier)
      self.refreshButton.isEnabled = !busy
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let available = self.shell.commandCenter.canToggleRightInspector
      let visible = self.shell.commandCenter.isRightInspectorVisible
      self.rightInspectorButton.isEnabled = available
      self.rightInspectorButton.isHidden = !available
      self.rightInspectorButton.contentTintColor = visible ? .controlAccentColor : .secondaryLabelColor
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let expanded = self.shell.isJobInspectorExpanded
      self.jobInspectorButton.contentTintColor = expanded ? .controlAccentColor : .secondaryLabelColor
    })

    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      self.updateSettingsToolbarButton(attention: self.shell.models.autoUpdate.attention)
    })
  }

  private func updateSettingsToolbarButton(attention: AutoUpdateViewModel.Attention?) {
    if let attention {
      let title = String(localized: String.LocalizationValue(attention.localizationKey))
      updateOrSettingsButton.title = title
      updateOrSettingsButton.image = NSImage(
        systemSymbolName: attention.systemImageName, accessibilityDescription: nil)
      updateOrSettingsButton.imagePosition = .imageLeading
      updateOrSettingsButton.contentTintColor = attention == .failed ? .systemOrange : .controlAccentColor
      updateOrSettingsButton.toolTip = title
      updateOrSettingsButton.setAccessibilityLabel(title)
      updateOrSettingsButton.setAccessibilityIdentifier("app.toolbar.updateAttention")
    } else {
      let label = String(localized: "app.toolbar.openSettings")
      updateOrSettingsButton.title = ""
      updateOrSettingsButton.image = NSImage(
        systemSymbolName: "gearshape", accessibilityDescription: nil)
      updateOrSettingsButton.imagePosition = .imageOnly
      updateOrSettingsButton.contentTintColor = nil
      updateOrSettingsButton.toolTip = label
      updateOrSettingsButton.setAccessibilityLabel(label)
      updateOrSettingsButton.setAccessibilityIdentifier("app.toolbar.openSettings")
    }
    window?.toolbar?.items.first { $0.itemIdentifier == .updateOrSettings }?.label =
      updateOrSettingsButton.toolTip ?? ""
    updateOrSettingsButton.sizeToFit()
  }

  // MARK: - NSToolbarDelegate

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      .toggleSidebar,
      .sidebarTrackingSeparator,
      .deviceStatusCapsule,
      .flexibleSpace,
      .workspaceRefresh,
      .toggleRightInspector,
      .toggleJobInspector,
      .updateOrSettings,
    ]
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarAllowedItemIdentifiers(toolbar)
  }

  func toolbar(
    _ toolbar: NSToolbar,
    itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    switch itemIdentifier {
    case .deviceStatusCapsule:
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = deviceStatusCapsule
      item.label = String(localized: "app.toolbar.deviceCapsule.label")
      return item

    case .workspaceRefresh:
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = refreshButton
      item.label = shell.currentRefreshTitle
      return item

    case .toggleRightInspector:
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = rightInspectorButton
      item.label = String(localized: "app.toolbar.toggleInspector")
      return item

    case .toggleJobInspector:
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = jobInspectorButton
      item.label = String(localized: "app.toolbar.toggleJobInspector")
      return item

    case .updateOrSettings:
      let item = NSToolbarItem(itemIdentifier: itemIdentifier)
      item.view = updateOrSettingsButton
      item.label = updateOrSettingsButton.toolTip ?? String(localized: "app.toolbar.openSettings")
      return item

    default:
      return nil
    }
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    shell.notifyWindowClosing()
  }

  // MARK: - Responder Chain Actions & Menu Validation

  @objc func selectWorkspaceFromMenu(_ sender: NSMenuItem) {
    let items = ArkDeckNavigationItem.allCases
    guard sender.tag >= 0, sender.tag < items.count else { return }
    shell.selectNavigation(items[sender.tag])
  }

  @objc func toggleSidebarPane(_ sender: Any?) {
    splitController.toggleSidebarCollapsed()
  }

  @objc func toggleRightInspectorPane(_ sender: Any?) {
    shell.commandCenter.rightInspectorToggleAction?()
  }

  @objc func toggleJobInspectorDrawer(_ sender: Any?) {
    shell.toggleJobInspector()
  }

  @objc func performWorkspaceFind(_ sender: Any?) {
    guard let search = shell.commandCenter.searchAction, search.isEnabled else { return }
    search.perform()
  }

  @objc func performWorkspaceRefresh(_ sender: Any?) {
    shell.refreshCurrentWorkspace()
  }

  @objc func openSettingsWindow(_ sender: Any?) {
    ArkDeckWindowRouter.shared.openSettings()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    switch menuItem.action {
    case #selector(performWorkspaceFind(_:)):
      if let search = shell.commandCenter.searchAction {
        menuItem.title = search.title
        menuItem.isHidden = false
        return search.isEnabled
      } else {
        menuItem.title = String(localized: "app.menu.find")
        menuItem.isHidden = true
        return false
      }
    case #selector(performWorkspaceRefresh(_:)):
      if let refresh = shell.commandCenter.refreshAction {
        menuItem.title = refresh.title
        return refresh.isEnabled
      }
      menuItem.title = shell.currentRefreshTitle
      return !shell.isCurrentWorkspaceRefreshing
    case #selector(toggleRightInspectorPane(_:)):
      return shell.commandCenter.canToggleRightInspector
    case #selector(toggleSidebarPane(_:)), #selector(toggleJobInspectorDrawer(_:)):
      return true
    case #selector(selectWorkspaceFromMenu(_:)):
      let items = ArkDeckNavigationItem.allCases
      if menuItem.tag >= 0, menuItem.tag < items.count {
        menuItem.state = shell.selection == .navigation(items[menuItem.tag]) ? .on : .off
      }
      return true
    default:
      return true
    }
  }
}

// MARK: - Auxiliary Native Window Controllers

@Observable
final class SettingsPaneSelection {
  var current: SettingsPane = .general
}

/// Native macOS `.preference` Settings window controller using an `NSToolbar`
/// for the seven Settings partitions while retaining lazy `SettingsSceneLoader`
/// model construction.
final class SettingsWindowController: NSWindowController, NSToolbarDelegate {
  private let selection = SettingsPaneSelection()
  private let toolbarIdentifier = NSToolbar.Identifier("ArkDeckSettingsToolbar")

  init(models: ArkDeckAppModelStore) {
    let hosting = NSHostingController(
      rootView: SettingsSceneLoader(models: models, paneSelection: selection))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 620),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.identifier = NSUserInterfaceItemIdentifier("com_apple_SwiftUI_Settings_window")
    window.title = SettingsPane.general.localizedTitle
    window.toolbarStyle = .preference
    window.minSize = NSSize(width: 760, height: 560)
    window.isReleasedWhenClosed = false
    window.contentViewController = hosting

    super.init(window: window)

    let toolbar = NSToolbar(identifier: toolbarIdentifier)
    toolbar.delegate = self
    toolbar.displayMode = .iconAndLabel
    toolbar.allowsUserCustomization = false
    toolbar.selectedItemIdentifier = SettingsPane.general.toolbarItemIdentifier
    window.toolbar = toolbar
    window.center()
  }

  required init?(coder: NSCoder) { nil }

  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    SettingsPane.allCases.map(\.toolbarItemIdentifier)
  }

  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarAllowedItemIdentifiers(toolbar)
  }

  func toolbarSelectableItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarAllowedItemIdentifiers(toolbar)
  }

  func toolbar(
    _ toolbar: NSToolbar,
    itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    guard let pane = SettingsPane.allCases.first(where: { $0.toolbarItemIdentifier == itemIdentifier })
    else { return nil }
    let item = NSToolbarItem(itemIdentifier: itemIdentifier)
    let title = pane.localizedTitle
    item.label = title
    item.paletteLabel = title
    item.image = NSImage(systemSymbolName: pane.systemImageName, accessibilityDescription: title)
    item.target = self
    item.action = #selector(selectPane(_:))
    item.tag = SettingsPane.allCases.firstIndex(of: pane) ?? 0
    return item
  }

  @objc private func selectPane(_ sender: NSToolbarItem) {
    let panes = SettingsPane.allCases
    guard sender.tag >= 0, sender.tag < panes.count else { return }
    let pane = panes[sender.tag]
    selection.current = pane
    window?.title = pane.localizedTitle
    window?.toolbar?.selectedItemIdentifier = pane.toolbarItemIdentifier
  }
}

final class TraceViewerWindowController: NSWindowController, NSMenuItemValidation {
  private let models: ArkDeckAppModelStore

  init(models: ArkDeckAppModelStore) {
    self.models = models
    let hosting = NSHostingController(rootView: TraceViewerSceneView(models: models))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1_280, height: 800),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = "Trace Viewer"
    window.minSize = NSSize(width: 900, height: 600)
    window.isReleasedWhenClosed = false
    window.contentViewController = hosting
    super.init(window: window)
    window.center()
  }

  required init?(coder: NSCoder) { nil }

  @objc func performWorkspaceFind(_ sender: Any?) {
    models.traceDocument?.focusProcessFilter()
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(performWorkspaceFind(_:)) {
      menuItem.title = traceViewerText("Filter Trace Processes")
      menuItem.isHidden = false
      return models.traceRuntime.phase == .ready
        && (models.traceDocument?.trackGroups.isEmpty == false)
    }
    return true
  }
}

final class TraceShortcutsWindowController: NSWindowController {
  init() {
    let hosting = NSHostingController(rootView: ShortcutHelpView())
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 520, height: 620),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered,
      defer: false)
    window.title = traceViewerText("Trace Keyboard Shortcuts")
    window.isReleasedWhenClosed = false
    window.contentViewController = hosting
    super.init(window: window)
    window.center()
  }

  required init?(coder: NSCoder) { nil }
}

// MARK: - Main Menu Construction

@MainActor
enum ArkDeckMainMenuBuilder {
  static func build(delegate: ArkDeckApplicationDelegate) -> NSMenu {
    let mainMenu = NSMenu()

    // App menu
    let appMenuItem = NSMenuItem()
    let appMenu = NSMenu(title: "ArkDeck")
    appMenu.addItem(
      withTitle: String(localized: "app.menu.about"),
      action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
      keyEquivalent: "")
    appMenu.addItem(.separator())
    let settingsItem = NSMenuItem(
      title: String(localized: "app.menu.settings"),
      action: #selector(ArkDeckApplicationDelegate.openSettings(_:)),
      keyEquivalent: ",")
    settingsItem.target = delegate
    appMenu.addItem(settingsItem)
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: String(localized: "app.menu.hide"),
      action: #selector(NSApplication.hide(_:)),
      keyEquivalent: "h")
    let hideOthers = NSMenuItem(
      title: String(localized: "app.menu.hideOthers"),
      action: #selector(NSApplication.hideOtherApplications(_:)),
      keyEquivalent: "h")
    hideOthers.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(hideOthers)
    appMenu.addItem(
      withTitle: String(localized: "app.menu.showAll"),
      action: #selector(NSApplication.unhideAllApplications(_:)),
      keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(
      withTitle: String(localized: "app.menu.quit"),
      action: #selector(NSApplication.terminate(_:)),
      keyEquivalent: "q")
    appMenuItem.submenu = appMenu
    mainMenu.addItem(appMenuItem)

    // File menu
    let fileMenuItem = NSMenuItem()
    let fileMenu = NSMenu(title: String(localized: "app.menu.file"))
    let newWindow = NSMenuItem(
      title: String(localized: "app.menu.newWindow"),
      action: #selector(ArkDeckApplicationDelegate.showMainWindow(_:)),
      keyEquivalent: "")
    newWindow.target = delegate
    fileMenu.addItem(newWindow)
    fileMenu.addItem(
      withTitle: String(localized: "app.menu.closeWindow"),
      action: #selector(NSWindow.performClose(_:)),
      keyEquivalent: "w")
    fileMenuItem.submenu = fileMenu
    mainMenu.addItem(fileMenuItem)

    // Edit menu
    let editMenuItem = NSMenuItem()
    let editMenu = NSMenu(title: String(localized: "app.menu.edit"))
    editMenu.addItem(
      withTitle: String(localized: "app.menu.undo"),
      action: Selector(("undo:")),
      keyEquivalent: "z")
    let redo = NSMenuItem(
      title: String(localized: "app.menu.redo"),
      action: Selector(("redo:")),
      keyEquivalent: "Z")
    editMenu.addItem(redo)
    editMenu.addItem(.separator())
    editMenu.addItem(
      withTitle: String(localized: "app.menu.cut"),
      action: #selector(NSText.cut(_:)),
      keyEquivalent: "x")
    editMenu.addItem(
      withTitle: String(localized: "app.menu.copy"),
      action: #selector(NSText.copy(_:)),
      keyEquivalent: "c")
    editMenu.addItem(
      withTitle: String(localized: "app.menu.paste"),
      action: #selector(NSText.paste(_:)),
      keyEquivalent: "v")
    editMenu.addItem(
      withTitle: String(localized: "app.menu.selectAll"),
      action: #selector(NSText.selectAll(_:)),
      keyEquivalent: "a")
    editMenu.addItem(.separator())
    editMenu.addItem(
      withTitle: String(localized: "app.menu.find"),
      action: #selector(MainWindowController.performWorkspaceFind(_:)),
      keyEquivalent: "f")
    editMenu.addItem(
      withTitle: String(localized: "app.menu.refresh"),
      action: #selector(MainWindowController.performWorkspaceRefresh(_:)),
      keyEquivalent: "r")
    editMenuItem.submenu = editMenu
    mainMenu.addItem(editMenuItem)

    // View menu
    let viewMenuItem = NSMenuItem()
    let viewMenu = NSMenu(title: String(localized: "app.menu.view"))
    let toggleSidebar = NSMenuItem(
      title: String(localized: "app.menu.toggleSidebar"),
      action: #selector(MainWindowController.toggleSidebarPane(_:)),
      keyEquivalent: "0")
    toggleSidebar.keyEquivalentModifierMask = [.command]
    viewMenu.addItem(toggleSidebar)

    let toggleInspector = NSMenuItem(
      title: String(localized: "app.menu.toggleInspector"),
      action: #selector(MainWindowController.toggleRightInspectorPane(_:)),
      keyEquivalent: "0")
    toggleInspector.keyEquivalentModifierMask = [.command, .option]
    viewMenu.addItem(toggleInspector)

    let toggleJobDrawer = NSMenuItem(
      title: String(localized: "app.menu.toggleJobInspector"),
      action: #selector(MainWindowController.toggleJobInspectorDrawer(_:)),
      keyEquivalent: "Y")
    toggleJobDrawer.keyEquivalentModifierMask = [.command, .shift]
    viewMenu.addItem(toggleJobDrawer)

    let toggleJobDrawerAlt = NSMenuItem(
      title: String(localized: "app.menu.toggleJobInspector"),
      action: #selector(MainWindowController.toggleJobInspectorDrawer(_:)),
      keyEquivalent: "J")
    toggleJobDrawerAlt.keyEquivalentModifierMask = [.command, .shift]
    toggleJobDrawerAlt.isAlternate = true
    viewMenu.addItem(toggleJobDrawerAlt)

    viewMenuItem.submenu = viewMenu
    mainMenu.addItem(viewMenuItem)

    // Navigate menu (⌘1..⌘8)
    let navigateMenuItem = NSMenuItem()
    let navigateMenu = NSMenu(title: String(localized: "app.menu.navigate"))
    for (index, item) in ArkDeckNavigationItem.allCases.enumerated() {
      let navItem = NSMenuItem(
        title: item.localizedTitle,
        action: #selector(MainWindowController.selectWorkspaceFromMenu(_:)),
        keyEquivalent: item.shortcutKey)
      navItem.keyEquivalentModifierMask = [.command]
      navItem.tag = index
      navigateMenu.addItem(navItem)
    }
    navigateMenuItem.submenu = navigateMenu
    mainMenu.addItem(navigateMenuItem)

    // Trace menu
    let traceMenuItem = NSMenuItem()
    let traceMenu = NSMenu(title: "Trace")
    let captureTrace = NSMenuItem(
      title: traceViewerText("Capture Trace…"),
      action: #selector(ArkDeckApplicationDelegate.captureTrace(_:)),
      keyEquivalent: "n")
    captureTrace.target = delegate
    traceMenu.addItem(captureTrace)

    let openTrace = NSMenuItem(
      title: traceViewerText("Open Trace…"),
      action: #selector(ArkDeckApplicationDelegate.openTraceDocument(_:)),
      keyEquivalent: "O")
    openTrace.keyEquivalentModifierMask = [.command, .shift]
    openTrace.target = delegate
    traceMenu.addItem(openTrace)

    let reloadTrace = NSMenuItem(
      title: traceViewerText("Reload Trace"),
      action: #selector(ArkDeckApplicationDelegate.reloadTraceDocument(_:)),
      keyEquivalent: "R")
    reloadTrace.keyEquivalentModifierMask = [.command, .shift]
    reloadTrace.target = delegate
    traceMenu.addItem(reloadTrace)

    traceMenu.addItem(.separator())

    let filterProcesses = NSMenuItem(
      title: traceViewerText("Filter Trace Processes"),
      action: #selector(ArkDeckApplicationDelegate.filterTraceProcesses(_:)),
      keyEquivalent: "")
    filterProcesses.target = delegate
    traceMenu.addItem(filterProcesses)

    let searchEvents = NSMenuItem(
      title: traceViewerText("viewer.searchEvents.menu"),
      action: #selector(ArkDeckApplicationDelegate.searchTraceEvents(_:)),
      keyEquivalent: "F")
    searchEvents.keyEquivalentModifierMask = [.command, .shift]
    searchEvents.target = delegate
    traceMenu.addItem(searchEvents)

    traceMenuItem.submenu = traceMenu
    mainMenu.addItem(traceMenuItem)

    // Window menu
    let windowMenuItem = NSMenuItem()
    let windowMenu = NSMenu(title: String(localized: "app.menu.window"))
    windowMenu.addItem(
      withTitle: String(localized: "app.menu.minimize"),
      action: #selector(NSWindow.performMiniaturize(_:)),
      keyEquivalent: "m")
    windowMenu.addItem(
      withTitle: String(localized: "app.menu.zoom"),
      action: #selector(NSWindow.performZoom(_:)),
      keyEquivalent: "")
    windowMenuItem.submenu = windowMenu
    mainMenu.addItem(windowMenuItem)
    NSApp.windowsMenu = windowMenu

    // Help menu
    let helpMenuItem = NSMenuItem()
    let helpMenu = NSMenu(title: String(localized: "app.menu.help"))
    let shortcutsItem = NSMenuItem(
      title: traceViewerText("Trace Keyboard Shortcuts"),
      action: #selector(ArkDeckApplicationDelegate.openTraceShortcuts(_:)),
      keyEquivalent: "")
    shortcutsItem.target = delegate
    helpMenu.addItem(shortcutsItem)
    helpMenuItem.submenu = helpMenu
    mainMenu.addItem(helpMenuItem)
    NSApp.helpMenu = helpMenu

    return mainMenu
  }
}
