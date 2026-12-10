import SwiftUI

/// The App's shared native macOS visual vocabulary.
///
/// Used by retained SwiftUI workspaces (`Overview`, `Flash`, `Settings`) and
/// compact inspector panels embedded inside the AppKit `NSSplitViewController`
/// shell via `NSHostingController`. Uses AppKit semantic colors
/// (`windowBackgroundColor`, `controlBackgroundColor`, `separatorColor`) and
/// restrained desktop spacing and radii.
enum WorkspaceMetrics {
  // MARK: Page

  static let pageInsetHorizontal: CGFloat = 18
  static let pageInsetTop: CGFloat = 14
  static let pageInsetBottom: CGFloat = 20

  static let sectionGap: CGFloat = 14
  static let blockGap: CGFloat = 12
  static let contentGap: CGFloat = 8
  /// Between a control and the label it belongs to.
  static let tightGap: CGFloat = 6
  /// Between rows of one key/value list.
  static let rowGap: CGFloat = 4

  // MARK: Containers

  static let cardPaddingHorizontal: CGFloat = 12
  static let cardPaddingVertical: CGFloat = 10
  /// Restrained native macOS concentric corner radii.
  static let cardRadius: CGFloat = 8
  static let insetRadius: CGFloat = 6
  static let controlRadius: CGFloat = 5
  static let noticePaddingHorizontal: CGFloat = 10
  static let noticePaddingVertical: CGFloat = 8

  static let sectionHeaderGap: CGFloat = 6

  // MARK: Rows and columns

  static let keyColumnGap: CGFloat = 12
  static let navigationRowHeight: CGFloat = 28
  static let jobInspectorBarHeight: CGFloat = 30

  // MARK: Widths

  static let twoColumnBreakpoint: CGFloat = 720
  static let pageMaxWidth: CGFloat = 960
  static let proseMaxWidth: CGFloat = 620
  static let splitLeadingColumnRatio: CGFloat = 0.82 / 2.0
}

/// The type roles from spec §2, resolved onto macOS's semantic sizes so a
/// caller never has to remember which `Font` happens to be 13pt today.
///
/// macOS resolves `.headline` and `.body` to 13pt, `.callout` to 12pt,
/// `.subheadline` to 11pt and `.caption` to 10pt.
enum WorkspaceFont {
  /// Section title — 13/semibold.
  static let sectionTitle = Font.headline
  /// Body and control text — 13/regular.
  static let body = Font.body
  /// Secondary and explanatory text — 12/regular.
  static let secondary = Font.callout
  /// Column headers, chips and other decorations — 11/semibold.
  static let label = Font.subheadline.weight(.semibold)
  /// The smallest supporting label, e.g. a status-strip caption — 11/regular.
  static let caption = Font.subheadline
  // There is deliberately no 10pt role. Spec §2's smallest non-mono role is
  // secondary at 12, and this table adds 11 for labels and captions; 10pt sits
  // below both. Diagnostics and the device workspace still write `.system(size:
  // 10)` directly in a few dense places (the capture timeline, the HiLog
  // strips). The maintainer's ruling is to keep that tier as it is rather than
  // promote it to 11, because promoting it changes the density those surfaces
  // were laid out for — so those sites stay off this scale on purpose, and the
  // interaction regression allows them by name (audit F59).
  /// Paths, hashes, versions, serials, device and Job IDs — 12 mono.
  static let monospacedValue = Font.callout.monospaced()
  /// Log lines and other dense mono blocks — 11 mono.
  static let monospacedDense = Font.subheadline.monospaced()
  /// Durations, byte counts, rounds and PIDs that change in place.
  static let tabularValue = Font.body.monospacedDigit()
  static let tabularSecondary = Font.callout.monospacedDigit()
}

/// A state's tone. Colour is never the only carrier: every surface built from
/// this pairs `color` with `symbol` and the state's own words, which is what
/// spec §2 and §4.4 require.
enum WorkspaceTone: Sendable {
  case neutral
  case ok
  case warning
  case danger
  case accent
  /// Execution mode badges — purple solid / amber dashed outline (spec §4.4).
  case planned
  case simulated

  var color: Color {
    switch self {
    case .neutral: .secondary
    case .ok: .green
    case .warning: .orange
    case .danger: .red
    case .accent: .accentColor
    case .planned: .purple
    case .simulated: .orange
    }
  }

  var symbol: String {
    switch self {
    case .neutral: "questionmark.circle"
    case .ok: "checkmark.circle"
    case .warning: "exclamationmark.triangle"
    case .danger: "xmark.octagon"
    case .accent: "info.circle"
    case .planned: "square.dashed"
    case .simulated: "theatermasks"
    }
  }

  /// The tint behind a notice of this tone. Kept low so the border and the
  /// symbol, not the fill, carry the meaning.
  var wash: Color {
    switch self {
    case .neutral: Color(nsColor: .quaternaryLabelColor).opacity(0.35)
    default: color.opacity(0.08)
    }
  }

  var line: Color {
    switch self {
    case .neutral: Color(nsColor: .separatorColor)
    default: color.opacity(0.38)
    }
  }
}

// MARK: - Page scaffold

/// A scrolling workspace body: one content inset, one gap between sections, and
/// the full width of the detail pane unless the caller asks for a narrower
/// measure.
struct WorkspacePage<Content: View>: View {
  /// The widest the body may grow. `nil` means "use the detail pane", which is
  /// what spec §3 asks for: content must not stay locked in a narrow card while
  /// the window leaves large meaningless empty space beside it.
  var maximumWidth: CGFloat?
  var spacing: CGFloat = WorkspaceMetrics.sectionGap
  @ViewBuilder let content: Content

  init(
    maximumWidth: CGFloat? = nil,
    spacing: CGFloat = WorkspaceMetrics.sectionGap,
    @ViewBuilder content: () -> Content
  ) {
    self.maximumWidth = maximumWidth
    self.spacing = spacing
    self.content = content()
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: spacing) {
        content
      }
      .frame(maxWidth: maximumWidth ?? .infinity, alignment: .topLeading)
      .padding(.horizontal, WorkspaceMetrics.pageInsetHorizontal)
      .padding(.top, WorkspaceMetrics.pageInsetTop)
      .padding(.bottom, WorkspaceMetrics.pageInsetBottom)
      .frame(maxWidth: .infinity, alignment: .topLeading)
    }
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

/// The strip every workspace opens with.
///
/// The page's own name is in the window toolbar; repeating it in the content
/// would give one detail pane two perceivable main headings, which spec §3 and
/// §6 both forbid. What stays is the one line that explains the page and the
/// page-level controls that do not belong in the toolbar.
struct WorkspaceHeaderBar<Controls: View>: View {
  let summary: Text
  var summaryIdentifier: String?
  @ViewBuilder let controls: Controls

  init(
    summary: Text,
    summaryIdentifier: String? = nil,
    @ViewBuilder controls: () -> Controls
  ) {
    self.summary = summary
    self.summaryIdentifier = summaryIdentifier
    self.controls = controls()
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.blockGap) {
        summaryText
        Spacer(minLength: WorkspaceMetrics.contentGap)
        controls
      }
      VStack(alignment: .leading, spacing: WorkspaceMetrics.contentGap) {
        summaryText
        HStack(spacing: WorkspaceMetrics.tightGap) { controls }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var summaryText: some View {
    summary
      .font(WorkspaceFont.secondary)
      .foregroundStyle(.secondary)
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityIdentifier(summaryIdentifier ?? "")
  }
}

extension WorkspaceHeaderBar where Controls == EmptyView {
  init(summary: Text, summaryIdentifier: String? = nil) {
    self.init(summary: summary, summaryIdentifier: summaryIdentifier) { EmptyView() }
  }
}

// MARK: - Grouping

/// A section title over its hairline rule, the grouping the design uses instead
/// of a bordered container wherever the content is not an independently
/// selectable object (spec §1.3, "fewer cards, more grouping").
struct WorkspaceSectionHeader<Accessory: View>: View {
  let title: Text
  var identifier: String?
  @ViewBuilder let accessory: Accessory

  init(
    _ title: Text,
    identifier: String? = nil,
    @ViewBuilder accessory: () -> Accessory
  ) {
    self.title = title
    self.identifier = identifier
    self.accessory = accessory()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionHeaderGap) {
      HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.contentGap) {
        title
          .font(WorkspaceFont.sectionTitle)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier(identifier ?? "")
        Spacer(minLength: 0)
        accessory
      }
      Divider()
    }
  }
}

extension WorkspaceSectionHeader where Accessory == EmptyView {
  init(_ title: Text, identifier: String? = nil) {
    self.init(title, identifier: identifier) { EmptyView() }
  }
}

/// A titled group with no border: header, rule, content.
struct WorkspaceSection<Content: View, Accessory: View>: View {
  let title: Text
  var identifier: String?
  var spacing: CGFloat = WorkspaceMetrics.contentGap
  @ViewBuilder let accessory: Accessory
  @ViewBuilder let content: Content

  init(
    _ title: Text,
    identifier: String? = nil,
    spacing: CGFloat = WorkspaceMetrics.contentGap,
    @ViewBuilder accessory: () -> Accessory,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.identifier = identifier
    self.spacing = spacing
    self.accessory = accessory()
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: spacing) {
      WorkspaceSectionHeader(title, identifier: identifier) { accessory }
      content
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }
}

extension WorkspaceSection where Accessory == EmptyView {
  init(
    _ title: Text,
    identifier: String? = nil,
    spacing: CGFloat = WorkspaceMetrics.contentGap,
    @ViewBuilder content: () -> Content
  ) {
    self.init(title, identifier: identifier, spacing: spacing, accessory: { EmptyView() }, content: content)
  }
}

/// The one bordered container in the App: `.card` from the prototype. Reserved
/// for a block that can be acted on as a unit — a device, an image choice, a
/// running Job — rather than used as generic decoration.
struct WorkspaceCard<Content: View>: View {
  var spacing: CGFloat = WorkspaceMetrics.contentGap
  @ViewBuilder let content: Content

  init(
    spacing: CGFloat = WorkspaceMetrics.contentGap,
    @ViewBuilder content: () -> Content
  ) {
    self.spacing = spacing
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: spacing) {
      content
    }
    .padding(.horizontal, WorkspaceMetrics.cardPaddingHorizontal)
    .padding(.vertical, WorkspaceMetrics.cardPaddingVertical)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      Color(nsColor: .controlBackgroundColor),
      in: RoundedRectangle(cornerRadius: WorkspaceMetrics.cardRadius)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkspaceMetrics.cardRadius)
        .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
    }
  }
}

/// A titled card: the card above with the same section header the borderless
/// grouping uses, so a page that mixes both still has one heading rhythm.
struct WorkspaceTitledCard<Content: View, Accessory: View>: View {
  let title: Text
  var symbol: String?
  var identifier: String?
  @ViewBuilder let accessory: Accessory
  @ViewBuilder let content: Content

  init(
    _ title: Text,
    symbol: String? = nil,
    identifier: String? = nil,
    @ViewBuilder accessory: () -> Accessory,
    @ViewBuilder content: () -> Content
  ) {
    self.title = title
    self.symbol = symbol
    self.identifier = identifier
    self.accessory = accessory()
    self.content = content()
  }

  var body: some View {
    WorkspaceCard {
      HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.tightGap) {
        if let symbol {
          Image(systemName: symbol)
            .font(WorkspaceFont.sectionTitle)
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        title
          .font(WorkspaceFont.sectionTitle)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier(identifier ?? "")
        Spacer(minLength: 0)
        accessory
      }
      content
    }
  }
}

extension WorkspaceTitledCard where Accessory == EmptyView {
  init(
    _ title: Text,
    symbol: String? = nil,
    identifier: String? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.init(title, symbol: symbol, identifier: identifier, accessory: { EmptyView() }, content: content)
  }
}

/// A box inset inside a card or section — the prototype's `.okbox` and
/// `warnbox`. The tone's border and symbol carry the state; the wash only
/// separates it from the surface it sits on.
struct WorkspaceNotice<Content: View>: View {
  let tone: WorkspaceTone
  var symbol: String?
  var identifier: String?
  @ViewBuilder let content: Content

  init(
    tone: WorkspaceTone,
    symbol: String? = nil,
    identifier: String? = nil,
    @ViewBuilder content: () -> Content
  ) {
    self.tone = tone
    self.symbol = symbol
    self.identifier = identifier
    self.content = content()
  }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.tightGap) {
      Image(systemName: symbol ?? tone.symbol)
        .foregroundStyle(tone.color)
        .accessibilityHidden(true)
      content
        .font(WorkspaceFont.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, WorkspaceMetrics.noticePaddingHorizontal)
    .padding(.vertical, WorkspaceMetrics.noticePaddingVertical)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      tone.wash,
      in: RoundedRectangle(cornerRadius: WorkspaceMetrics.insetRadius)
    )
    .overlay {
      RoundedRectangle(cornerRadius: WorkspaceMetrics.insetRadius)
        .stroke(tone.line, lineWidth: 1)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(identifier ?? "")
  }
}

/// An outline capsule: `.chip` in the prototype. Border and text share the
/// tone's colour over a transparent fill, so it stays legible under Increase
/// Contrast and never reads as a filled control the user can press.
struct WorkspaceChip: View {
  let text: Text
  var tone: WorkspaceTone = .neutral
  var symbol: String?
  /// `.chip.sim` is the only dashed variant (spec §4.4, simulated execution).
  var isDashed = false
  var identifier: String?

  var body: some View {
    HStack(spacing: 5) {
      if let symbol {
        Image(systemName: symbol)
          .accessibilityHidden(true)
      }
      text
    }
    .font(WorkspaceFont.label)
    .foregroundStyle(tone == .neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(tone.color))
    .padding(.horizontal, 8)
    .padding(.vertical, 2)
    .overlay {
      Capsule().stroke(
        tone == .neutral ? Color(nsColor: .separatorColor) : tone.color,
        style: StrokeStyle(lineWidth: 1, dash: isDashed ? [3, 2] : []))
    }
    .fixedSize()
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(identifier ?? "")
  }
}

// MARK: - Key/value lists

/// One row of a key/value list. Values default to mono because the list exists
/// for the things spec §2 says must be comparable character by character.
///
/// The options below are the behaviours the workspaces used to get by writing
/// their own row: Settings' elided paths and selectable values, Flash's elided
/// digests, and History's parameter list, whose *key* is itself a mono value.
/// Each defaults to what this row already did, so adopting one is opt-in.
struct WorkspaceFactRow: View {
  let name: Text
  let value: Text
  var isMonospaced = true
  /// Digits that change in place line up column-wise even when the value is
  /// not a mono field — byte counts, versions, durations.
  var usesTabularDigits = false
  /// A key that is itself a value, e.g. a runtime parameter's name. It reads as
  /// mono primary text rather than a secondary label.
  var usesMonospacedName = false
  var isSelectable = false
  /// The complete value, when it must stay on one line. The middle is elided so
  /// a path or a hash does not wrap into unreadable fragments; the whole value
  /// stays one hover away, and VoiceOver still reads all of it.
  var elidedValue: String?
  var identifier: String?

  var body: some View {
    GridRow(alignment: .firstTextBaseline) {
      nameText
      valueText
    }
  }

  private var nameText: some View {
    name
      .font(usesMonospacedName ? WorkspaceFont.monospacedValue : WorkspaceFont.secondary)
      .foregroundStyle(usesMonospacedName ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
      .gridColumnAlignment(.leading)
  }

  private var valueFont: Font {
    if isMonospaced { return WorkspaceFont.monospacedValue }
    return usesTabularDigits ? WorkspaceFont.tabularValue : WorkspaceFont.body
  }

  // Selectable Text can redraw while its native AX value still describes
  // the previous record. Bind that value explicitly for every fact update;
  // keep the native label and text selection intact.
  @ViewBuilder
  private var valueText: some View {
    if let elidedValue {
      value
        .font(valueFont)
        .lineLimit(1)
        .truncationMode(.middle)
        .help(elidedValue)
        // Keep Text's native label. Overriding it
        // before bridging selectable text can recurse through AppKit's AX
        // label lookup when a hierarchy snapshot visits the elided row.
        .modifier(WorkspaceSelectableValue(isEnabled: isSelectable))
        .accessibilityValue(value)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier(identifier ?? "")
    } else {
      value
        .font(valueFont)
        .fixedSize(horizontal: false, vertical: true)
        .modifier(WorkspaceSelectableValue(isEnabled: isSelectable))
        .accessibilityValue(value)
        .accessibilityIdentifier(identifier ?? "")
    }
  }
}

/// These are selectable, read-only facts, not editable text fields. Give the
/// native text bridge an explicit static-text role: on macOS 27, inferring its
/// role while resolving its label can recurse between SwiftUI and AppKit.
struct WorkspaceTextSelection: ViewModifier {
  func body(content: Content) -> some View {
    content.textSelection(.enabled)
      .accessibilityAddTraits(.isStaticText)
  }
}

private struct WorkspaceSelectableValue: ViewModifier {
  let isEnabled: Bool

  @ViewBuilder
  func body(content: Content) -> some View {
    if isEnabled {
      content.modifier(WorkspaceTextSelection())
    } else {
      content
    }
  }
}

/// The `.kv` list: a fixed key column so every value in a page lines up, and a
/// value column that wraps rather than truncating a hash.
struct WorkspaceFactGrid<Content: View>: View {
  @ViewBuilder let content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    Grid(
      alignment: .leading,
      horizontalSpacing: WorkspaceMetrics.keyColumnGap,
      verticalSpacing: WorkspaceMetrics.rowGap
    ) {
      content
    }
  }
}

// MARK: - Responsive layout

/// The prototype's `.grid2`: two columns while the pane is wide enough, one
/// column below the breakpoint.
///
/// The decision reads the container's real width rather than asking
/// `ViewThatFits` to compare ideal sizes. A column whose content is prose has
/// an unbounded ideal width, so `ViewThatFits` would fold to one column even in
/// a wide pane — and a column pinned to a fixed width fills the reference
/// window but nothing else. Reading the width keeps both the fold and the fill
/// correct.
struct WorkspaceColumns<Leading: View, Trailing: View>: View {
  var spacing: CGFloat = WorkspaceMetrics.blockGap
  var breakpoint: CGFloat = WorkspaceMetrics.twoColumnBreakpoint
  /// The share of the width the leading column takes when both fit.
  /// `.device-layout` uses .82fr : 1.18fr; an even split is the default.
  var leadingRatio: CGFloat = 0.5
  @ViewBuilder let leading: Leading
  @ViewBuilder let trailing: Trailing

  @State private var containerWidth: CGFloat = 0

  init(
    spacing: CGFloat = WorkspaceMetrics.blockGap,
    breakpoint: CGFloat = WorkspaceMetrics.twoColumnBreakpoint,
    leadingRatio: CGFloat = 0.5,
    @ViewBuilder leading: () -> Leading,
    @ViewBuilder trailing: () -> Trailing
  ) {
    self.spacing = spacing
    self.breakpoint = breakpoint
    self.leadingRatio = leadingRatio
    self.leading = leading()
    self.trailing = trailing()
  }

  var body: some View {
    let columns = max(0, containerWidth - spacing)
    Group {
      if containerWidth >= breakpoint {
        HStack(alignment: .top, spacing: spacing) {
          leading
            .frame(width: (columns * leadingRatio).rounded(.down), alignment: .topLeading)
          trailing
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
      } else {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
          leading
          trailing
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      containerWidth = width
    }
  }
}
