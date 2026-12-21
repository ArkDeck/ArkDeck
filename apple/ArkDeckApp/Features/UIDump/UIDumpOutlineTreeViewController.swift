import AppKit
import ArkDeckClientKit

/// Center column of the UI Dump workbench: native AppKit `NSOutlineView` +
/// `NSScrollView` + `NSSearchField` with Option-click recursive expansion,
/// full keyboard navigation, and deterministic single-pass two-axis reveal.
final class UIDumpOutlineTreeViewController: NSViewController,
  NSOutlineViewDataSource,
  NSOutlineViewDelegate,
  NSSearchFieldDelegate
{
  private let model: UIDumpWorkspaceViewModel
  private var observations: [MainActorObservation] = []

  // Header
  private let headerView = NSView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let countLabel = NSTextField(labelWithString: "")
  private let headerSeparator = NSBox()

  // Search bar
  private let searchBarView = NSView()
  private let searchField = NSSearchField()
  private let matchCountLabel = NSTextField(labelWithString: "")
  private let previousMatchButton = NSButton()
  private let nextMatchButton = NSButton()
  private let searchSeparator = NSBox()

  // Tree
  private let scrollView = NSScrollView()
  private let outlineView = UIDumpOutlineView()
  private let emptyMatchesLabel = NSTextField(labelWithString: "")

  // Cached outline structure (reference identity required by NSOutlineView)
  private var cachedCaptureJobID: String?
  private var cachedRootIdentity = ""
  private var cachedSearchQuery = ""
  private var itemsByIdentity: [String: UIDumpOutlineItem] = [:]
  private var rootItems: [UIDumpOutlineItem] = []
  private var childrenByParent: [String: [UIDumpOutlineItem]] = [:]
  private var lastRevealGeneration = -1
  private var isSyncingFromModel = false
  private var lastClipSize: CGSize = .zero
  private var lastSyncedExpanded: Set<String> = []
  private var lastSyncedHasQuery = false

  init(model: UIDumpWorkspaceViewModel) {
    self.model = model
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    for observation in observations {
      observation.cancel()
    }
    NotificationCenter.default.removeObserver(self)
  }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false
    root.wantsLayer = true

    configureHeader()
    configureSearchBar()
    configureOutlineView()
    configureEmptyMatchesLabel()

    root.addSubview(headerView)
    root.addSubview(headerSeparator)
    root.addSubview(searchBarView)
    root.addSubview(searchSeparator)
    root.addSubview(scrollView)
    root.addSubview(emptyMatchesLabel)

    NSLayoutConstraint.activate([
      headerView.topAnchor.constraint(equalTo: root.topAnchor),
      headerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      headerView.heightAnchor.constraint(equalToConstant: 28),

      headerSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      headerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      headerSeparator.heightAnchor.constraint(equalToConstant: 1),

      searchBarView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
      searchBarView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      searchBarView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      searchBarView.heightAnchor.constraint(equalToConstant: 32),

      searchSeparator.topAnchor.constraint(equalTo: searchBarView.bottomAnchor),
      searchSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      searchSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      searchSeparator.heightAnchor.constraint(equalToConstant: 1),

      scrollView.topAnchor.constraint(equalTo: searchSeparator.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),

      emptyMatchesLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
      emptyMatchesLabel.topAnchor.constraint(equalTo: scrollView.topAnchor, constant: 24),
      emptyMatchesLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scrollView.leadingAnchor, constant: 16),
      emptyMatchesLabel.trailingAnchor.constraint(lessThanOrEqualTo: scrollView.trailingAnchor, constant: -16),
    ])

    self.view = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    scrollView.contentView.postsFrameChangedNotifications = true
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(clipViewFrameDidChange(_:)),
      name: NSView.frameDidChangeNotification,
      object: scrollView.contentView)
    installObservers()
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    updateColumnWidth()
  }

  func focusSearchField() {
    unsafe view.window?.makeFirstResponder(searchField)
  }

  // MARK: - Setup

  private func configureHeader() {
    headerView.translatesAutoresizingMaskIntoConstraints = false
    headerView.wantsLayer = true
    headerView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
    titleLabel.textColor = .labelColor
    titleLabel.stringValue = viewerText("viewer.pane.tree")
    titleLabel.setAccessibilityIdentifier("viewer.pane.tree")

    countLabel.translatesAutoresizingMaskIntoConstraints = false
    countLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    countLabel.textColor = .secondaryLabelColor
    countLabel.alignment = .right

    headerView.addSubview(titleLabel)
    headerView.addSubview(countLabel)

    headerSeparator.translatesAutoresizingMaskIntoConstraints = false
    headerSeparator.boxType = .separator

    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
      titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      countLabel.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -10),
      countLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
      countLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 8),
    ])
  }

  private func configureSearchBar() {
    searchBarView.translatesAutoresizingMaskIntoConstraints = false
    searchBarView.wantsLayer = true
    searchBarView.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor

    searchField.translatesAutoresizingMaskIntoConstraints = false
    searchField.controlSize = .small
    searchField.font = .systemFont(ofSize: 11.5)
    searchField.placeholderString = viewerText("viewer.toolbar.search")
    searchField.sendsSearchStringImmediately = true
    searchField.sendsWholeSearchString = false
    searchField.delegate = self
    searchField.target = self
    searchField.action = #selector(searchFieldAction(_:))
    searchField.setAccessibilityIdentifier("viewer.search")
    searchField.setAccessibilityLabel(viewerText("viewer.toolbar.search"))

    matchCountLabel.translatesAutoresizingMaskIntoConstraints = false
    matchCountLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    matchCountLabel.textColor = .secondaryLabelColor
    matchCountLabel.alignment = .center
    matchCountLabel.isHidden = true
    matchCountLabel.setContentHuggingPriority(.required, for: .horizontal)
    matchCountLabel.setAccessibilityIdentifier("viewer.search.matchCount")
    matchCountLabel.setAccessibilityLabel(viewerText("viewer.search.matchCount"))

    configureMatchButton(
      previousMatchButton,
      symbol: "chevron.up",
      label: viewerText("viewer.search.previous"),
      identifier: "viewer.search.previous",
      action: #selector(selectPreviousMatch(_:)))
    configureMatchButton(
      nextMatchButton,
      symbol: "chevron.down",
      label: viewerText("viewer.search.next"),
      identifier: "viewer.search.next",
      action: #selector(selectNextMatch(_:)))

    let stack = NSStackView(views: [
      searchField, matchCountLabel, previousMatchButton, nextMatchButton,
    ])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 4

    searchBarView.addSubview(stack)
    searchSeparator.translatesAutoresizingMaskIntoConstraints = false
    searchSeparator.boxType = .separator

    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: searchBarView.leadingAnchor, constant: 8),
      stack.trailingAnchor.constraint(equalTo: searchBarView.trailingAnchor, constant: -8),
      stack.centerYAnchor.constraint(equalTo: searchBarView.centerYAnchor),
      matchCountLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 36),
    ])
  }

  private func configureMatchButton(
    _ button: NSButton,
    symbol: String,
    label: String,
    identifier: String,
    action: Selector
  ) {
    button.translatesAutoresizingMaskIntoConstraints = false
    button.bezelStyle = .inline
    button.isBordered = false
    button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    button.imagePosition = .imageOnly
    button.controlSize = .small
    button.target = self
    button.action = action
    button.toolTip = label
    button.isHidden = true
    button.setAccessibilityLabel(label)
    button.setAccessibilityIdentifier(identifier)
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: 22),
      button.heightAnchor.constraint(equalToConstant: 22),
    ])
  }

  private func configureOutlineView() {
    let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("UIDumpTreeColumn"))
    column.resizingMask = []
    column.minWidth = 220
    column.width = 320
    outlineView.addTableColumn(column)
    unsafe outlineView.outlineTableColumn = column
    outlineView.headerView = nil
    outlineView.rowHeight = 26
    outlineView.intercellSpacing = NSSize(width: 0, height: 1)
    outlineView.indentationPerLevel = 14
    outlineView.indentationMarkerFollowsCell = true
    outlineView.allowsMultipleSelection = false
    // An inspected node can be hidden by a collapsed ancestor.
    outlineView.allowsEmptySelection = true
    outlineView.autoresizesOutlineColumn = false
    outlineView.columnAutoresizingStyle = .noColumnAutoresizing
    outlineView.style = .plain
    outlineView.usesAlternatingRowBackgroundColors = false
    outlineView.backgroundColor = .controlBackgroundColor
    outlineView.dataSource = self
    outlineView.delegate = self
    outlineView.onMoveSelection = { [weak self] delta in
      self?.model.moveSelection(by: delta)
    }
    outlineView.onCollapseOrParent = { [weak self] in
      self?.model.collapseOrSelectParent()
    }
    outlineView.onExpandOrFirstChild = { [weak self] in
      self?.model.expandOrSelectFirstChild()
    }
    outlineView.onMoveToEdge = { [weak self] first in
      self?.model.moveSelectionToEdge(first: first)
    }
    outlineView.setAccessibilityLabel(viewerText("viewer.tree.label"))

    scrollView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.contentView = UIDumpOutlineClipView()
    scrollView.documentView = outlineView
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = true
    scrollView.backgroundColor = .controlBackgroundColor
    scrollView.automaticallyAdjustsContentInsets = false
    scrollView.setAccessibilityIdentifier("viewer.tree.scroll")
    scrollView.setAccessibilityLabel(viewerText("viewer.tree.label"))
  }

  private func configureEmptyMatchesLabel() {
    emptyMatchesLabel.translatesAutoresizingMaskIntoConstraints = false
    emptyMatchesLabel.stringValue = viewerText("viewer.tree.noMatches")
    emptyMatchesLabel.font = .systemFont(ofSize: 12)
    emptyMatchesLabel.textColor = .secondaryLabelColor
    emptyMatchesLabel.alignment = .center
    emptyMatchesLabel.isHidden = true
  }

  // MARK: - Observation & Sync

  private func installObservers() {
    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      self.syncFromModel()
    })
  }

  private func syncFromModel() {
    guard !isSyncingFromModel else { return }
    isSyncingFromModel = true
    defer { isSyncingFromModel = false }

    let capture = model.capture
    let rootID = model.selectedRootIdentity
    let query = model.searchQuery
    let visibleNodes = model.visibleNodes
    let expanded = model.expandedNodeIdentities
    let selectedID = model.selectedNodeIdentity
    let revealGen = model.selectionRevealGeneration
    let hasQuery = model.hasSearchQuery

    // Update header & search UI
    if let capture {
      countLabel.stringValue = "\(visibleNodes.count) / \(capture.nodes.count)"
    } else {
      countLabel.stringValue = ""
    }

    if searchField.stringValue != query {
      searchField.stringValue = query
    }
    matchCountLabel.isHidden = !hasQuery
    previousMatchButton.isHidden = !hasQuery
    nextMatchButton.isHidden = !hasQuery
    if hasQuery {
      let summary = model.searchMatchSummary
      matchCountLabel.stringValue = summary
      matchCountLabel.setAccessibilityValue(summary)
      let canNav = model.canNavigateSearchMatches
      previousMatchButton.isEnabled = canNav
      nextMatchButton.isEnabled = canNav
    }

    let captureChanged = capture?.identity.jobID != cachedCaptureJobID
      || rootID != cachedRootIdentity
    let queryChanged = query != cachedSearchQuery

    if captureChanged || queryChanged {
      cachedCaptureJobID = capture?.identity.jobID
      cachedRootIdentity = rootID
      cachedSearchQuery = query
      rebuildItemGraph(capture: capture, rootIdentity: rootID, visibleNodes: visibleNodes, hasQuery: hasQuery)
      outlineView.reloadData()
    }

    emptyMatchesLabel.isHidden = !(capture != nil && visibleNodes.isEmpty)

    // Only walk expansion state and recompute column widths when the tree,
    // query, or expanded set actually changed (skip on pure selection moves).
    let expansionChanged = captureChanged || queryChanged || expanded != lastSyncedExpanded || hasQuery != lastSyncedHasQuery
    if expansionChanged {
      lastSyncedExpanded = expanded
      lastSyncedHasQuery = hasQuery
      syncExpandedState(expanded: expanded, forceExpandAllForQuery: hasQuery)
      updateColumnWidth()
    }

    // Synchronize selection & deterministic two-axis reveal
    if let selectedID, let item = itemsByIdentity[selectedID] {
      let row = outlineView.row(forItem: item)
      if row >= 0 {
        if outlineView.selectedRow != row {
          outlineView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        refreshVisibleCellSelectionStates(selectedIdentity: selectedID)
        if revealGen != lastRevealGeneration {
          lastRevealGeneration = revealGen
          revealRowCentered(row: row, item: item)
        }
      } else {
        outlineView.deselectAll(nil)
        refreshVisibleCellSelectionStates(selectedIdentity: selectedID)
      }
    } else {
      outlineView.deselectAll(nil)
      refreshVisibleCellSelectionStates(selectedIdentity: nil)
    }
  }

  private func rebuildItemGraph(
    capture: ViewerCapture?,
    rootIdentity: String,
    visibleNodes: [ViewerNode],
    hasQuery: Bool
  ) {
    if capture == nil {
      itemsByIdentity.removeAll()
      rootItems.removeAll()
      childrenByParent.removeAll()
      return
    }
    guard let capture else { return }

    // Preserve item object identity within the same capture so NSOutlineView stays stable.
    var nextItems: [String: UIDumpOutlineItem] = [:]
    nextItems.reserveCapacity(capture.nodes.count)
    for node in capture.nodes {
      if let existing = itemsByIdentity[node.identity] {
        existing.node = node
        nextItems[node.identity] = existing
      } else {
        nextItems[node.identity] = UIDumpOutlineItem(node: node)
      }
    }
    itemsByIdentity = nextItems
    childrenByParent.removeAll()
    rootItems.removeAll()

    if hasQuery {
      let visibleSet = Set(visibleNodes.map(\.identity))
      for node in visibleNodes {
        guard let item = itemsByIdentity[node.identity] else { continue }
        let filteredKids = node.children.compactMap { childID -> UIDumpOutlineItem? in
          guard visibleSet.contains(childID) else { return nil }
          return itemsByIdentity[childID]
        }
        childrenByParent[node.identity] = filteredKids
        if let parentID = node.parentIdentity, visibleSet.contains(parentID) {
          continue
        }
        rootItems.append(item)
      }
    } else {
      if let rootNode = capture.node(identity: rootIdentity),
        let rootItem = itemsByIdentity[rootNode.identity]
      {
        rootItems = [rootItem]
      } else {
        rootItems = capture.roots.compactMap { itemsByIdentity[$0] }
      }
      for node in capture.nodes {
        childrenByParent[node.identity] = node.children.compactMap { itemsByIdentity[$0] }
      }
    }
  }

  private func syncExpandedState(expanded: Set<String>, forceExpandAllForQuery: Bool) {
    func walk(_ items: [UIDumpOutlineItem]) {
      for item in items {
        let kids = childrenByParent[item.identity] ?? []
        guard !kids.isEmpty else { continue }
        let shouldExpand = forceExpandAllForQuery || expanded.contains(item.identity)
        let currentlyExpanded = outlineView.isItemExpanded(item)
        if shouldExpand && !currentlyExpanded {
          outlineView.expandItem(item, expandChildren: false)
        } else if !shouldExpand && currentlyExpanded {
          outlineView.collapseItem(item, collapseChildren: false)
        }
        if shouldExpand {
          walk(kids)
        }
      }
    }
    walk(rootItems)
  }

  private func refreshVisibleCellSelectionStates(selectedIdentity: String?) {
    let rowCount = outlineView.numberOfRows
    guard rowCount > 0 else { return }
    let visibleRows = outlineView.rows(in: outlineView.visibleRect)
    let lower = max(0, visibleRows.location)
    let upper = min(rowCount, visibleRows.location + visibleRows.length)
    for row in lower..<upper {
      guard let item = outlineView.item(atRow: row) as? UIDumpOutlineItem else { continue }
      let isSelected = item.identity == selectedIdentity
      if let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: false) as? UIDumpOutlineCellView {
        cell.updateSelection(isSelected: isSelected)
      }
      if let rowView = outlineView.rowView(atRow: row, makeIfNecessary: false) as? UIDumpOutlineRowView {
        rowView.configure(
          nodeIdentity: item.identity,
          isExpanded: outlineView.isItemExpanded(item))
      }
    }
  }

  @objc private func clipViewFrameDidChange(_ notification: Notification) {
    let clipSize = scrollView.contentView.bounds.size
    guard clipSize != lastClipSize else { return }
    lastClipSize = clipSize
    updateColumnWidth()
  }

  private func updateColumnWidth() {
    let clipSize = scrollView.contentView.bounds.size
    guard clipSize.width > 0, clipSize.height > 0 else { return }

    var widest: CGFloat = clipSize.width
    let rowCount = outlineView.numberOfRows
    if rowCount <= 128 {
      for row in 0..<rowCount {
        guard let item = outlineView.item(atRow: row) as? UIDumpOutlineItem else { continue }
        let level = outlineView.level(forRow: row)
        let rowWidth = estimatedRowWidth(for: item.node, level: level)
        if rowWidth > widest { widest = rowWidth }
      }
    } else {
      // O(N) fast character-score prefilter + exact CoreText measurement on only
      // the top-24 widest candidate rows (eliminates 60,000 main-thread layouts).
      var topCandidates: [(score: Int, row: Int, level: Int, item: UIDumpOutlineItem)] = []
      topCandidates.reserveCapacity(25)
      let indentChars = max(1, Int(outlineView.indentationPerLevel / 7))
      for row in 0..<rowCount {
        guard let item = outlineView.item(atRow: row) as? UIDumpOutlineItem else { continue }
        let level = outlineView.level(forRow: row)
        let n = item.node
        let score = level * indentChars + n.type.count + (n.text?.count ?? 0) + (n.deviceID?.count ?? 0)
        if topCandidates.count < 24 || score > topCandidates.last!.score {
          topCandidates.append((score, row, level, item))
          topCandidates.sort { $0.score > $1.score }
          if topCandidates.count > 24 { topCandidates.removeLast() }
        }
      }
      for candidate in topCandidates {
        let rowWidth = estimatedRowWidth(for: candidate.item.node, level: candidate.level)
        if rowWidth > widest { widest = rowWidth }
      }
    }
    if let column = unsafe outlineView.outlineTableColumn, abs(column.width - widest) > 1 {
      column.width = widest
    }
  }

  private func estimatedRowWidth(for node: ViewerNode, level: Int) -> CGFloat {
    let indent = CGFloat(level) * outlineView.indentationPerLevel + 34
    var textWidth: CGFloat = 24 // icon + spacing
    textWidth += (node.type as NSString).size(withAttributes: [.font: UIDumpOutlineCellView.typeFont]).width
    if let text = node.text, !text.isEmpty {
      textWidth += 6 + (text as NSString).size(withAttributes: [.font: UIDumpOutlineCellView.textFont]).width
    }
    if let deviceID = node.deviceID {
      textWidth += 6 + ("#\(deviceID)" as NSString).size(withAttributes: [.font: UIDumpOutlineCellView.idFont]).width
    }
    return ceil(indent + textWidth + 24)
  }

  /// Deterministically expands ancestors, ensures layout, and centers the row
  /// in both the vertical and horizontal scroll axes in a single pass.
  private func revealRowCentered(row: Int, item: UIDumpOutlineItem) {
    guard row >= 0, row < outlineView.numberOfRows else { return }
    outlineView.scrollRowToVisible(row)
    outlineView.layoutSubtreeIfNeeded()

    let clipView = scrollView.contentView
    let clipSize = clipView.bounds.size
    guard clipSize.width > 0, clipSize.height > 0 else { return }

    let rowRect = outlineView.rect(ofRow: row)
    let cellRect = outlineView.frameOfCell(atColumn: 0, row: row)
    let level = outlineView.level(forRow: row)
    let naturalWidth = estimatedRowWidth(for: item.node, level: level)
    let rowMidX: CGFloat
    if naturalWidth <= clipSize.width {
      rowMidX = clipSize.width / 2
    } else {
      let labelSpan = max(80, naturalWidth - cellRect.minX)
      rowMidX = cellRect.minX + min(labelSpan, clipSize.width) / 2
    }

    let targetX = max(0, rowMidX - clipSize.width / 2)
    let targetY = max(0, rowRect.midY - clipSize.height / 2)

    clipView.setBoundsOrigin(NSPoint(x: targetX, y: targetY))
    scrollView.reflectScrolledClipView(clipView)
  }

  // MARK: - Search Actions

  @objc private func searchFieldAction(_ sender: NSSearchField) {
    let next = sender.stringValue
    if next != model.searchQuery {
      model.setSearchQuery(next)
    }
  }

  func controlTextDidChange(_ obj: Notification) {
    guard let field = obj.object as? NSSearchField, field === searchField else { return }
    let next = field.stringValue
    if next != model.searchQuery {
      model.setSearchQuery(next)
    }
  }

  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
      if !model.searchQuery.isEmpty {
        searchField.stringValue = ""
        model.setSearchQuery("")
      }
      unsafe view.window?.makeFirstResponder(outlineView)
      return true
    }
    if commandSelector == #selector(NSResponder.insertNewline(_:)) {
      if model.canNavigateSearchMatches {
        if NSEvent.modifierFlags.contains(.shift) {
          model.selectPreviousSearchMatch()
        } else {
          model.selectNextSearchMatch()
        }
        return true
      }
    }
    return false
  }

  @objc private func selectPreviousMatch(_ sender: Any?) {
    model.selectPreviousSearchMatch()
  }

  @objc private func selectNextMatch(_ sender: Any?) {
    model.selectNextSearchMatch()
  }

  // MARK: - NSOutlineViewDataSource

  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    guard let outlineItem = item as? UIDumpOutlineItem else {
      return rootItems.count
    }
    return childrenByParent[outlineItem.identity]?.count ?? 0
  }

  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    guard let outlineItem = item as? UIDumpOutlineItem else {
      return rootItems[index]
    }
    return childrenByParent[outlineItem.identity]![index]
  }

  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    guard let outlineItem = item as? UIDumpOutlineItem else { return false }
    return !(childrenByParent[outlineItem.identity]?.isEmpty ?? true)
  }

  // MARK: - NSOutlineViewDelegate

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
    guard let outlineItem = item as? UIDumpOutlineItem else { return nil }
    let rowView = UIDumpOutlineRowView()
    rowView.configure(
      nodeIdentity: outlineItem.identity,
      isExpanded: outlineView.isItemExpanded(outlineItem))
    return rowView
  }

  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
    guard let outlineItem = item as? UIDumpOutlineItem else { return nil }
    let identifier = NSUserInterfaceItemIdentifier("UIDumpOutlineCell")
    let cell = (outlineView.makeView(withIdentifier: identifier, owner: self) as? UIDumpOutlineCellView)
      ?? UIDumpOutlineCellView(identifier: identifier)
    let isSelected = outlineItem.identity == model.selectedNodeIdentity
    cell.configure(
      node: outlineItem.node,
      isSelected: isSelected,
      onSelect: { [weak self] in
        guard let self else { return }
        unsafe self.view.window?.makeFirstResponder(self.outlineView)
        self.model.select(outlineItem.identity)
      })
    return cell
  }

  func outlineView(_ outlineView: NSOutlineView, didAdd rowView: NSTableRowView, forRow row: Int) {
    guard let outlineItem = outlineView.item(atRow: row) as? UIDumpOutlineItem,
      let customRow = rowView as? UIDumpOutlineRowView
    else { return }
    customRow.configure(
      nodeIdentity: outlineItem.identity,
      isExpanded: outlineView.isItemExpanded(outlineItem))
  }

  func outlineViewSelectionDidChange(_ notification: Notification) {
    guard !isSyncingFromModel else { return }
    let row = outlineView.selectedRow
    guard row >= 0, let item = outlineView.item(atRow: row) as? UIDumpOutlineItem else { return }
    if model.selectedNodeIdentity != item.identity {
      model.select(item.identity)
    }
    refreshVisibleCellSelectionStates(selectedIdentity: item.identity)
  }

  func outlineViewItemDidExpand(_ notification: Notification) {
    guard !isSyncingFromModel,
      let item = notification.userInfo?["NSObject"] as? UIDumpOutlineItem
    else { return }
    let recursive = NSEvent.modifierFlags.contains(.option)
    isSyncingFromModel = true
    model.setNodeExpanded(item.identity, expanded: true, recursive: recursive)
    isSyncingFromModel = false
    updateColumnWidth()
    refreshRowDisclosureAccessibility(for: item, expanded: true)
  }

  func outlineViewItemWillCollapse(_ notification: Notification) {
    // AppKit otherwise selects the parent when removing the selected row.
    // Clear only the native highlight. The inspector keeps the node identity
    // and syncFromModel restores its highlight when it becomes visible again.
    guard let item = notification.userInfo?["NSObject"] as? UIDumpOutlineItem,
      let selectedID = model.selectedNodeIdentity,
      model.capture?.ancestors(of: selectedID).contains(item.identity) == true
    else { return }
    outlineView.deselectAll(nil)
  }

  func outlineViewItemDidCollapse(_ notification: Notification) {
    guard !isSyncingFromModel,
      let item = notification.userInfo?["NSObject"] as? UIDumpOutlineItem
    else { return }
    let recursive = NSEvent.modifierFlags.contains(.option)
    isSyncingFromModel = true
    model.setNodeExpanded(item.identity, expanded: false, recursive: recursive)
    isSyncingFromModel = false
    updateColumnWidth()
    refreshRowDisclosureAccessibility(for: item, expanded: false)
  }

  private func refreshRowDisclosureAccessibility(for item: UIDumpOutlineItem, expanded: Bool) {
    let row = outlineView.row(forItem: item)
    guard row >= 0,
      let rowView = outlineView.rowView(atRow: row, makeIfNecessary: false) as? UIDumpOutlineRowView
    else { return }
    rowView.configure(nodeIdentity: item.identity, isExpanded: expanded)
  }
}

// MARK: - Outline Supporting Types

private final class UIDumpOutlineItem {
  let identity: String
  var node: ViewerNode

  init(node: ViewerNode) {
    self.identity = node.identity
    self.node = node
  }
}

// Extend the scroll range past the final row and column for centered reveals.
// NSScrollView.contentInsets would mark half the visible outline as obscured
// to accessibility clients and move the scroll bars over interactive rows.
private final class UIDumpOutlineClipView: NSClipView {
  override var documentRect: NSRect {
    var rect = super.documentRect
    guard let documentView else { return rect }
    rect.size.width = max(rect.width, documentView.frame.width + floor(bounds.width / 2))
    rect.size.height = max(rect.height, documentView.frame.height + floor(bounds.height / 2))
    return rect
  }
}

private final class UIDumpOutlineView: NSOutlineView {
  var onMoveSelection: ((Int) -> Void)?
  var onCollapseOrParent: (() -> Void)?
  var onExpandOrFirstChild: (() -> Void)?
  var onMoveToEdge: ((Bool) -> Void)?

  override func frameOfCell(atColumn column: Int, row: Int) -> NSRect {
    let cell = super.frameOfCell(atColumn: column, row: row)
    guard column == 0, row >= 0, !cell.isEmpty else { return cell }
    let disclosure = frameOfOutlineCell(atRow: row)
    guard !disclosure.isEmpty else { return cell }
    // Keep the button bezel and focus ring clear of the disclosure.
    let inset = max(0, disclosure.maxX + 4 - cell.minX)
    return cell.divided(atDistance: inset, from: .minXEdge).remainder
  }

  override func frameOfOutlineCell(atRow row: Int) -> NSRect {
    let base = super.frameOfOutlineCell(atRow: row)
    guard !base.isEmpty else { return base }
    // Ensure a crisp >= 24x24 disclosure hit target aligned cleanly to the row.
    let size: CGFloat = 24
    return NSRect(
      x: base.origin.x,
      y: floor((base.minY + base.maxY - size) / 2),
      width: max(size, base.width),
      height: size)
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 126: // Up arrow
      onMoveSelection?(-1)
    case 125: // Down arrow
      onMoveSelection?(1)
    case 123: // Left arrow
      if event.modifierFlags.contains(.option), selectedRow >= 0, let item = item(atRow: selectedRow) {
        collapseItem(item, collapseChildren: true)
      } else {
        onCollapseOrParent?()
      }
    case 124: // Right arrow
      if event.modifierFlags.contains(.option), selectedRow >= 0, let item = item(atRow: selectedRow) {
        expandItem(item, expandChildren: true)
      } else {
        onExpandOrFirstChild?()
      }
    case 115: // Home
      onMoveToEdge?(true)
    case 119: // End
      onMoveToEdge?(false)
    default:
      super.keyDown(with: event)
    }
  }
}

private final class UIDumpOutlineRowView: NSTableRowView {
  private var nodeIdentity = ""
  private var isExpanded = false

  func configure(nodeIdentity: String, isExpanded: Bool) {
    self.nodeIdentity = nodeIdentity
    self.isExpanded = isExpanded
    setAccessibilityIdentifier("viewer.tree.row.\(nodeIdentity)")
    updateDisclosureAccessibility()
  }

  override func didAddSubview(_ subview: NSView) {
    super.didAddSubview(subview)
    updateDisclosureAccessibility()
  }

  override func layout() {
    super.layout()
    updateDisclosureAccessibility()
  }

  private func updateDisclosureAccessibility() {
    guard !nodeIdentity.isEmpty else { return }
    for subview in subviews where subview.identifier == NSOutlineView.disclosureButtonIdentifier {
      subview.setAccessibilityIdentifier("viewer.tree.disclosure.\(nodeIdentity)")
      subview.setAccessibilityLabel(
        viewerText(isExpanded ? "viewer.tree.collapse" : "viewer.tree.expand"))
    }
  }
}

private final class UIDumpOutlineCellView: NSTableCellView {
  static let typeFont = NSFont.systemFont(ofSize: 12, weight: .medium)
  static let textFont = NSFont.systemFont(ofSize: 12, weight: .regular)
  static let idFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

  private let selectButton = UIDumpNodeRowButton()
  private let iconView = NSImageView()
  private let typeLabel = NSTextField(labelWithString: "")
  private let textLabel = NSTextField(labelWithString: "")
  private let idLabel = NSTextField(labelWithString: "")
  private var onSelect: (() -> Void)?

  init(identifier: NSUserInterfaceItemIdentifier) {
    super.init(frame: .zero)
    self.identifier = identifier
    setupViews()
  }

  required init?(coder: NSCoder) { nil }

  private func setupViews() {
    selectButton.translatesAutoresizingMaskIntoConstraints = false
    selectButton.isBordered = false
    selectButton.title = ""
    (selectButton.cell as? NSButtonCell)?.highlightsBy = []
    selectButton.target = self
    selectButton.action = #selector(handleSelect(_:))

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .regular)
    iconView.setContentHuggingPriority(.required, for: .horizontal)
    iconView.setAccessibilityElement(false)

    typeLabel.translatesAutoresizingMaskIntoConstraints = false
    typeLabel.font = Self.typeFont
    typeLabel.lineBreakMode = .byClipping
    typeLabel.setContentHuggingPriority(.required, for: .horizontal)
    typeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    typeLabel.setAccessibilityElement(false)

    textLabel.translatesAutoresizingMaskIntoConstraints = false
    textLabel.font = Self.textFont
    textLabel.lineBreakMode = .byClipping
    textLabel.setContentHuggingPriority(.required, for: .horizontal)
    textLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    textLabel.setAccessibilityElement(false)

    idLabel.translatesAutoresizingMaskIntoConstraints = false
    idLabel.font = Self.idFont
    idLabel.lineBreakMode = .byClipping
    idLabel.setContentHuggingPriority(.required, for: .horizontal)
    idLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    idLabel.setAccessibilityElement(false)

    let stack = NSStackView(views: [iconView, typeLabel, textLabel, idLabel])
    stack.translatesAutoresizingMaskIntoConstraints = false
    stack.orientation = .horizontal
    stack.alignment = .centerY
    stack.spacing = 6

    addSubview(stack)
    addSubview(selectButton)

    NSLayoutConstraint.activate([
      selectButton.topAnchor.constraint(equalTo: topAnchor),
      selectButton.bottomAnchor.constraint(equalTo: bottomAnchor),
      selectButton.leadingAnchor.constraint(equalTo: leadingAnchor),
      selectButton.trailingAnchor.constraint(equalTo: trailingAnchor),

      iconView.widthAnchor.constraint(equalToConstant: 14),
      iconView.heightAnchor.constraint(equalToConstant: 14),

      stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
      stack.centerYAnchor.constraint(equalTo: centerYAnchor),
      stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
    ])
  }

  func configure(node: ViewerNode, isSelected: Bool, onSelect: @escaping () -> Void) {
    self.onSelect = onSelect
    iconView.image = NSImage(
      systemSymbolName: UIDumpWorkspaceView.symbol(for: node.type),
      accessibilityDescription: nil)

    typeLabel.stringValue = node.type

    if let text = node.text, !text.isEmpty {
      textLabel.stringValue = text
      textLabel.isHidden = false
    } else {
      textLabel.stringValue = ""
      textLabel.isHidden = true
    }

    if let deviceID = node.deviceID {
      idLabel.stringValue = "#\(deviceID)"
      idLabel.isHidden = false
    } else {
      idLabel.stringValue = ""
      idLabel.isHidden = true
    }

    var parts = [node.type]
    if let text = node.text, !text.isEmpty { parts.append(text) }
    if let deviceID = node.deviceID { parts.append("#\(deviceID)") }
    selectButton.setAccessibilityIdentifier("viewer.tree.node.\(node.identity)")
    selectButton.setAccessibilityLabel(parts.joined(separator: " "))

    updateSelection(isSelected: isSelected)
  }

  func updateSelection(isSelected: Bool) {
    let selectedCopy = isSelected
      ? viewerText("viewer.tree.selected")
      : viewerText("viewer.tree.notSelected")
    let changed = selectButton.isSelectedRow != isSelected
    selectButton.isSelectedRow = isSelected
    selectButton.setAccessibilityValue(selectedCopy)
    if changed {
      NSAccessibility.post(element: selectButton, notification: .valueChanged)
    }

    iconView.contentTintColor = isSelected ? .white : .secondaryLabelColor
    typeLabel.textColor = isSelected ? .white : .labelColor
    textLabel.textColor = isSelected ? NSColor.white.withAlphaComponent(0.88) : .secondaryLabelColor
    idLabel.textColor = isSelected ? NSColor.white.withAlphaComponent(0.82) : .tertiaryLabelColor
  }

  @objc private func handleSelect(_ sender: Any?) {
    onSelect?()
  }
}

private final class UIDumpNodeRowButton: NSButton {
  var isSelectedRow = false

  override func accessibilityValue() -> Any? {
    isSelectedRow ? viewerText("viewer.tree.selected") : viewerText("viewer.tree.notSelected")
  }
}
