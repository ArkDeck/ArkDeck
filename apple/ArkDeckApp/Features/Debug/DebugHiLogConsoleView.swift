import AppKit
import SwiftUI

/// Native AppKit `NSTextView` live HiLog console embedded inside an edge-to-edge
/// `NSScrollView`.
///
/// Renders 11pt monospaced log lines with semantic level coloring, native
/// multi-line selection and `⌘C` copy, native incremental find bar, and a
/// deterministic Follow Tail mode that auto-pauses the moment the user scrolls up.
struct DebugHiLogConsoleView: NSViewRepresentable {
  let lines: [String]
  let isPaused: Bool
  @Binding var isFollowingTail: Bool
  let jumpToBottomToken: UInt64

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> NSScrollView {
    let scrollView = NSScrollView()
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = true
    scrollView.backgroundColor = .textBackgroundColor
    scrollView.setAccessibilityIdentifier("debug.logs.viewport")

    let textStorage = NSTextStorage()
    let layoutManager = NSLayoutManager()
    textStorage.addLayoutManager(layoutManager)
    let textContainer = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
    textContainer.widthTracksTextView = false
    textContainer.heightTracksTextView = false
    layoutManager.addTextContainer(textContainer)

    let textView = NSTextView(frame: .zero, textContainer: textContainer)
    textView.minSize = NSSize(width: 0, height: 0)
    textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = true
    textView.autoresizingMask = [.width]
    textView.isEditable = false
    textView.isSelectable = true
    textView.isRichText = true
    textView.allowsUndo = false
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.drawsBackground = true
    textView.backgroundColor = .textBackgroundColor
    textView.textContainerInset = NSSize(width: 10, height: 8)
    textView.setAccessibilityIdentifier("debug.logs.viewport.text")

    scrollView.documentView = textView
    scrollView.contentView.postsBoundsChangedNotifications = true

    context.coordinator.attach(scrollView: scrollView, textView: textView)
    context.coordinator.applyLines(lines, forceScrollToEnd: isFollowingTail && !isPaused)
    return scrollView
  }

  func updateNSView(_ scrollView: NSScrollView, context: Context) {
    context.coordinator.parent = self
    let shouldApply = !isPaused
    if shouldApply {
      context.coordinator.applyLines(lines, forceScrollToEnd: isFollowingTail)
    }
    if context.coordinator.lastJumpToken != jumpToBottomToken {
      context.coordinator.lastJumpToken = jumpToBottomToken
      context.coordinator.scrollToBottom()
    }
  }

  final class Coordinator: NSObject {
    var parent: DebugHiLogConsoleView
    weak var scrollView: NSScrollView?
    weak var textView: NSTextView?
    private var renderedLines: [String] = []
    private var isProgrammaticScroll = false
    var lastJumpToken: UInt64 = 0

    private static let regularFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold)

    init(parent: DebugHiLogConsoleView) {
      self.parent = parent
    }

    deinit {
      NotificationCenter.default.removeObserver(self)
    }

    func attach(scrollView: NSScrollView, textView: NSTextView) {
      self.scrollView = scrollView
      self.textView = textView
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(handleLiveScroll(_:)),
        name: NSScrollView.didLiveScrollNotification,
        object: scrollView)
    }

    func applyLines(_ lines: [String], forceScrollToEnd: Bool) {
      guard lines != renderedLines, let textView, let storage = unsafe textView.textStorage else {
        if forceScrollToEnd {
          scrollToBottom()
        }
        return
      }
      let previous = renderedLines
      renderedLines = lines
      let selectedRanges = textView.selectedRanges

      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 2

      // Fast incremental append when streaming extends the existing prefix:
      // O(delta) instead of O(N) full NSLayoutManager relayout per log tick.
      let isPureAppend = !previous.isEmpty && lines.count > previous.count
        && previous.indices.allSatisfy({ lines[$0] == previous[$0] })
      if isPureAppend {
        let delta = NSMutableAttributedString()
        let newlineColor = Self.style(for: previous.last ?? "")
        delta.append(NSAttributedString(
          string: "\n",
          attributes: [
            .font: newlineColor.1,
            .foregroundColor: newlineColor.0,
            .paragraphStyle: paragraph,
          ]))
        for index in previous.count..<lines.count {
          let line = lines[index]
          let (color, font) = Self.style(for: line)
          let suffix = index == lines.count - 1 ? "" : "\n"
          delta.append(NSAttributedString(
            string: line + suffix,
            attributes: [
              .font: font,
              .foregroundColor: color,
              .paragraphStyle: paragraph,
            ]))
        }
        storage.beginEditing()
        storage.append(delta)
        storage.endEditing()
      } else {
        let attributed = NSMutableAttributedString()
        for (index, line) in lines.enumerated() {
          let (color, font) = Self.style(for: line)
          let suffix = index == lines.count - 1 ? "" : "\n"
          attributed.append(NSAttributedString(
            string: line + suffix,
            attributes: [
              .font: font,
              .foregroundColor: color,
              .paragraphStyle: paragraph,
            ]))
        }
        storage.setAttributedString(attributed)
      }
      if !selectedRanges.isEmpty {
        let maxLen = storage.length
        let clamped = selectedRanges.compactMap { value -> NSValue? in
          let range = value.rangeValue
          guard range.location <= maxLen else { return nil }
          let len = min(range.length, maxLen - range.location)
          return NSValue(range: NSRange(location: range.location, length: len))
        }
        if !clamped.isEmpty {
          textView.selectedRanges = clamped
        }
      }

      if forceScrollToEnd {
        scrollToBottom()
      }
    }

    func scrollToBottom() {
      guard let scrollView, let textView else { return }
      isProgrammaticScroll = true
      textView.scrollToEndOfDocument(nil)
      scrollView.reflectScrolledClipView(scrollView.contentView)
      isProgrammaticScroll = false
    }

    @objc private func handleLiveScroll(_ notification: Notification) {
      guard !isProgrammaticScroll, let scrollView, let documentView = scrollView.documentView else {
        return
      }
      let clipBounds = scrollView.contentView.bounds
      let docHeight = documentView.bounds.height
      let distanceFromBottom = docHeight - clipBounds.maxY
      let nearBottom = distanceFromBottom <= 24
      if !nearBottom && parent.isFollowingTail {
        parent.isFollowingTail = false
      } else if nearBottom && !parent.isFollowingTail {
        parent.isFollowingTail = true
      }
    }

    private static func style(for line: String) -> (NSColor, NSFont) {
      let upper = line.uppercased()
      if upper.contains(" F ") || upper.contains("[F]") || upper.contains("FATAL") {
        return (.systemRed, boldFont)
      }
      if upper.contains(" E ") || upper.contains("[E]") || upper.contains("ERROR")
        || upper.contains("FAILED")
      {
        return (.systemRed, regularFont)
      }
      if upper.contains(" W ") || upper.contains("[W]") || upper.contains("WARN") {
        return (.systemOrange, regularFont)
      }
      if upper.contains(" D ") || upper.contains("[D]") || upper.contains("DEBUG") {
        return (.secondaryLabelColor, regularFont)
      }
      return (.labelColor, regularFont)
    }
  }
}

/// Edge-to-edge AppKit vertical `NSSplitViewController` separating the full-bleed
/// live HiLog console above from the collapsible Shards & Recent Jobs drawer below.
struct DebugLogsVerticalSplitView<Top: View, Bottom: View>: NSViewControllerRepresentable {
  let isBottomCollapsed: Bool
  let top: Top
  let bottom: Bottom

  init(
    isBottomCollapsed: Bool,
    @ViewBuilder top: () -> Top,
    @ViewBuilder bottom: () -> Bottom
  ) {
    self.isBottomCollapsed = isBottomCollapsed
    self.top = top()
    self.bottom = bottom()
  }

  func makeNSViewController(context: Context) -> DebugLogsSplitController<Top, Bottom> {
    DebugLogsSplitController(top: top, bottom: bottom, isBottomCollapsed: isBottomCollapsed)
  }

  func updateNSViewController(_ controller: DebugLogsSplitController<Top, Bottom>, context: Context) {
    controller.update(top: top, bottom: bottom, isBottomCollapsed: isBottomCollapsed)
  }
}

final class DebugLogsSplitController<Top: View, Bottom: View>: NSSplitViewController {
  private let topHost: NSHostingController<Top>
  private let bottomHost: NSHostingController<Bottom>
  private var topItem: NSSplitViewItem!
  private var bottomItem: NSSplitViewItem!
  private var initialCollapsed: Bool
  private var didApplyInitialSplit = false

  init(top: Top, bottom: Bottom, isBottomCollapsed: Bool) {
    self.topHost = NSHostingController(rootView: top)
    self.bottomHost = NSHostingController(rootView: bottom)
    self.initialCollapsed = isBottomCollapsed
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.isVertical = false
    splitView.dividerStyle = .thin

    topHost.sizingOptions = []
    bottomHost.sizingOptions = []

    topItem = NSSplitViewItem(viewController: topHost)
    topItem.minimumThickness = 180
    topItem.holdingPriority = .defaultLow

    bottomItem = NSSplitViewItem(viewController: bottomHost)
    bottomItem.minimumThickness = 140
    bottomItem.maximumThickness = 420
    bottomItem.canCollapse = true
    bottomItem.holdingPriority = .defaultHigh
    bottomItem.isCollapsed = initialCollapsed

    addSplitViewItem(topItem)
    addSplitViewItem(bottomItem)

    if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test-window-frame=") }) {
      splitView.autosaveName = "ArkDeckDebugLogsConsoleSplit"
    }
  }

  override func viewDidLayout() {
    super.viewDidLayout()
    if !didApplyInitialSplit, !bottomItem.isCollapsed, splitView.bounds.height >= 420 {
      didApplyInitialSplit = true
      splitView.setPosition(floor(splitView.bounds.height * 0.62), ofDividerAt: 0)
    }
  }

  func update(top: Top, bottom: Bottom, isBottomCollapsed: Bool) {
    topHost.rootView = top
    bottomHost.rootView = bottom
    if bottomItem != nil, bottomItem.isCollapsed != isBottomCollapsed {
      bottomItem.animator().isCollapsed = isBottomCollapsed
    }
  }
}
