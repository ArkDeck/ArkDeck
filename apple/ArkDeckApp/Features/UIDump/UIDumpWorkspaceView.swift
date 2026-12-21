import AppKit
import ArkDeckClientKit
import Observation
import SwiftUI

/// SwiftUI bridge for `UIDumpSplitWorkspaceController`.
///
/// Primary shell hosting (`WorkspaceContainerViewController`) instantiates
/// `UIDumpSplitWorkspaceController` directly as a native AppKit child
/// controller; this representable preserves compatibility for any SwiftUI route.
struct UIDumpWorkspaceView: NSViewControllerRepresentable {
  var model: UIDumpWorkspaceViewModel

  func makeNSViewController(context: Context) -> UIDumpSplitWorkspaceController {
    UIDumpSplitWorkspaceController(model: model)
  }

  func updateNSViewController(_ controller: UIDumpSplitWorkspaceController, context: Context) {}

  /// Node kind, not decoration. Five compact SF Symbols separate containers,
  /// text, images, controls, and custom components at a glance in the native
  /// `NSOutlineView` and Inspector header.
  static func symbol(for type: String) -> String {
    switch type {
    // Not `textformat`: SF Symbols localizes it, and in a Simplified Chinese
    // run it renders the word 格式 inside the outline instead of a glyph.
    case "Text", "Span", "Search", "RichText": "text.alignleft"
    case "Image", "Icon", "ImageSpan": "photo"
    case "Toggle", "Button", "Slider", "Checkbox", "Radio", "Select": "switch.2"
    case "CustomComponent", "BuilderNode", "ConditionalContent", "LazyForEach", "ForEach":
      "curlybraces"
    case "Column", "Row", "List", "ListItem", "Stack", "Flex", "Grid", "Scroll", "Swiper":
      "rectangle.split.2x1"
    default: "rectangle"
    }
  }
}

// MARK: - Empty, Loading, and Telemetry Footer Views

struct UIDumpHistoryLoadingView: View {
  var body: some View {
    ProgressView {
      Text("history.loading", tableName: "HistoryLocalizable")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
    .accessibilityIdentifier("viewer.history.loading")
  }
}

struct UIDumpEmptyStateView: View {
  var model: UIDumpWorkspaceViewModel

  var body: some View {
    VStack(spacing: 10) {
      Image(systemName: "rectangle.on.rectangle.angled")
        .font(.system(size: 28, weight: .regular))
        .foregroundStyle(.secondary)
      Text(viewerText("viewer.empty.title"))
        .font(.system(size: 14, weight: .semibold))
      Text(model.emptyMessage)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
      if let failure = model.captureFailure {
        Label(failure, systemImage: "exclamationmark.triangle.fill")
          .font(.system(size: 11.5))
          .foregroundStyle(.orange)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("viewer.captureFailure")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding(24)
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

/// Live telemetry for the capture on screen, in the pipeline's own stage
/// names so a line here and a signpost interval in Instruments read the same.
struct UIDumpFooterContainerView: View {
  var model: UIDumpWorkspaceViewModel

  var body: some View {
    if let capture = model.capture {
      HStack(spacing: 6) {
        Text(
          String(
            localized: LocalizedStringResource.UIDumpLocalizable.viewerFooterNodes(
              Int32(clamping: capture.nodes.count))))
        if let metrics = capture.metrics {
          Text("· submit \(milliseconds(metrics.submitMilliseconds))")
          Text("· run \(milliseconds(metrics.runMilliseconds))")
          Text("· list \(milliseconds(metrics.listMilliseconds))")
          Text("· read \(bytes(metrics.readBytes))/\(milliseconds(metrics.readMilliseconds))")
          if let throughput = metrics.readMegabytesPerSecond {
            Text("(\(throughput.formatted(.number.precision(.fractionLength(1)))) MB/s)")
          }
          Text("· parse \(milliseconds(metrics.parseMilliseconds))")
          Text("· Σ \(milliseconds(metrics.totalMilliseconds))")
        } else {
          Text("· \(viewerText("viewer.footer.notMeasured"))")
        }
        Spacer(minLength: 0)
      }
      .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
      .foregroundStyle(.secondary)
      .lineLimit(1)
      .padding(.horizontal, 10)
      .frame(height: 26)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(nsColor: .windowBackgroundColor))
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("viewer.footer")
    }
  }

  /// `FormatStyle` rather than C varargs formatting (banned under strict memory safety).
  private func milliseconds(_ value: Double) -> String {
    value >= 1000
      ? "\((value / 1000).formatted(.number.precision(.fractionLength(2))))s"
      : "\(value.formatted(.number.precision(.fractionLength(0))))ms"
  }

  private func bytes(_ value: Int) -> String {
    value >= 1_048_576
      ? "\((Double(value) / 1_048_576).formatted(.number.precision(.fractionLength(1))))MB"
      : "\((Double(value) / 1024).formatted(.number.precision(.fractionLength(0))))KB"
  }
}

// MARK: - Right Column: Xcode-Style Compact Properties Inspector

/// Compact right-hand inspector pane embedded inside the 3-column
/// `NSSplitViewController` via `NSHostingController`.
///
/// Uses Xcode Inspector density (11–12pt typography, `.controlSize(.small)`,
/// hairline dividers, click-to-copy values) while keeping English provider
/// vocabulary and every `viewer.inspector.tab.*` / `viewer.advancedDump.*`
/// accessibility identifier intact.
struct UIDumpInspectorPaneView: View {
  var model: UIDumpWorkspaceViewModel
  var advancedSearchFocus: UIDumpAdvancedSearchFocusToken
  @State private var copiedFieldKey: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let capture = model.capture, let node = model.selectedNode {
        header(node: node)
        Divider()
        tabStrip
        Divider()
        if model.inspectorTab == .advancedDump {
          AdvancedDumpInspectorView(
            nodeIdentity: node.identity,
            dumpNodeIdentity: model.advancedDumpNodeIdentity,
            fields: model.advancedDumpFields,
            failure: model.advancedDumpFailure,
            isLoading: model.isLoadingAdvancedDump,
            externalFocusRequestID: advancedSearchFocus.requestID,
            retry: { model.retryAdvancedDump() })
            .id(node.identity)
        } else {
          ScrollView {
            inspectorContent(node, capture: capture)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          .background(Color(nsColor: .controlBackgroundColor))
        }
      } else {
        ContentUnavailableView(ViewerInspectorCopy.selectPrompt, systemImage: "cursorarrow.click")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Color(nsColor: .controlBackgroundColor))
      }
    }
    .controlSize(.small)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func header(node: ViewerNode) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Image(systemName: UIDumpWorkspaceView.symbol(for: node.type))
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
        Text(node.type)
          .font(.system(size: 12.5, weight: .semibold))
          .lineLimit(1)
        if let id = node.deviceID { statusChip("#\(id)") }
        if node.clickable == true { statusChip(ViewerInspectorCopy.interactive) }
        if node.visible { statusChip(ViewerInspectorCopy.visible) }
        Spacer(minLength: 0)
      }
      Text(model.breadcrumb(for: node.identity))
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.head)
        .help(model.breadcrumb(for: node.identity))
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var tabStrip: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 2) {
        nodeTabs
        dumpTabs
      }
      VStack(alignment: .leading, spacing: 0) {
        nodeTabs
        dumpTabs
      }
    }
    .padding(.horizontal, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var nodeTabs: some View {
    HStack(spacing: 2) {
      inspectorTabButton(.properties)
      inspectorTabButton(.layout)
      inspectorTabButton(.accessibility)
    }
  }

  private var dumpTabs: some View {
    HStack(spacing: 2) {
      inspectorTabButton(.rawDump)
      inspectorTabButton(.advancedDump)
    }
  }

  private func inspectorTabButton(_ tab: ViewerInspectorTab) -> some View {
    let active = model.inspectorTab == tab
    return Button { model.setInspectorTab(tab) } label: {
      Text(verbatim: tab.title)
        .font(.system(size: 11, weight: active ? .semibold : .regular))
        .foregroundStyle(active ? Color.accentColor : Color.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(minHeight: 26)
        .overlay(alignment: .bottom) {
          Rectangle()
            .fill(active ? Color.accentColor : .clear)
            .frame(height: 2)
        }
        .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(ViewerInspectorCopy.show(tab.title))
    .accessibilityAddTraits(active ? [.isSelected] : [])
    .accessibilityIdentifier("viewer.inspector.tab.\(tab.id)")
  }

  @ViewBuilder
  private func inspectorContent(_ node: ViewerNode, capture: ViewerCapture) -> some View {
    switch model.inspectorTab {
    case .properties:
      keyValueGroup(ViewerInspectorCopy.identity, [
        ("id", node.deviceID),
        ("type", node.type),
        ("inspectorId", node.inspectorID),
        ("text", node.text),
      ])
      keyValueGroup(ViewerInspectorCopy.state, [
        ("enabled", state(node.enabled)),
        ("visible", state(node.visible)),
        ("clickable", state(node.clickable)),
        ("focusable", state(node.focusable)),
        ("focused", state(node.focused)),
      ])
    case .layout:
      keyValueGroup(ViewerInspectorCopy.geometry, [
        ("bounds", boundsText(node.bounds)),
        (ViewerInspectorCopy.screenshotMapping,
         ViewerScreenshotMapping.visibleBounds(of: node, in: capture) != nil
           ? ViewerInspectorCopy.verified : nil),
        (ViewerInspectorCopy.hitTest,
         ViewerScreenshotMapping.visibleBounds(of: node, in: capture) != nil
           ? ViewerInspectorCopy.available : nil),
      ])
      keyValueGroup(ViewerInspectorCopy.paint, [
        ("zIndex", node.zIndex.map { String($0) }),
      ])
    case .accessibility:
      keyValueGroup(ViewerInspectorCopy.semantics, [
        (ViewerInspectorCopy.accessibleLabel, node.text),
        (ViewerInspectorCopy.description, node.inspectorID),
      ])
      keyValueGroup(ViewerInspectorCopy.focus, [
        ("visible", state(node.visible)),
        ("focusable", state(node.focusable)),
        ("focused", state(node.focused)),
      ])
    case .rawDump:
      Text(verbatim:
        capture.formattedRawFields(for: node.identity) ?? ViewerInspectorCopy.rawUnavailable)
        .font(.system(size: 11, design: .monospaced))
        .textSelection(.enabled)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("viewer.rawDump")
    case .advancedDump:
      EmptyView()
    }
  }

  @ViewBuilder
  private func keyValueGroup(_ title: String, _ rows: [(String, String?)]) -> some View {
    let availableRows = rows.compactMap { row -> (String, String)? in
      guard let value = row.1, !value.isEmpty else { return nil }
      return (row.0, value)
    }
    if !availableRows.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        Text(verbatim: title)
          .font(.system(size: 10.5, weight: .semibold))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 10)
          .padding(.vertical, 4)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(Color(nsColor: .windowBackgroundColor))
        Divider()
        ForEach(availableRows, id: \.0) { name, value in
          let rowKey = "\(title).\(name)"
          InspectorCopyableRow(
            name: name,
            value: value,
            isCopied: copiedFieldKey == rowKey,
            onCopy: { copyValue(value, key: rowKey) })
          Divider()
        }
      }
    }
  }

  private func copyValue(_ value: String, key: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    copiedFieldKey = key
    Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1_200))
      if copiedFieldKey == key {
        copiedFieldKey = nil
      }
    }
  }

  private func statusChip(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.system(size: 10, design: .monospaced))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 5)
      .padding(.vertical, 1)
      .overlay {
        Capsule().stroke(Color(nsColor: .separatorColor), lineWidth: 1)
      }
  }

  private func state(_ value: Bool?) -> String? {
    value.map { $0 ? ViewerInspectorCopy.yes : ViewerInspectorCopy.no }
  }

  private func boundsText(_ value: ViewerBounds?) -> String? {
    guard let value else { return nil }
    return "x \(value.x), y \(value.y), \(value.width) × \(value.height)"
  }
}

private struct InspectorCopyableRow: View {
  let name: String
  let value: String
  let isCopied: Bool
  let onCopy: () -> Void
  @State private var isHovered = false

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 6) {
      Text(verbatim: name)
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(width: 112, alignment: .leading)
        .lineLimit(1)
        .truncationMode(.tail)
      Text(verbatim: value)
        .font(.system(size: 11.5, design: .monospaced))
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
      if isCopied || isHovered {
        Button(action: onCopy) {
          Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
            .font(.system(size: 10))
            .foregroundStyle(isCopied ? Color.accentColor : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(isCopied ? viewerText("viewer.inspector.copied") : viewerText("viewer.inspector.copy"))
        .accessibilityLabel(viewerText("viewer.inspector.copy"))
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .contentShape(.rect)
    .onHover { isHovered = $0 }
  }
}

// MARK: - Advanced Dump Inspector

/// Search state lives in this leaf view so a keystroke never invalidates the
/// screenshot, outline tree, or the rest of the Viewer workspace.
private struct AdvancedDumpInspectorView: View {
  let nodeIdentity: String
  let dumpNodeIdentity: String?
  let fields: [ViewerDumpField]
  let failure: String?
  let isLoading: Bool
  let externalFocusRequestID: UInt64
  let retry: @MainActor () -> Void

  @State private var searchQuery = ""
  @State private var localFocusRequestID: UInt64 = 0

  var body: some View {
    let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasQuery = !trimmedQuery.isEmpty
    let matches = matchingFields(query: trimmedQuery)

    VStack(alignment: .leading, spacing: 0) {
      searchBar(matchCount: matches.count, hasQuery: hasQuery)
      Divider()
      ScrollView {
        content(matches: matches, hasQuery: hasQuery)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .background(Color(nsColor: .controlBackgroundColor))
    }
  }

  private func searchBar(matchCount: Int, hasQuery: Bool) -> some View {
    HStack(spacing: 6) {
      Button { localFocusRequestID &+= 1 } label: {
        Image(systemName: "magnifyingglass")
          .frame(width: 20, height: 20)
          .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .disabled(fields.isEmpty)
      .help(ViewerInspectorCopy.advancedSearchShortcut)
      .accessibilityLabel(ViewerInspectorCopy.advancedSearch)
      .accessibilityIdentifier("viewer.advancedDump.search.focus")

      ViewerSearchTextField(
        text: $searchQuery,
        placeholder: ViewerInspectorCopy.advancedSearchPlaceholder,
        accessibilityLabel: ViewerInspectorCopy.advancedSearch,
        focusRequestID: localFocusRequestID &+ externalFocusRequestID,
        onCancel: { searchQuery = "" })
        .frame(minWidth: 120, maxWidth: .infinity)
        .frame(height: 20)
        .disabled(fields.isEmpty)
        .accessibilityIdentifier("viewer.advancedDump.search")

      if hasQuery {
        let summary = "\(matchCount) / \(fields.count)"
        Text(summary)
          .font(.system(size: 10.5, design: .monospaced).monospacedDigit())
          .foregroundStyle(.secondary)
          .accessibilityLabel(ViewerInspectorCopy.advancedSearchResults)
          .accessibilityValue(summary)
          .accessibilityIdentifier("viewer.advancedDump.search.matchCount")

        Button { searchQuery = "" } label: {
          Image(systemName: "xmark.circle.fill")
            .foregroundStyle(.secondary)
            .frame(width: 20, height: 20)
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .help(ViewerInspectorCopy.advancedSearchClear)
        .accessibilityLabel(ViewerInspectorCopy.advancedSearchClear)
        .accessibilityIdentifier("viewer.advancedDump.search.clear")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder
  private func content(matches: [IndexedField], hasQuery: Bool) -> some View {
    if isLoading, dumpNodeIdentity == nodeIdentity {
      HStack(spacing: 6) {
        ProgressView().controlSize(.small)
        Text(verbatim: ViewerInspectorCopy.advancedLoading)
          .font(.system(size: 11.5)).foregroundStyle(.secondary)
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("viewer.advancedDump.loading")
    } else if dumpNodeIdentity == nodeIdentity, !fields.isEmpty {
      if matches.isEmpty, hasQuery {
        noResults
      } else {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(matches) { match in
            AdvancedDumpFieldRow(field: match.field)
              .equatable()
            Divider()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      VStack(alignment: .leading, spacing: 8) {
        Text(verbatim: failure ?? ViewerInspectorCopy.advancedUnavailable)
          .font(.system(size: 11.5))
          .foregroundStyle(failure == nil ? Color.secondary : Color.red)
          .fixedSize(horizontal: false, vertical: true)
        if failure != nil {
          Button(ViewerInspectorCopy.retry) { retry() }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("viewer.advancedDump.retry")
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityIdentifier("viewer.advancedDump")
    }
  }

  private var noResults: some View {
    VStack(spacing: 6) {
      Image(systemName: "magnifyingglass")
        .font(.title3)
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
      Text(verbatim: ViewerInspectorCopy.advancedSearchNoResults)
        .font(.system(size: 11.5, weight: .semibold))
        .accessibilityLabel(
          "\(ViewerInspectorCopy.advancedSearchNoResults): \(searchQuery)")
        .accessibilityIdentifier("viewer.advancedDump.search.noResults")
      Text(verbatim: searchQuery)
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
      Button(ViewerInspectorCopy.advancedSearchClear) { searchQuery = "" }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .accessibilityIdentifier("viewer.advancedDump.search.noResults.clear")
    }
    .padding(.horizontal, 10).padding(.vertical, 20)
    .frame(maxWidth: .infinity, alignment: .center)
  }

  private func matchingFields(query: String) -> [IndexedField] {
    let indexedFields = fields.enumerated().map { IndexedField(id: $0.offset, field: $0.element) }
    guard !query.isEmpty else { return indexedFields }
    return indexedFields.filter { match in
      match.field.key.localizedStandardContains(query)
        || match.field.value.localizedStandardContains(query)
    }
  }

  private struct IndexedField: Identifiable {
    let id: Int
    let field: ViewerDumpField
  }
}

private struct AdvancedDumpFieldRow: View, Equatable {
  let field: ViewerDumpField

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 0) {
      Text(verbatim: field.key)
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(field.key)
        .frame(width: 118, alignment: .leading)
      Text(verbatim: ":")
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
        .frame(width: 12, alignment: .leading)
      Text(verbatim: field.value)
        .font(.system(size: 11.5, design: .monospaced))
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 4)
    .accessibilityElement(children: .combine)
    .accessibilityLabel("\(field.key) : \(field.value)")
    .accessibilityIdentifier("viewer.advancedDump.field.\(field.key)")
  }
}

/// Native search field whose explicit focus request works reliably via AppKit's
/// first responder chain.
private struct ViewerSearchTextField: NSViewRepresentable {
  @Binding var text: String
  let placeholder: String
  let accessibilityLabel: String
  let focusRequestID: UInt64
  let onCancel: @MainActor () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeNSView(context: Context) -> NSTextField {
    let field = NSTextField(string: text)
    field.controlSize = .small
    field.font = .systemFont(ofSize: 11.5)
    field.placeholderString = placeholder
    field.setAccessibilityLabel(accessibilityLabel)
    field.isBezeled = true
    field.bezelStyle = .roundedBezel
    field.focusRingType = .default
    field.isEditable = true
    field.isSelectable = true
    field.usesSingleLineMode = true
    field.cell?.wraps = false
    field.cell?.isScrollable = true
    field.delegate = context.coordinator
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return field
  }

  func updateNSView(_ field: NSTextField, context: Context) {
    context.coordinator.parent = self
    if field.stringValue != text { field.stringValue = text }
    context.coordinator.focusIfAsked(field, id: focusRequestID)
  }

  final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: ViewerSearchTextField
    private var lastFocusRequestID: UInt64?

    init(_ parent: ViewerSearchTextField) { self.parent = parent }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.text = field.stringValue
    }

    func control(
      _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
    ) -> Bool {
      guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
      parent.onCancel()
      unsafe control.window?.makeFirstResponder(nil)
      return true
    }

    func focusIfAsked(_ field: NSTextField, id: UInt64) {
      guard id != 0, lastFocusRequestID != id else { return }
      lastFocusRequestID = id
      Task { @MainActor [weak field] in
        await Task.yield()
        guard let field, let window = unsafe field.window else { return }
        window.makeFirstResponder(field)
      }
    }
  }
}

// MARK: - Inspector Tab & Vocabulary

enum ViewerInspectorTab: String {
  case properties, layout, accessibility, rawDump, advancedDump
  var id: String { rawValue }

  /// §14: the tab's stable product capability in the shared registry.
  var productCapability: AppViewerTabCapability {
    switch self {
    case .properties: .properties
    case .layout: .layout
    case .accessibility: .accessibility
    case .rawDump: .rawDump
    case .advancedDump: .advancedDump
    }
  }

  var title: String {
    switch self {
    case .properties: ViewerInspectorCopy.properties
    case .layout: ViewerInspectorCopy.layout
    case .accessibility: ViewerInspectorCopy.accessibility
    case .rawDump: ViewerInspectorCopy.rawDump
    case .advancedDump: ViewerInspectorCopy.advancedDump
    }
  }
}

/// Inspector vocabulary deliberately stays in English to match the provider
/// fields shown beside Raw dump; empty states and search chrome resolve through
/// `UIDumpLocalizable`.
private enum ViewerInspectorCopy {
  static let properties = "Properties"
  static let layout = "Layout"
  static let accessibility = "Accessibility"
  static let rawDump = "Raw dump"
  static let advancedDump = "Advanced Dump"
  static let identity = "Identity"
  static let state = "State"
  static let geometry = "Geometry"
  static let paint = "Paint"
  static let semantics = "Semantics"
  static let focus = "Focus"
  static let interactive = "Interactive"
  static let visible = "Visible"
  static let screenshotMapping = "screenshot mapping"
  static let hitTest = "hit test"
  static let accessibleLabel = "accessible label"
  static let description = "description"
  static let available = "Available"
  static let verified = "Verified"
  static let yes = "Yes"
  static let no = "No"
  static let selectPrompt = viewerText("viewer.properties.selectPrompt")
  static let rawUnavailable = viewerText("viewer.properties.rawUnavailable")
  static let advancedUnavailable = viewerText("viewer.advancedDump.unavailable")
  static let advancedLoading = "Capturing componentDetail…"
  static let advancedIdentifiersUnavailable =
    "This component has no numeric hostWindowId/componentId pair in the current capture"
  static let retry = "Retry"
  static let advancedSearch = viewerText("viewer.advancedDump.search")
  static let advancedSearchPlaceholder = viewerText("viewer.advancedDump.search.placeholder")
  static let advancedSearchShortcut = viewerText("viewer.advancedDump.search.shortcut")
  static let advancedSearchResults = viewerText("viewer.advancedDump.search.results")
  static let advancedSearchClear = viewerText("viewer.advancedDump.search.clear")
  static let advancedSearchNoResults = viewerText("viewer.advancedDump.search.noResults")

  static func show(_ title: String) -> String { "Show \(title)" }
}

// MARK: - ViewModel

@Observable
final class UIDumpWorkspaceViewModel {
  private(set) var workspace = UIDumpWorkspacePresentation.loading
  private(set) var selectedTargetID = ""
  private(set) var capture: ViewerCapture?
  private(set) var selectedNodeIdentity: String?
  private(set) var selectedRootIdentity = ""
  private(set) var expandedNodeIdentities: Set<String> = []
  private(set) var searchQuery = ""
  private(set) var searchMatchIdentities: [String] = []
  private(set) var selectedSearchMatchIndex: Int?
  private(set) var selectionRevealGeneration = 0
  private(set) var visibleNodes: [ViewerNode] = []
  private(set) var showBounds = false
  private(set) var inspectorTreePercent: Double = 60
  private(set) var inspectorTab: ViewerInspectorTab = .properties
  private(set) var isRefreshing = false
  private(set) var isCapturing = false
  private(set) var isOpeningHistoryCapture = false
  private(set) var captureFailure: String?
  private(set) var advancedDumpNodeIdentity: String?
  private(set) var advancedDumpFields: [ViewerDumpField] = []
  private(set) var advancedDumpFailure: String?
  private(set) var isLoadingAdvancedDump = false
  private var advancedDumpGeneration = 0
  /// The App's shared device observation. Viewer never probes HDC itself; it
  /// reads this, so an unplug reaches the picker without anyone navigating.
  private(set) var deviceObservation = DeviceListPresentation.loading
  private(set) var deviceNames: [String: String] = [:]
  private let provider: any UIDumpApplicationProviding
  private var historyPinnedTargetID: String?
  private var captureGeneration = 0

  init(provider: any UIDumpApplicationProviding) { self.provider = provider }

  var targets: [UIDumpTargetPresentation] {
    UIDumpApplicationFacade.rejoin(targets: workspace.targets, with: deviceObservation)
  }

  func applyDeviceObservation(_ observation: DeviceListPresentation, names: [String: String]) {
    deviceObservation = observation
    deviceNames = names
  }

  func deviceTitle(_ target: UIDumpTargetPresentation) -> String {
    let name = deviceNames[target.id] ?? target.id
    guard let reason = target.connection.failureReason else { return name }
    return "\(name) · \(reason)"
  }

  var selectedTarget: UIDumpTargetPresentation? { targets.first { $0.id == selectedTargetID } }
  var selectedNode: ViewerNode? { selectedNodeIdentity.flatMap { capture?.node(identity: $0) } }
  var hasSearchQuery: Bool {
    !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var searchMatchSummary: String {
    guard let selectedSearchMatchIndex, !searchMatchIdentities.isEmpty else { return "0 / 0" }
    return "\(selectedSearchMatchIndex + 1) / \(searchMatchIdentities.count)"
  }
  var canNavigateSearchMatches: Bool { searchMatchIdentities.count > 1 }
  var emptyMessage: String {
    if let failure = workspace.targetLoadFailure { return failure }
    if selectedTarget == nil { return viewerText("viewer.empty.selectTarget") }
    if let reason = selectedTarget?.connection.failureReason {
      return String(
        localized: LocalizedStringResource.UIDumpLocalizable.viewerEmptyTargetBlocked(
          selectedTarget?.id ?? "", reason))
    }
    if case .unavailable(let reasons) = workspace.operation.availability {
      return reasons.joined(separator: "\n")
    }
    return viewerText("viewer.empty.explain")
  }
  var canRecapture: Bool {
    guard !isCapturing, !isOpeningHistoryCapture, selectedTarget?.isCaptureReady == true else {
      return false
    }
    if case .available = workspace.operation.availability { return true }
    return false
  }

  func screenshotNodes(_ capture: ViewerCapture) -> [ViewerNode] {
    capture.subtreeNodes(rootIdentity: selectedRootIdentity).filter { node in
      node.bounds != nil && node.visible
    }.sorted { $0.depth < $1.depth }
  }

  func refresh() {
    guard !isRefreshing else { return }
    isRefreshing = true
    let provider = provider
    let observation = deviceObservation
    Task { [weak self] in
      let next = await provider.refreshWorkspace(deviceObservation: observation)
      guard let self, !Task.isCancelled else { return }
      self.workspace = next
      self.selectedTargetID = self.preferredTargetID(in: self.targets)
      if self.selectedTarget?.isCaptureReady == false { self.captureFailure = nil }
      self.isRefreshing = false
    }
  }

  private func preferredTargetID(in targets: [UIDumpTargetPresentation]) -> String {
    if let historyPinnedTargetID { return historyPinnedTargetID }
    if !selectedTargetID.isEmpty, targets.contains(where: { $0.id == selectedTargetID }) {
      return selectedTargetID
    }
    return targets.first(where: \.isCaptureReady)?.id ?? targets.first?.id ?? ""
  }

  func recapture() {
    guard let target = selectedTarget, canRecapture else { return }
    isCapturing = true
    captureFailure = nil
    captureGeneration &+= 1
    let generation = captureGeneration
    let provider = provider
    Task { [weak self] in
      let result = await provider.recapture(target: target)
      guard let self else { return }
      self.isCapturing = false
      guard !Task.isCancelled, self.captureGeneration == generation else { return }
      switch result {
      case .captured(let next): self.applyCapture(next)
      case .failed(let reason): self.captureFailure = reason
      }
      self.refresh()
    }
  }

  /// Opens the immutable Artifact set named by History. No operation is
  /// submitted and the resulting capture never grants permission to recapture.
  func openHistoryContext(_ context: RuntimeHistoryWorkspaceContext) {
    guard context.workspaceKind == .viewer else { return }
    captureGeneration &+= 1
    let generation = captureGeneration
    selectedTargetID = context.targetID
    historyPinnedTargetID = context.targetID
    isOpeningHistoryCapture = false
    resetAdvancedDump()
    capture = nil
    selectedNodeIdentity = nil
    updateVisibleNodes()
    guard let bindingRevision = context.bindingRevision else {
      captureFailure = "Historical Viewer context has no binding revision"
      return
    }
    isOpeningHistoryCapture = true
    captureFailure = nil
    let provider = provider
    Task { [weak self] in
      let result = await provider.loadHistoricalCapture(
        jobID: context.jobID,
        targetID: context.targetID,
        bindingRevision: bindingRevision)
      guard let self, self.captureGeneration == generation else { return }
      self.isOpeningHistoryCapture = false
      guard !Task.isCancelled else { return }
      switch result {
      case .captured(let capture): self.applyCapture(capture)
      case .failed(let reason): self.captureFailure = reason
      }
    }
  }

  private func applyCapture(_ next: ViewerCapture) {
    resetAdvancedDump()
    capture = next
    let root = next.primaryRootIdentity ?? ""
    selectedRootIdentity = root
    searchQuery = ""
    searchMatchIdentities = []
    selectedSearchMatchIndex = nil
    expandedNodeIdentities = next.node(identity: root)?.children.isEmpty == false ? [root] : []
    updateVisibleNodes()
    select(root)
  }

  func setTargetID(_ value: String) {
    captureGeneration &+= 1
    isOpeningHistoryCapture = false
    historyPinnedTargetID = nil
    selectedTargetID = value
    captureFailure = nil
    resetAdvancedDump()
  }

  func setRoot(_ value: String) {
    guard let capture, let root = capture.node(identity: value) else { return }
    selectedRootIdentity = root.identity
    expandedNodeIdentities = root.children.isEmpty ? [] : [root.identity]
    if hasSearchQuery {
      updateSearchMatches(selectFirst: true)
    } else {
      select(root.identity)
    }
    updateVisibleNodes()
  }

  func setSearchQuery(_ value: String) {
    searchQuery = value
    updateSearchMatches(selectFirst: true)
    updateVisibleNodes()
  }

  func setShowBounds(_ value: Bool) { showBounds = value }

  func setInspectorTab(_ value: ViewerInspectorTab) {
    inspectorTab = value
    if value == .advancedDump { loadAdvancedDumpIfNeeded() }
  }

  func toggleExpansion(_ identity: String) {
    if !expandedNodeIdentities.insert(identity).inserted {
      expandedNodeIdentities.remove(identity)
    }
    updateVisibleNodes()
  }

  func setNodeExpanded(_ identity: String, expanded: Bool, recursive: Bool = false) {
    if recursive, let capture {
      let subtree = capture.subtreeNodes(rootIdentity: identity)
      for node in subtree where !node.children.isEmpty {
        if expanded {
          expandedNodeIdentities.insert(node.identity)
        } else {
          expandedNodeIdentities.remove(node.identity)
        }
      }
    } else {
      if expanded {
        expandedNodeIdentities.insert(identity)
      } else {
        expandedNodeIdentities.remove(identity)
      }
    }
    updateVisibleNodes()
  }

  func adjustInspectorTree(by delta: Double) { setInspectorTree(percent: inspectorTreePercent - delta / 8) }
  func setInspectorTree(percent: Double) { inspectorTreePercent = min(68, max(35, percent)) }

  func select(in capture: ViewerCapture, at location: CGPoint, renderedSize: CGSize) {
    guard renderedSize.width > 0, renderedSize.height > 0 else { return }
    let screenshotX = Double(location.x / renderedSize.width) * Double(capture.screenshotWidth)
    let screenshotY = Double(location.y / renderedSize.height) * Double(capture.screenshotHeight)
    guard let node = ViewerHitTesting.node(
      in: capture, rootIdentity: selectedRootIdentity,
      x: screenshotX, y: screenshotY)
    else {
      return
    }
    select(node.identity)
  }

  func select(_ identity: String) {
    guard let capture, let node = capture.node(identity: identity) else { return }
    if selectedNodeIdentity != node.identity { resetAdvancedDump() }
    selectedNodeIdentity = node.identity
    expandedNodeIdentities.formUnion(capture.ancestors(of: node.identity))
    updateVisibleNodes()
    if let index = searchMatchIdentities.firstIndex(of: node.identity) {
      selectedSearchMatchIndex = index
    }
    selectionRevealGeneration &+= 1
    if inspectorTab == .advancedDump { loadAdvancedDumpIfNeeded() }
  }

  func retryAdvancedDump() {
    resetAdvancedDump()
    loadAdvancedDumpIfNeeded()
  }

  private func resetAdvancedDump() {
    advancedDumpGeneration &+= 1
    advancedDumpNodeIdentity = nil
    advancedDumpFields = []
    advancedDumpFailure = nil
    isLoadingAdvancedDump = false
  }

  private func loadAdvancedDumpIfNeeded() {
    guard inspectorTab == .advancedDump, !isLoadingAdvancedDump,
      let capture, let nodeIdentity = selectedNodeIdentity,
      advancedDumpNodeIdentity != nodeIdentity,
      let target = selectedTarget,
      capture.identity.targetID == target.id,
      capture.identity.bindingRevision == target.bindingRevision
    else { return }
    guard let selection = capture.advancedDumpSelection(for: nodeIdentity) else {
      advancedDumpNodeIdentity = nodeIdentity
      advancedDumpFailure = ViewerInspectorCopy.advancedIdentifiersUnavailable
      return
    }
    advancedDumpNodeIdentity = nodeIdentity
    advancedDumpFields = []
    advancedDumpFailure = nil
    isLoadingAdvancedDump = true
    let generation = advancedDumpGeneration
    let provider = provider
    let captureJobID = capture.identity.jobID
    Task { [weak self] in
      let result = await provider.advancedDump(target: target, selection: selection)
      guard let self, !Task.isCancelled,
        self.capture?.identity.jobID == captureJobID,
        self.selectedNodeIdentity == nodeIdentity,
        self.advancedDumpGeneration == generation
      else { return }
      self.isLoadingAdvancedDump = false
      switch result {
      case .captured(let fields): self.advancedDumpFields = fields
      case .failed(let reason): self.advancedDumpFailure = reason
      }
    }
  }

  private func updateSearchMatches(selectFirst: Bool) {
    guard let capture, hasSearchQuery else {
      searchMatchIdentities = []
      selectedSearchMatchIndex = nil
      return
    }
    searchMatchIdentities = capture.searchMatches(
      rootIdentity: selectedRootIdentity,
      query: searchQuery
    ).map(\.identity)
    guard !searchMatchIdentities.isEmpty else {
      selectedSearchMatchIndex = nil
      return
    }
    if selectFirst || selectedSearchMatchIndex == nil {
      selectedSearchMatchIndex = 0
      select(searchMatchIdentities[0])
    }
  }

  private func updateVisibleNodes() {
    guard let capture else {
      visibleNodes = []
      return
    }
    visibleNodes = capture.visibleTreeNodes(
      rootIdentity: selectedRootIdentity,
      query: searchQuery,
      expandedNodeIdentities: expandedNodeIdentities)
  }

  func selectPreviousSearchMatch() { moveSearchMatch(by: -1) }
  func selectNextSearchMatch() { moveSearchMatch(by: 1) }

  private func moveSearchMatch(by offset: Int) {
    guard !searchMatchIdentities.isEmpty else { return }
    let current = selectedSearchMatchIndex ?? 0
    let next = (current + offset + searchMatchIdentities.count) % searchMatchIdentities.count
    selectedSearchMatchIndex = next
    select(searchMatchIdentities[next])
  }

  // MARK: - macOS outline keyboard model

  func moveSelection(by offset: Int) {
    let rows = visibleNodes
    guard !rows.isEmpty else { return }
    guard let current = selectedNodeIdentity,
      let index = rows.firstIndex(where: { $0.identity == current })
    else {
      select(rows[0].identity)
      return
    }
    let next = min(rows.count - 1, max(0, index + offset))
    select(rows[next].identity)
  }

  func moveSelectionToEdge(first: Bool) {
    let rows = visibleNodes
    guard let node = first ? rows.first : rows.last else { return }
    select(node.identity)
  }

  func collapseOrSelectParent() {
    guard let identity = selectedNodeIdentity, let node = capture?.node(identity: identity) else { return }
    if !node.children.isEmpty, expandedNodeIdentities.contains(identity) {
      expandedNodeIdentities.remove(identity)
      updateVisibleNodes()
      return
    }
    if let parent = node.parentIdentity { select(parent) }
  }

  func expandOrSelectFirstChild() {
    guard let identity = selectedNodeIdentity, let node = capture?.node(identity: identity),
      !node.children.isEmpty
    else { return }
    if !expandedNodeIdentities.contains(identity) {
      expandedNodeIdentities.insert(identity)
      updateVisibleNodes()
      return
    }
    if let child = node.children.first { select(child) }
  }

  func nodeTitle(_ identity: String) -> String? {
    capture?.node(identity: identity).map { "#\($0.deviceID ?? "—") \($0.type)" }
  }

  func breadcrumb(for identity: String) -> String {
    guard let capture else { return "" }
    return (capture.ancestors(of: identity) + [identity]).compactMap { nodeTitle($0) }.joined(separator: " › ")
  }
}
