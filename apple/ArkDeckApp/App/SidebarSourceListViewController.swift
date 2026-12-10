import AppKit
import ArkDeckClientKit
import ArkDeckCore
import Foundation

/// Native AppKit Source List sidebar backed by `NSVisualEffectView` (`.sidebar`)
/// and `NSOutlineView` (`.sourceList`).
///
/// Compact 28pt navigation rows with SF Symbols, live device candidate rows
/// with right-click rename/re-check context menu, startup evidence timing on
/// first real row draw, and active-job badge on History.
final class SidebarSourceListViewController: NSViewController, NSOutlineViewDataSource,
  NSOutlineViewDelegate, NSMenuDelegate
{
  private let shell: ArkDeckShellController
  private var observation: MainActorObservation?
  private var isSyncingSelection = false
  private var startupEvidenceByConnectKey: [String: TimeInterval] = [:]

  private let visualEffectView = NSVisualEffectView()
  private let scrollView = NSScrollView()
  private let outlineView = NSOutlineView()
  private let contextMenu = NSMenu()
  private var contextMenuConnectKey: String?

  private var sections: [SidebarSectionNode] = []

  init(shell: ArkDeckShellController) {
    self.shell = shell
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    observation?.cancel()
  }

  override func loadView() {
    visualEffectView.material = .sidebar
    visualEffectView.blendingMode = .behindWindow
    visualEffectView.state = .followsWindowActiveState
    visualEffectView.translatesAutoresizingMaskIntoConstraints = false

    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("SidebarColumn"))
    column.resizingMask = .autoresizingMask
    outlineView.addTableColumn(column)
    unsafe outlineView.outlineTableColumn = column
    outlineView.headerView = nil
    outlineView.style = .sourceList
    outlineView.floatsGroupRows = false
    outlineView.indentationPerLevel = 0
    outlineView.intercellSpacing = NSSize(width: 0, height: 1)
    outlineView.rowSizeStyle = .custom
    outlineView.allowsEmptySelection = false
    outlineView.allowsMultipleSelection = false
    outlineView.autoresizesOutlineColumn = true
    outlineView.backgroundColor = .clear
    outlineView.setAccessibilityIdentifier("app.sidebar.outline")

    outlineView.dataSource = self
    outlineView.delegate = self

    contextMenu.delegate = self
    outlineView.menu = contextMenu

    scrollView.documentView = outlineView
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.translatesAutoresizingMaskIntoConstraints = false

    visualEffectView.addSubview(scrollView)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: visualEffectView.topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: visualEffectView.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: visualEffectView.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: visualEffectView.bottomAnchor),
    ])

    self.view = visualEffectView
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    observation = MainActorObservation { [weak self] in
      self?.reloadFromState()
    }
  }

  // MARK: - Model Sync

  private func reloadFromState() {
    let deviceList = shell.models.deviceList
    let devicePresentation = deviceList.presentation
    let customNames = deviceList.customDisplayNames
    _ = customNames
    let activeJobCount = shell.models.runtimeHistory.presentation.jobs.count { job in
      !job.hasEstablishedCurrentEpoch && (JobState(rawValue: job.state)?.isTerminal == false)
    }

    var deviceSectionItems: [SidebarRowNode] = [
      SidebarRowNode(kind: .navigation(.overview))
    ]
    switch devicePresentation.availability {
    case .checking:
      break
    case .unavailable(let reason):
      deviceSectionItems.append(SidebarRowNode(kind: .devicesUnavailable(reason)))
    case .available:
      for candidate in devicePresentation.candidates {
        let displayName = deviceList.displayName(for: candidate)
        if startupEvidenceByConnectKey[candidate.connectKey] == nil,
          let measured = AppStartupPerformance.deviceInformationDisplayed()
        {
          startupEvidenceByConnectKey[candidate.connectKey] = measured
        }
        deviceSectionItems.append(
          SidebarRowNode(
            kind: .device(
              candidate: candidate,
              displayName: displayName,
              startupSeconds: startupEvidenceByConnectKey[candidate.connectKey])))
      }
    }

    let workflowItems: [SidebarRowNode] = [
      .flash, .debug, .uiDump, .trace, .device, .diagnostics,
    ].map { SidebarRowNode(kind: .navigation($0)) }

    let recordItems: [SidebarRowNode] = [
      SidebarRowNode(kind: .navigation(.history), badgeCount: activeJobCount)
    ]

    sections = [
      SidebarSectionNode(
        id: "section.device",
        title: String(localized: "app.navigation.section.device"),
        items: deviceSectionItems),
      SidebarSectionNode(
        id: "section.workflows",
        title: String(localized: "app.navigation.section.workflows"),
        items: workflowItems),
      SidebarSectionNode(
        id: "section.records",
        title: String(localized: "app.navigation.section.records"),
        items: recordItems),
    ]

    isSyncingSelection = true
    outlineView.reloadData()
    for section in sections {
      outlineView.expandItem(section)
    }
    syncSelectionToOutline(shell.selection)
    isSyncingSelection = false
  }

  private func syncSelectionToOutline(_ selection: ShellSelection) {
    for section in sections {
      for item in section.items where item.shellSelection == selection {
        let row = outlineView.row(forItem: item)
        if row >= 0 {
          if outlineView.selectedRow != row {
            outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
          }
          return
        }
      }
    }
  }

  // MARK: - NSOutlineViewDataSource

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    if item == nil { return sections.count }
    if let section = item as? SidebarSectionNode { return section.items.count }
    return 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    if item == nil { return sections[index] }
    if let section = item as? SidebarSectionNode { return section.items[index] }
    preconditionFailure("Unexpected sidebar item")
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    item is SidebarSectionNode
  }

  // MARK: - NSOutlineViewDelegate

  func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
    item is SidebarSectionNode
  }

  func outlineView(_ outlineView: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool {
    false
  }

  func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
    guard let row = item as? SidebarRowNode else { return false }
    return row.shellSelection != nil
  }

  func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
    if item is SidebarSectionNode { return 22 }
    guard let row = item as? SidebarRowNode else { return 28 }
    switch row.kind {
    case .navigation: return 28
    case .device: return 38
    case .devicesUnavailable: return 54
    }
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any)
    -> NSView?
  {
    if let section = item as? SidebarSectionNode {
      let cell = NSTableCellView()
      let label = NSTextField(labelWithString: section.title)
      label.font = .systemFont(ofSize: 11, weight: .semibold)
      label.textColor = .secondaryLabelColor
      label.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(label)
      unsafe cell.textField = label
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
        label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6),
        label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
      return cell
    }

    guard let row = item as? SidebarRowNode else { return nil }
    switch row.kind {
    case .navigation(let navItem):
      return makeNavigationCell(navItem, badgeCount: row.badgeCount)
    case .device(let candidate, let displayName, let startupSeconds):
      return makeDeviceCell(
        candidate: candidate,
        displayName: displayName,
        startupSeconds: startupSeconds)
    case .devicesUnavailable(let reason):
      return makeUnavailableCell(reason: reason)
    }
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isSyncingSelection else { return }
    let rowIndex = outlineView.selectedRow
    guard rowIndex >= 0,
      let row = outlineView.item(atRow: rowIndex) as? SidebarRowNode,
      let target = row.shellSelection
    else { return }
    shell.select(target)
  }

  // MARK: - Cells

  private func makeNavigationCell(_ item: ArkDeckNavigationItem, badgeCount: Int) -> NSView {
    let cell = SidebarAccessibleCellView()
    let icon = NSImageView()
    icon.translatesAutoresizingMaskIntoConstraints = false
    let pointSize: CGFloat = item == .device ? 14 : 13
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .regular)
    icon.image = NSImage(systemSymbolName: item.systemImageName, accessibilityDescription: nil)
    icon.contentTintColor = .controlAccentColor

    let titleLabel = NSTextField(labelWithString: item.localizedTitle)
    titleLabel.font = .systemFont(ofSize: 13, weight: .regular)
    titleLabel.textColor = .labelColor
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    cell.addSubview(icon)
    cell.addSubview(titleLabel)
    unsafe cell.imageView = icon
    unsafe cell.textField = titleLabel

    var constraints: [NSLayoutConstraint] = [
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 18),
      icon.heightAnchor.constraint(equalToConstant: 18),
      titleLabel.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
      titleLabel.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ]

    if badgeCount > 0 {
      let badge = NSTextField(labelWithString: "\(badgeCount)")
      badge.font = .monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
      badge.textColor = .secondaryLabelColor
      badge.alignment = .center
      badge.wantsLayer = true
      badge.layer?.cornerRadius = 7
      badge.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
      badge.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(badge)
      constraints.append(contentsOf: [
        titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -6),
        badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
        badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 18),
        badge.heightAnchor.constraint(equalToConstant: 14),
      ])
    } else {
      constraints.append(
        titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -6))
    }

    NSLayoutConstraint.activate(constraints)
    cell.configureAccessibility(
      identifier: item.accessibilityIdentifier,
      label: item.localizedTitle,
      value: nil)
    return cell
  }

  private func makeDeviceCell(
    candidate: DeviceCandidatePresentation,
    displayName: String,
    startupSeconds: TimeInterval?
  ) -> NSView {
    let cell = SidebarAccessibleCellView()

    let symbolInfo = deviceSymbol(for: candidate)
    let icon = NSImageView()
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
    icon.image = NSImage(systemSymbolName: symbolInfo.symbol, accessibilityDescription: nil)
    icon.contentTintColor = symbolInfo.color

    let titleLabel = NSTextField(labelWithString: displayName)
    titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
    titleLabel.textColor = .labelColor
    titleLabel.lineBreakMode = .byTruncatingMiddle
    titleLabel.maximumNumberOfLines = 1
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    let stateText = deviceStateText(for: candidate)
    let observed = observedSummary(for: candidate)
    let subtitle: String
    if let observed {
      subtitle = "\(stateText) · \(observed)"
    } else if candidate.isAdopted {
      subtitle = "\(stateText) · \(candidate.connectKey)"
    } else {
      subtitle = stateText
    }

    let subtitleLabel = NSTextField(labelWithString: subtitle)
    subtitleLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
    subtitleLabel.textColor = .secondaryLabelColor
    subtitleLabel.lineBreakMode = .byTruncatingTail
    subtitleLabel.maximumNumberOfLines = 1
    subtitleLabel.translatesAutoresizingMaskIntoConstraints = false
    if observed != nil {
      subtitleLabel.setAccessibilityIdentifier("device.row.observed.\(candidate.connectKey)")
    }

    let textStack = NSStackView(views: [titleLabel, subtitleLabel])
    textStack.orientation = .vertical
    textStack.alignment = .leading
    textStack.spacing = 1
    textStack.translatesAutoresizingMaskIntoConstraints = false

    cell.addSubview(icon)
    cell.addSubview(textStack)
    unsafe cell.imageView = icon
    unsafe cell.textField = titleLabel

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
      icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      icon.widthAnchor.constraint(equalToConstant: 18),
      icon.heightAnchor.constraint(equalToConstant: 18),
      textStack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
      textStack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
      textStack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
    ])

    let axLabel = "\(displayName), \(subtitle)"
    let axValue = startupSeconds.map { "startup-seconds:\($0)" } ?? stateText
    cell.configureAccessibility(
      identifier: "device.row.\(candidate.connectKey)",
      label: axLabel,
      value: axValue)
    return cell
  }

  private func makeUnavailableCell(reason: String) -> NSView {
    let cell = NSTableCellView()
    let icon = NSImageView()
    icon.translatesAutoresizingMaskIntoConstraints = false
    icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
    icon.image = NSImage(
      systemSymbolName: "antenna.radiowaves.left.and.right.slash", accessibilityDescription: nil)
    icon.contentTintColor = .secondaryLabelColor

    let titleLabel = NSTextField(labelWithString: String(localized: "app.devices.unavailable"))
    titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
    titleLabel.textColor = .secondaryLabelColor
    titleLabel.translatesAutoresizingMaskIntoConstraints = false

    let reasonLabel = NSTextField(wrappingLabelWithString: reason)
    reasonLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
    reasonLabel.textColor = .tertiaryLabelColor
    reasonLabel.maximumNumberOfLines = 2
    reasonLabel.lineBreakMode = .byTruncatingTail
    reasonLabel.toolTip = reason
    reasonLabel.setAccessibilityIdentifier("app.devices.unavailable.reason")
    reasonLabel.setAccessibilityValue(reason)
    reasonLabel.translatesAutoresizingMaskIntoConstraints = false

    let stack = NSStackView(views: [titleLabel, reasonLabel])
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 2
    stack.translatesAutoresizingMaskIntoConstraints = false

    cell.addSubview(icon)
    cell.addSubview(stack)
    cell.setAccessibilityIdentifier("app.devices.unavailable")

    NSLayoutConstraint.activate([
      icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
      icon.topAnchor.constraint(equalTo: cell.topAnchor, constant: 6),
      icon.widthAnchor.constraint(equalToConstant: 16),
      icon.heightAnchor.constraint(equalToConstant: 16),
      stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 7),
      stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -6),
      stack.topAnchor.constraint(equalTo: cell.topAnchor, constant: 4),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -4),
    ])
    return cell
  }

  // MARK: - Context Menu

  func menuNeedsUpdate(_ menu: NSMenu) {
    menu.removeAllItems()
    contextMenuConnectKey = nil

    let clickedRow = outlineView.clickedRow
    guard clickedRow >= 0,
      let row = outlineView.item(atRow: clickedRow) as? SidebarRowNode,
      case .device(let candidate, _, _) = row.kind
    else { return }

    contextMenuConnectKey = candidate.connectKey

    let renameItem = NSMenuItem(
      title: deviceString("device.action.rename"),
      action: #selector(renameClickedDevice),
      keyEquivalent: "")
    renameItem.target = self
    renameItem.image = NSImage(systemSymbolName: "pencil", accessibilityDescription: nil)
    renameItem.setAccessibilityIdentifier("device.action.rename.\(candidate.connectKey)")
    menu.addItem(renameItem)

    let recheckItem = NSMenuItem(
      title: deviceString("device.action.recheck"),
      action: #selector(recheckClickedDevice),
      keyEquivalent: "")
    recheckItem.target = self
    recheckItem.isEnabled = !shell.models.deviceList.isRefreshing
    recheckItem.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: nil)
    recheckItem.setAccessibilityIdentifier("device.action.recheck.\(candidate.connectKey)")
    menu.addItem(recheckItem)
  }

  @objc private func renameClickedDevice() {
    guard let connectKey = contextMenuConnectKey,
      let candidate = shell.models.deviceList.candidate(forConnectKey: connectKey)
    else { return }
    shell.presentRenameSheet(for: candidate, in: unsafe view.window)
  }

  @objc private func recheckClickedDevice() {
    shell.models.deviceList.refresh()
  }

  // MARK: - Formatting helpers

  private func observedSummary(for candidate: DeviceCandidatePresentation) -> String? {
    let parts = [
      candidate.deviceInformation?.systemVersion ?? candidate.observedFacts?.firmware,
      candidate.deviceInformation?.transport ?? candidate.observedFacts?.transport,
    ].compactMap { $0 }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  private func deviceStateText(for candidate: DeviceCandidatePresentation) -> String {
    if candidate.stateObservationHealth == .stale {
      return deviceString("device.state.needsRecheck")
    }
    switch candidate.state {
    case "Connected":
      return deviceString(
        candidate.isAdopted ? "device.state.ready" : "device.state.authorizedUnadopted")
    case "Unauthorized":
      return deviceString("device.state.needsTrust")
    case "Offline":
      return deviceString("device.state.offline")
    default:
      return candidate.state
    }
  }

  private func deviceSymbol(for candidate: DeviceCandidatePresentation) -> (symbol: String, color: NSColor) {
    if candidate.stateObservationHealth == .stale {
      return ("arrow.clockwise.circle", .systemOrange)
    }
    switch candidate.state {
    case "Connected":
      return (candidate.isAdopted ? "checkmark.circle.fill" : "checkmark.circle", .systemGreen)
    case "Unauthorized":
      return ("exclamationmark.triangle.fill", .systemOrange)
    case "Offline":
      return ("circle.dashed", .secondaryLabelColor)
    default:
      return ("questionmark.circle", .secondaryLabelColor)
    }
  }
}

private final class SidebarSectionNode: NSObject {
  let id: String
  let title: String
  let items: [SidebarRowNode]

  init(id: String, title: String, items: [SidebarRowNode]) {
    self.id = id
    self.title = title
    self.items = items
  }
}

private final class SidebarRowNode: NSObject {
  enum Kind {
    case navigation(ArkDeckNavigationItem)
    case device(
      candidate: DeviceCandidatePresentation,
      displayName: String,
      startupSeconds: TimeInterval?)
    case devicesUnavailable(String)
  }

  let kind: Kind
  let badgeCount: Int

  init(kind: Kind, badgeCount: Int = 0) {
    self.kind = kind
    self.badgeCount = badgeCount
  }

  var shellSelection: ShellSelection? {
    switch kind {
    case .navigation(let item): .navigation(item)
    case .device(let candidate, _, _): .device(connectKey: candidate.connectKey)
    case .devicesUnavailable: nil
    }
  }
}

/// Source-list cell that publishes one crisp accessibility identity and value
/// for UI automation and VoiceOver while keeping full-row hit testing native.
private final class SidebarAccessibleCellView: NSTableCellView {
  private var customIdentifier: String = ""
  private var customLabel: String = ""
  private var customValue: String?

  func configureAccessibility(identifier: String, label: String, value: String?) {
    customIdentifier = identifier
    customLabel = label
    customValue = value
    setAccessibilityElement(true)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier(identifier)
    setAccessibilityLabel(label)
    setAccessibilityValue(value)
  }

  override func accessibilityIdentifier() -> String { customIdentifier }
  override func accessibilityLabel() -> String? { customLabel }
  override func accessibilityValue() -> Any? { customValue }
}
