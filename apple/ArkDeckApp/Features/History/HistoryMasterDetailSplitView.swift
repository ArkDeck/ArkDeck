import AppKit
import SwiftUI

/// Immutable presentation row rendered by the native AppKit `NSTableView` in
/// the History Activity Center.
struct HistoryTableRowItem: Equatable, Identifiable {
  let id: String
  let operationTitle: String
  let operationSymbol: String
  let targetID: String
  let stateTitle: String
  let stateSymbol: String
  let stateTone: StateTone
  let modeTitle: String?
  let timestampText: String
  let tooltip: String

  enum StateTone: Equatable {
    case active
    case succeeded
    case failed
    case attention
    case neutral

    var nsColor: NSColor {
      switch self {
      case .active: .controlAccentColor
      case .succeeded: .systemGreen
      case .failed: .systemRed
      case .attention: .systemOrange
      case .neutral: .secondaryLabelColor
      }
    }
  }
}

/// Column header titles for the native History `NSTableView`.
struct HistoryTableColumnTitles: Equatable {
  let state: String
  let operation: String
  let target: String
  let mode: String
  let time: String
}

/// Edge-to-edge native AppKit Master-Detail `NSSplitViewController` for the
/// History Activity Center.
///
/// Left pane hosts a high-density resizable `NSTableView` (`history.table`)
/// framed by the compact header/search bar above and load-older/read-only footer
/// below. Right pane hosts the selected Job's complete evidence and actions via
/// `NSHostingController`, collapsible with `⌥⌘0`.
struct HistoryMasterDetailSplitView<
  TableHeader: View,
  EmptyOverlay: View,
  TableFooter: View,
  Detail: View
>: NSViewControllerRepresentable {
  let rows: [HistoryTableRowItem]
  let columnTitles: HistoryTableColumnTitles
  @Binding var selectedJobID: String?
  @Binding var scrollToJobID: String?
  let header: TableHeader
  let emptyOverlay: EmptyOverlay
  let footer: TableFooter
  let detail: Detail

  init(
    rows: [HistoryTableRowItem],
    columnTitles: HistoryTableColumnTitles,
    selectedJobID: Binding<String?>,
    scrollToJobID: Binding<String?>,
    @ViewBuilder header: () -> TableHeader,
    @ViewBuilder emptyOverlay: () -> EmptyOverlay,
    @ViewBuilder footer: () -> TableFooter,
    @ViewBuilder detail: () -> Detail
  ) {
    self.rows = rows
    self.columnTitles = columnTitles
    self._selectedJobID = selectedJobID
    self._scrollToJobID = scrollToJobID
    self.header = header()
    self.emptyOverlay = emptyOverlay()
    self.footer = footer()
    self.detail = detail()
  }

  func makeNSViewController(context: Context)
    -> HistoryMasterDetailSplitController<TableHeader, EmptyOverlay, TableFooter, Detail>
  {
    HistoryMasterDetailSplitController(
      columnTitles: columnTitles,
      header: header,
      emptyOverlay: emptyOverlay,
      footer: footer,
      detail: detail,
      onSelectJob: { jobID in
        if selectedJobID != jobID {
          selectedJobID = jobID
        }
      },
      onConsumedScrollRequest: { jobID in
        if scrollToJobID == jobID {
          scrollToJobID = nil
        }
      })
  }

  func updateNSViewController(
    _ controller: HistoryMasterDetailSplitController<TableHeader, EmptyOverlay, TableFooter, Detail>,
    context: Context
  ) {
    controller.update(
      rows: rows,
      selectedJobID: selectedJobID,
      scrollToJobID: scrollToJobID,
      header: header,
      emptyOverlay: emptyOverlay,
      footer: footer,
      detail: detail)
  }
}

final class HistoryMasterDetailSplitController<
  TableHeader: View,
  EmptyOverlay: View,
  TableFooter: View,
  Detail: View
>: NSSplitViewController {
  private let masterController: HistoryJobTableViewController<TableHeader, EmptyOverlay, TableFooter>
  private let detailHostController: NSHostingController<Detail>
  private var masterItem: NSSplitViewItem!
  private var detailItem: NSSplitViewItem!
  private var didApplyInitialSplit = false

  init(
    columnTitles: HistoryTableColumnTitles,
    header: TableHeader,
    emptyOverlay: EmptyOverlay,
    footer: TableFooter,
    detail: Detail,
    onSelectJob: @escaping (String?) -> Void,
    onConsumedScrollRequest: @escaping (String) -> Void
  ) {
    self.masterController = HistoryJobTableViewController(
      columnTitles: columnTitles,
      header: header,
      emptyOverlay: emptyOverlay,
      footer: footer,
      onSelectJob: onSelectJob,
      onConsumedScrollRequest: onConsumedScrollRequest)
    self.detailHostController = NSHostingController(rootView: detail)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.isVertical = true
    splitView.dividerStyle = .thin

    detailHostController.sizingOptions = []

    masterItem = NSSplitViewItem(viewController: masterController)
    masterItem.minimumThickness = 360
    masterItem.holdingPriority = .defaultLow

    detailItem = NSSplitViewItem(viewController: detailHostController)
    detailItem.minimumThickness = 300
    detailItem.maximumThickness = 600
    detailItem.canCollapse = true
    detailItem.holdingPriority = .defaultHigh

    addSplitViewItem(masterItem)
    addSplitViewItem(detailItem)

    if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test-window-frame=") }) {
      splitView.autosaveName = "ArkDeckHistoryMasterDetailSplit"
    }
  }

  override func viewDidAppear() {
    super.viewDidAppear()
    publishInspectorToggle()
  }

  override func viewWillDisappear() {
    super.viewWillDisappear()
    ArkDeckWindowRouter.shared.commandCenter?.clearRightInspector(owner: ObjectIdentifier(self))
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    if !didApplyInitialSplit, !detailItem.isCollapsed, splitView.bounds.width >= 680 {
      didApplyInitialSplit = true
      splitView.setPosition(floor(splitView.bounds.width * 0.56), ofDividerAt: 0)
    }
  }

  func update(
    rows: [HistoryTableRowItem],
    selectedJobID: String?,
    scrollToJobID: String?,
    header: TableHeader,
    emptyOverlay: EmptyOverlay,
    footer: TableFooter,
    detail: Detail
  ) {
    masterController.update(
      rows: rows,
      selectedJobID: selectedJobID,
      scrollToJobID: scrollToJobID,
      header: header,
      emptyOverlay: emptyOverlay,
      footer: footer)
    detailHostController.rootView = detail
  }

  private func publishInspectorToggle() {
    ArkDeckWindowRouter.shared.commandCenter?.setRightInspector(
      available: true,
      visible: !(detailItem?.isCollapsed ?? false),
      owner: ObjectIdentifier(self),
      toggle: { [weak self] in
        guard let self, let detailItem = self.detailItem else { return }
        detailItem.animator().isCollapsed.toggle()
        self.publishInspectorToggle()
      })
  }
}

private enum HistoryTableColumnID {
  static let state = NSUserInterfaceItemIdentifier("history.col.state")
  static let operation = NSUserInterfaceItemIdentifier("history.col.operation")
  static let target = NSUserInterfaceItemIdentifier("history.col.target")
  static let mode = NSUserInterfaceItemIdentifier("history.col.mode")
  static let time = NSUserInterfaceItemIdentifier("history.col.time")
}

/// Master pane containing the compact filter/search header, native AppKit
/// `NSTableView` (`history.table`) with resizable columns, empty overlay, and
/// load-older / read-only footer.
private final class HistoryJobTableViewController<
  TableHeader: View,
  EmptyOverlay: View,
  TableFooter: View
>: NSViewController, NSTableViewDataSource, NSTableViewDelegate {

  private let columnTitles: HistoryTableColumnTitles
  private let headerHost: NSHostingController<TableHeader>
  private let emptyHost: NSHostingController<EmptyOverlay>
  private let footerHost: NSHostingController<TableFooter>
  private let onSelectJob: (String?) -> Void
  private let onConsumedScrollRequest: (String) -> Void

  private let headerSeparator = NSBox()
  private let footerSeparator = NSBox()
  private let scrollView = NSScrollView()
  private let tableView = NSTableView()

  private var rows: [HistoryTableRowItem] = []
  private var isSyncingSelection = false
  private var lastHandledScrollJobID: String?

  init(
    columnTitles: HistoryTableColumnTitles,
    header: TableHeader,
    emptyOverlay: EmptyOverlay,
    footer: TableFooter,
    onSelectJob: @escaping (String?) -> Void,
    onConsumedScrollRequest: @escaping (String) -> Void
  ) {
    self.columnTitles = columnTitles
    self.headerHost = NSHostingController(rootView: header)
    self.emptyHost = NSHostingController(rootView: emptyOverlay)
    self.footerHost = NSHostingController(rootView: footer)
    self.onSelectJob = onSelectJob
    self.onConsumedScrollRequest = onConsumedScrollRequest
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

    headerHost.sizingOptions = [.intrinsicContentSize]
    addChild(headerHost)
    let headerView = headerHost.view
    headerView.translatesAutoresizingMaskIntoConstraints = false
    headerView.setContentHuggingPriority(.required, for: .vertical)
    headerView.setContentCompressionResistancePriority(.required, for: .vertical)

    headerSeparator.translatesAutoresizingMaskIntoConstraints = false
    headerSeparator.boxType = .separator

    configureTableView()

    emptyHost.sizingOptions = []
    addChild(emptyHost)
    let emptyView = emptyHost.view
    emptyView.translatesAutoresizingMaskIntoConstraints = false
    emptyView.isHidden = true

    footerSeparator.translatesAutoresizingMaskIntoConstraints = false
    footerSeparator.boxType = .separator

    footerHost.sizingOptions = [.intrinsicContentSize]
    addChild(footerHost)
    let footerView = footerHost.view
    footerView.translatesAutoresizingMaskIntoConstraints = false
    footerView.setContentHuggingPriority(.required, for: .vertical)
    footerView.setContentCompressionResistancePriority(.required, for: .vertical)

    root.addSubview(headerView)
    root.addSubview(headerSeparator)
    root.addSubview(scrollView)
    root.addSubview(emptyView)
    root.addSubview(footerSeparator)
    root.addSubview(footerView)

    NSLayoutConstraint.activate([
      headerView.topAnchor.constraint(equalTo: root.topAnchor),
      headerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),

      headerSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      headerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      headerSeparator.heightAnchor.constraint(equalToConstant: 1),

      scrollView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: footerSeparator.topAnchor),

      emptyView.topAnchor.constraint(equalTo: scrollView.topAnchor),
      emptyView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor),
      emptyView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor),
      emptyView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor),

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

  private func configureTableView() {
    tableView.style = .plain
    tableView.rowHeight = 28
    tableView.intercellSpacing = NSSize(width: 8, height: 1)
    tableView.usesAlternatingRowBackgroundColors = true
    tableView.allowsColumnResizing = true
    tableView.allowsColumnReordering = true
    tableView.allowsMultipleSelection = false
    tableView.allowsEmptySelection = false
    tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    tableView.gridStyleMask = []
    tableView.dataSource = self
    tableView.delegate = self
    tableView.setAccessibilityIdentifier("history.table")

    let columns: [(NSUserInterfaceItemIdentifier, String, CGFloat, CGFloat, CGFloat)] = [
      (HistoryTableColumnID.state, columnTitles.state, 108, 86, 170),
      (HistoryTableColumnID.operation, columnTitles.operation, 180, 120, 360),
      (HistoryTableColumnID.target, columnTitles.target, 118, 80, 220),
      (HistoryTableColumnID.mode, columnTitles.mode, 84, 64, 150),
      (HistoryTableColumnID.time, columnTitles.time, 126, 90, 200),
    ]
    for (identifier, title, width, minWidth, maxWidth) in columns {
      let col = NSTableColumn(identifier: identifier)
      col.title = title
      col.width = width
      col.minWidth = minWidth
      col.maxWidth = maxWidth
      col.resizingMask = [.userResizingMask, .autoresizingMask]
      tableView.addTableColumn(col)
    }

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.setAccessibilityIdentifier("history.viewport")
    scrollView.documentView = tableView
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = true
    scrollView.backgroundColor = .controlBackgroundColor
  }

  func update(
    rows: [HistoryTableRowItem],
    selectedJobID: String?,
    scrollToJobID: String?,
    header: TableHeader,
    emptyOverlay: EmptyOverlay,
    footer: TableFooter
  ) {
    headerHost.rootView = header
    emptyHost.rootView = emptyOverlay
    footerHost.rootView = footer

    let rowsChanged = rows != self.rows
    self.rows = rows

    let isEmpty = rows.isEmpty
    emptyHost.view.isHidden = !isEmpty
    scrollView.isHidden = isEmpty

    isSyncingSelection = true
    defer { isSyncingSelection = false }

    if rowsChanged {
      tableView.reloadData()
    }

    if let selectedJobID, let rowIndex = rows.firstIndex(where: { $0.id == selectedJobID }) {
      if tableView.selectedRow != rowIndex {
        tableView.selectRowIndexes(IndexSet(integer: rowIndex), byExtendingSelection: false)
      }
    } else if !isEmpty {
      tableView.deselectAll(nil)
    }

    if let scrollToJobID,
      scrollToJobID != lastHandledScrollJobID,
      let rowIndex = rows.firstIndex(where: { $0.id == scrollToJobID })
    {
      lastHandledScrollJobID = scrollToJobID
      tableView.selectRowIndexes(IndexSet(integer: rowIndex), byExtendingSelection: false)
      centerRow(rowIndex)
      let consumed = scrollToJobID
      Task { @MainActor [weak self] in
        self?.onConsumedScrollRequest(consumed)
      }
    } else if scrollToJobID == nil {
      lastHandledScrollJobID = nil
    }
  }

  private func centerRow(_ row: Int) {
    guard row >= 0, row < tableView.numberOfRows else { return }
    tableView.scrollRowToVisible(row)
    tableView.layoutSubtreeIfNeeded()
    let clipView = scrollView.contentView
    let clipHeight = clipView.bounds.height
    guard clipHeight > 0 else { return }
    let rowRect = tableView.rect(ofRow: row)
    let maxY = max(0, tableView.bounds.height - clipHeight)
    let targetY = min(maxY, max(0, rowRect.midY - clipHeight / 2))
    clipView.setBoundsOrigin(NSPoint(x: clipView.bounds.origin.x, y: targetY))
    scrollView.reflectScrolledClipView(clipView)
  }

  // MARK: - NSTableViewDataSource

  func numberOfRows(in tableView: NSTableView) -> Int {
    rows.count
  }

  // MARK: - NSTableViewDelegate

  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let columnID = tableColumn?.identifier, row >= 0, row < rows.count else { return nil }
    let item = rows[row]
    let cell = (tableView.makeView(withIdentifier: columnID, owner: self) as? HistoryTableCellView)
      ?? HistoryTableCellView(identifier: columnID)

    switch columnID {
    case HistoryTableColumnID.state:
      cell.configureState(
        symbol: item.stateSymbol,
        title: item.stateTitle,
        tint: item.stateTone.nsColor,
        accessibilityID: "history.row.state.\(item.id)",
        tooltip: item.tooltip)
    case HistoryTableColumnID.operation:
      cell.configureOperation(
        symbol: item.operationSymbol,
        title: item.operationTitle,
        tooltip: item.tooltip)
    case HistoryTableColumnID.target:
      cell.configureMonospaced(
        text: item.targetID,
        alignment: .left,
        color: .secondaryLabelColor,
        tooltip: item.tooltip)
    case HistoryTableColumnID.mode:
      cell.configureMonospaced(
        text: item.modeTitle ?? "—",
        alignment: .left,
        color: .secondaryLabelColor,
        tooltip: item.tooltip)
    case HistoryTableColumnID.time:
      cell.configureMonospaced(
        text: item.timestampText,
        alignment: .right,
        color: .secondaryLabelColor,
        tooltip: item.tooltip)
    default:
      break
    }
    return cell
  }

  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !isSyncingSelection else { return }
    let row = tableView.selectedRow
    guard row >= 0, row < rows.count else {
      onSelectJob(nil)
      return
    }
    onSelectJob(rows[row].id)
  }
}

private final class HistoryTableCellView: NSTableCellView {
  private let iconView = NSImageView()
  private let label = NSTextField(labelWithString: "")
  private var iconWidthConstraint: NSLayoutConstraint?

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    iconView.setAccessibilityElement(false)

    label.translatesAutoresizingMaskIntoConstraints = false
    label.lineBreakMode = .byTruncatingTail
    label.maximumNumberOfLines = 1

    addSubview(iconView)
    addSubview(label)

    let iconW = iconView.widthAnchor.constraint(equalToConstant: 14)
    iconWidthConstraint = iconW

    NSLayoutConstraint.activate([
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconW,
      iconView.heightAnchor.constraint(equalToConstant: 14),

      label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 5),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
      label.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  required init?(coder: NSCoder) { nil }

  func configureState(
    symbol: String,
    title: String,
    tint: NSColor,
    accessibilityID: String,
    tooltip: String
  ) {
    iconView.isHidden = false
    iconWidthConstraint?.constant = 14
    iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    iconView.contentTintColor = tint

    label.font = .systemFont(ofSize: 11.5, weight: .medium)
    label.textColor = tint
    label.alignment = .left
    label.stringValue = title
    label.setAccessibilityIdentifier(accessibilityID)
    self.toolTip = tooltip
  }

  func configureOperation(symbol: String, title: String, tooltip: String) {
    iconView.isHidden = false
    iconWidthConstraint?.constant = 14
    iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
    iconView.contentTintColor = .secondaryLabelColor

    label.font = .systemFont(ofSize: 12, weight: .medium)
    label.textColor = .labelColor
    label.alignment = .left
    label.stringValue = title
    label.setAccessibilityIdentifier("")
    self.toolTip = tooltip
  }

  func configureMonospaced(
    text: String,
    alignment: NSTextAlignment,
    color: NSColor,
    tooltip: String
  ) {
    iconView.isHidden = true
    iconWidthConstraint?.constant = 0

    label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    label.textColor = color
    label.alignment = alignment
    label.stringValue = text
    label.setAccessibilityIdentifier("")
    self.toolTip = tooltip
  }
}
