import AppKit
import ArkDeckClientKit
import QuartzCore
import SwiftUI

/// Native AppKit 2-column horizontal `NSSplitViewController` for Device Control:
/// `[Native NSView Screen Stage | Collapsible/Draggable Recording & Keyboard Inspector]`
struct DeviceHorizontalSplitView<Inspector: View>: NSViewControllerRepresentable {
  let model: DeviceWorkspaceViewModel
  let recordingBusy: Bool
  let focusRequestToken: UInt64
  let inspector: Inspector

  init(
    model: DeviceWorkspaceViewModel,
    recordingBusy: Bool,
    focusRequestToken: UInt64,
    @ViewBuilder inspector: () -> Inspector
  ) {
    self.model = model
    self.recordingBusy = recordingBusy
    self.focusRequestToken = focusRequestToken
    self.inspector = inspector()
  }

  func makeNSViewController(context: Context) -> DeviceSplitViewController<Inspector> {
    DeviceSplitViewController(model: model, inspector: inspector)
  }

  func updateNSViewController(_ controller: DeviceSplitViewController<Inspector>, context: Context) {
    controller.update(
      recordingBusy: recordingBusy,
      focusRequestToken: focusRequestToken,
      inspector: inspector)
  }
}

final class DeviceSplitViewController<Inspector: View>: NSSplitViewController {
  private let stageController: DeviceScreenStageViewController
  private let inspectorHost: NSHostingController<Inspector>
  private var stageItem: NSSplitViewItem!
  private var inspectorItem: NSSplitViewItem!
  private var lastFocusRequestToken: UInt64 = 0
  private var didApplyInitialSplit = false

  init(model: DeviceWorkspaceViewModel, inspector: Inspector) {
    self.stageController = DeviceScreenStageViewController(model: model)
    self.inspectorHost = NSHostingController(rootView: inspector)
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    splitView.isVertical = true
    splitView.dividerStyle = .thin

    inspectorHost.sizingOptions = []

    stageItem = NSSplitViewItem(viewController: stageController)
    stageItem.minimumThickness = 320
    stageItem.holdingPriority = .defaultLow

    inspectorItem = NSSplitViewItem(viewController: inspectorHost)
    inspectorItem.minimumThickness = 300
    inspectorItem.maximumThickness = 360
    inspectorItem.canCollapse = true
    inspectorItem.holdingPriority = .defaultHigh

    addSplitViewItem(stageItem)
    addSplitViewItem(inspectorItem)

    if !ProcessInfo.processInfo.arguments.contains(where: { $0.hasPrefix("--ui-test-window-frame=") }) {
      splitView.autosaveName = "ArkDeckDeviceControlSplit"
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
    if !didApplyInitialSplit, !inspectorItem.isCollapsed, splitView.bounds.width >= 680 {
      didApplyInitialSplit = true
      splitView.setPosition(max(320, splitView.bounds.width - 332), ofDividerAt: 0)
    }
  }

  func update(recordingBusy: Bool, focusRequestToken: UInt64, inspector: Inspector) {
    stageController.recordingBusy = recordingBusy
    inspectorHost.rootView = inspector
    if focusRequestToken != lastFocusRequestToken {
      lastFocusRequestToken = focusRequestToken
      stageController.focusScreenStage()
    }
  }

  private func publishInspectorToggle() {
    ArkDeckWindowRouter.shared.commandCenter?.setRightInspector(
      available: true,
      visible: !(inspectorItem?.isCollapsed ?? false),
      owner: ObjectIdentifier(self),
      toggle: { [weak self] in
        guard let self, let inspectorItem = self.inspectorItem else { return }
        inspectorItem.animator().isCollapsed.toggle()
        self.publishInspectorToggle()
      })
  }
}

/// Hosts the native AppKit `DeviceScreenStageView` alongside empty and history
/// loading states.
final class DeviceScreenStageViewController: NSViewController {
  private let model: DeviceWorkspaceViewModel
  private var observation: MainActorObservation?
  private let stageView: DeviceScreenStageView
  private let emptyHost: NSHostingController<DeviceEmptyStageView>
  private let loadingHost: NSHostingController<DeviceHistoryLoadingView>

  var recordingBusy = false {
    didSet { stageView.recordingBusy = recordingBusy }
  }

  init(model: DeviceWorkspaceViewModel) {
    self.model = model
    self.stageView = DeviceScreenStageView(model: model)
    self.emptyHost = NSHostingController(rootView: DeviceEmptyStageView(model: model))
    self.loadingHost = NSHostingController(rootView: DeviceHistoryLoadingView())
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    observation?.cancel()
  }

  override func loadView() {
    let root = NSView()
    root.translatesAutoresizingMaskIntoConstraints = false
    root.wantsLayer = true
    root.layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor

    stageView.translatesAutoresizingMaskIntoConstraints = false

    emptyHost.sizingOptions = []
    loadingHost.sizingOptions = []
    addChild(emptyHost)
    addChild(loadingHost)

    for sub in [stageView, emptyHost.view, loadingHost.view] {
      sub.translatesAutoresizingMaskIntoConstraints = false
      root.addSubview(sub)
      NSLayoutConstraint.activate([
        sub.topAnchor.constraint(equalTo: root.topAnchor),
        sub.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        sub.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        sub.bottomAnchor.constraint(equalTo: root.bottomAnchor),
      ])
    }

    self.view = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    observation = MainActorObservation { [weak self] in
      guard let self else { return }
      self.syncState()
    }
  }

  func focusScreenStage() {
    stageView.focusSurface()
  }

  private func syncState() {
    let isLoadingHistory = model.isOpeningHistoryScreen
    let hasFrame = model.frame != nil
    loadingHost.view.isHidden = !isLoadingHistory
    stageView.isHidden = isLoadingHistory || !hasFrame
    emptyHost.view.isHidden = isLoadingHistory || hasFrame
    stageView.syncFromModel()
  }
}

/// Pure AppKit `NSView` + `CALayer` interactive device preview stage with exact
/// aspect-fit scaling, pointer tap/long-press/swipe mapping, animated touch
/// feedback rings, and deterministic first-responder keyboard pointer control.
final class DeviceScreenStageView: NSView {
  private let model: DeviceWorkspaceViewModel
  var recordingBusy = false

  private let surfaceContainer = DeviceInteractiveSurfaceView()
  private let imageView = NSImageView()
  private let staleBadge = DeviceStaleBadgeView()
  private let crosshairView = NSImageView()
  private let focusRingLayer = CAShapeLayer()
  private let touchRingLayer = CAShapeLayer()
  private let touchFillLayer = CAShapeLayer()
  private let touchAXMarker = NSView()

  private var lastFrameData: Data?
  private var lastMarkerKey: String?
  private var pointerDragStart: CGPoint?
  private var isSurfaceFocused = false

  override var isFlipped: Bool { true }

  init(model: DeviceWorkspaceViewModel) {
    self.model = model
    super.init(frame: .zero)
    setupViews()
  }

  required init?(coder: NSCoder) { nil }

  private func setupViews() {
    wantsLayer = true
    layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor

    surfaceContainer.wantsLayer = true
    surfaceContainer.layer?.masksToBounds = false
    surfaceContainer.onFocusChanged = { [weak self] focused in
      self?.isSurfaceFocused = focused
      self?.updateOverlayLayers()
    }
    surfaceContainer.onPointerDown = { [weak self] point in
      self?.handlePointerDown(at: point)
    }
    surfaceContainer.onPointerDrag = { [weak self] point in
      self?.handlePointerDrag(to: point)
    }
    surfaceContainer.onPointerUp = { [weak self] point in
      self?.handlePointerUp(at: point)
    }
    surfaceContainer.onKeyCommand = { [weak self] event in
      self?.handleSurfaceKeyDown(event) ?? false
    }
    addSubview(surfaceContainer)

    imageView.imageScaling = .scaleAxesIndependently
    imageView.imageAlignment = .alignCenter
    imageView.wantsLayer = true
    imageView.layer?.cornerRadius = 4
    imageView.layer?.masksToBounds = true
    imageView.setAccessibilityLabel(deviceText("device.screen.picture"))
    imageView.setAccessibilityIdentifier("device.screen.image")
    surfaceContainer.addSubview(imageView)

    staleBadge.isHidden = true
    surfaceContainer.addSubview(staleBadge)

    crosshairView.image = NSImage(systemSymbolName: "plus.circle.fill", accessibilityDescription: nil)
    crosshairView.contentTintColor = .white
    crosshairView.wantsLayer = true
    crosshairView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.78).cgColor
    crosshairView.layer?.cornerRadius = 11
    crosshairView.isHidden = true
    crosshairView.setAccessibilityElement(false)
    surfaceContainer.addSubview(crosshairView)

    touchAXMarker.isHidden = true
    surfaceContainer.addSubview(touchAXMarker)

    focusRingLayer.fillColor = nil
    focusRingLayer.strokeColor = NSColor.controlAccentColor.cgColor
    focusRingLayer.lineWidth = 2.5
    focusRingLayer.isHidden = true
    surfaceContainer.layer?.addSublayer(focusRingLayer)

    touchFillLayer.strokeColor = nil
    touchFillLayer.isHidden = true
    surfaceContainer.layer?.addSublayer(touchFillLayer)

    touchRingLayer.fillColor = nil
    touchRingLayer.lineWidth = 2.0
    touchRingLayer.isHidden = true
    surfaceContainer.layer?.addSublayer(touchRingLayer)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
      focusRingLayer.strokeColor = NSColor.controlAccentColor.cgColor
    }
  }

  override func layout() {
    super.layout()
    layoutScreenSurface()
  }

  func focusSurface() {
    unsafe window?.makeFirstResponder(surfaceContainer)
  }

  func syncFromModel() {
    if let frame = model.frame {
      if lastFrameData != frame.imageData {
        lastFrameData = frame.imageData
        imageView.image = NSImage(data: frame.imageData)
      }
      staleBadge.isHidden = !model.frameIsStale
    } else {
      lastFrameData = nil
      imageView.image = nil
      staleBadge.isHidden = true
    }

    surfaceContainer.setAccessibilityLabel(deviceText("device.keyboard.title"))
    surfaceContainer.setAccessibilityHelp(deviceText("device.keyboard.help"))
    surfaceContainer.setAccessibilityValue(keyboardPositionSummary)

    layoutScreenSurface()
    updateOverlayLayers()
  }

  private var keyboardPositionSummary: String {
    guard let frame = model.frame,
      let request = model.keyboardPointer.request(.tap, frame: frame)
    else { return deviceText("device.frame.none") }
    return "X \(request.x) · Y \(request.y)"
  }

  private func layoutScreenSurface() {
    guard let frame = model.frame, frame.width > 0, frame.height > 0 else {
      surfaceContainer.isHidden = true
      return
    }
    surfaceContainer.isHidden = false
    let aspect = CGFloat(frame.width) / CGFloat(frame.height)
    let rendered = DeviceWorkspaceView.fittedSize(container: bounds.size, aspect: aspect)
    let origin = CGPoint(
      x: floor((bounds.width - rendered.width) / 2),
      y: floor((bounds.height - rendered.height) / 2))
    let surfaceFrame = CGRect(origin: origin, size: rendered)
    surfaceContainer.frame = surfaceFrame
    imageView.frame = CGRect(origin: .zero, size: rendered)

    let badgeSize = staleBadge.fittingSize
    staleBadge.frame = CGRect(x: 8, y: 8, width: badgeSize.width, height: badgeSize.height)

    focusRingLayer.frame = surfaceContainer.bounds
    let ringRect = surfaceContainer.bounds.insetBy(dx: -2, dy: -2)
    focusRingLayer.path = unsafe CGPath(
      roundedRect: ringRect, cornerWidth: 6, cornerHeight: 6, transform: nil)

    updateOverlayLayers()
  }

  private func updateOverlayLayers() {
    let rendered = surfaceContainer.bounds.size
    guard rendered.width > 0, rendered.height > 0 else { return }

    focusRingLayer.isHidden = !(isSurfaceFocused && model.canSendInput)

    // Keyboard pointer crosshair
    if isSurfaceFocused && model.canSendInput {
      let cx = rendered.width * model.keyboardPointer.x
      let cy = rendered.height * model.keyboardPointer.y
      crosshairView.frame = CGRect(x: cx - 11, y: cy - 11, width: 22, height: 22)
      crosshairView.isHidden = false
    } else {
      crosshairView.isHidden = true
    }

    // Touch feedback ring (pending vs settled with subtle pulse animation)
    let activeMarker: (DeviceWorkspaceViewModel.Marker, Bool)?
    if let pending = model.pendingMarker {
      activeMarker = (pending, true)
    } else if let settled = model.lastMarker {
      activeMarker = (settled, false)
    } else {
      activeMarker = nil
    }

    if let (marker, isPending) = activeMarker {
      let cx = rendered.width * marker.unitX
      let cy = rendered.height * marker.unitY
      let diameter: CGFloat = 26
      let rect = CGRect(x: cx - diameter / 2, y: cy - diameter / 2, width: diameter, height: diameter)
      let circlePath = unsafe CGPath(ellipseIn: CGRect(origin: .zero, size: rect.size), transform: nil)

      CATransaction.begin()
      CATransaction.setDisableActions(true)
      touchRingLayer.frame = rect
      touchRingLayer.path = circlePath
      touchRingLayer.strokeColor = NSColor.systemOrange.withAlphaComponent(isPending ? 1.0 : 0.9).cgColor
      touchRingLayer.isHidden = false

      touchFillLayer.frame = rect
      touchFillLayer.path = circlePath
      touchFillLayer.fillColor = isPending
        ? NSColor.clear.cgColor
        : NSColor.systemOrange.withAlphaComponent(0.25).cgColor
      touchFillLayer.isHidden = false
      CATransaction.commit()

      let markerKey = "\(isPending ? "p" : "s")-\(marker.unitX)-\(marker.unitY)"
      if markerKey != lastMarkerKey {
        lastMarkerKey = markerKey
        touchRingLayer.removeAllAnimations()
        let anim = CABasicAnimation(keyPath: "transform.scale")
        anim.fromValue = isPending ? 0.85 : 1.18
        anim.toValue = isPending ? 1.12 : 1.0
        anim.duration = isPending ? 0.55 : 0.22
        anim.autoreverses = isPending
        anim.repeatCount = isPending ? .infinity : 0
        anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        touchRingLayer.add(anim, forKey: "touchFeedback")
      }

      touchAXMarker.frame = rect
      touchAXMarker.isHidden = false
      touchAXMarker.setAccessibilityElement(true)
      touchAXMarker.setAccessibilityRole(.unknown)
      touchAXMarker.setAccessibilityIdentifier(
        isPending ? "device.touch.pending" : "device.touch.settled")
    } else {
      lastMarkerKey = nil
      touchRingLayer.removeAllAnimations()
      touchRingLayer.isHidden = true
      touchFillLayer.isHidden = true
      touchAXMarker.isHidden = true
    }
  }

  // MARK: - Pointer & Keyboard Translation

  private func handlePointerDown(at point: CGPoint) {
    pointerDragStart = point
    model.pointerMoved(to: point, rendered: surfaceContainer.bounds.size)
  }

  private func handlePointerDrag(to point: CGPoint) {
    model.pointerMoved(to: point, rendered: surfaceContainer.bounds.size)
  }

  private func handlePointerUp(at point: CGPoint) {
    guard let start = pointerDragStart, let frame = model.frame else { return }
    pointerDragStart = nil
    let rendered = surfaceContainer.bounds.size
    Task { @MainActor in
      await model.pointerEnded(start: start, end: point, rendered: rendered, frame: frame)
    }
  }

  private func handleSurfaceKeyDown(_ event: NSEvent) -> Bool {
    guard model.canSendInput, !recordingBusy else { return false }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let step = flags.contains(.shift) ? 0.1 : 0.02

    switch event.keyCode {
    case 126: // Up
      model.moveKeyboardPointer(dx: 0, dy: -step)
      return true
    case 125: // Down
      model.moveKeyboardPointer(dx: 0, dy: step)
      return true
    case 123: // Left
      model.moveKeyboardPointer(dx: -step, dy: 0)
      return true
    case 124: // Right
      model.moveKeyboardPointer(dx: step, dy: 0)
      return true
    case 53: // Escape
      model.cancelKeyboardSwipe()
      return true
    case 36, 49, 76: // Return, Space, Enter
      if flags.contains(.shift) {
        if model.keyboardPointer.anchor == nil {
          model.beginKeyboardSwipe()
        } else {
          Task { @MainActor in await model.sendKeyboardGesture(.swipe) }
        }
      } else {
        let gesture: DeviceGesture = flags.contains(.option) ? .longPress : .tap
        Task { @MainActor in await model.sendKeyboardGesture(gesture) }
      }
      return true
    default:
      return false
    }
  }
}

private final class DeviceInteractiveSurfaceView: NSView {
  var onFocusChanged: ((Bool) -> Void)?
  var onPointerDown: ((CGPoint) -> Void)?
  var onPointerDrag: ((CGPoint) -> Void)?
  var onPointerUp: ((CGPoint) -> Void)?
  var onKeyCommand: ((NSEvent) -> Bool)?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setAccessibilityElement(true)
    setAccessibilityIdentifier("device.screen.surface")
    setAccessibilityRole(.group)
  }

  required init?(coder: NSCoder) { nil }

  // The image and crosshair are display layers. Send pointer events to
  // the same surface that handles keyboard input and gesture coordinates.
  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { onFocusChanged?(true) }
    return ok
  }

  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok { onFocusChanged?(false) }
    return ok
  }

  override func mouseDown(with event: NSEvent) {
    unsafe window?.makeFirstResponder(self)
    let local = convert(event.locationInWindow, from: nil)
    onPointerDown?(local)
  }

  override func mouseDragged(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    onPointerDrag?(local)
  }

  override func mouseUp(with event: NSEvent) {
    let local = convert(event.locationInWindow, from: nil)
    onPointerUp?(local)
  }

  override func keyDown(with event: NSEvent) {
    if onKeyCommand?(event) == true { return }
    super.keyDown(with: event)
  }
}

private final class DeviceStaleBadgeView: NSView {
  private let iconView = NSImageView()
  private let label = NSTextField(labelWithString: "")

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.90).cgColor
    layer?.cornerRadius = 10

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.image = NSImage(
      systemSymbolName: "clock.badge.exclamationmark",
      accessibilityDescription: nil)
    iconView.contentTintColor = .white
    iconView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 10.5, weight: .semibold)
    iconView.setAccessibilityElement(false)

    label.translatesAutoresizingMaskIntoConstraints = false
    label.font = .systemFont(ofSize: 10.5, weight: .semibold)
    label.textColor = .white
    label.stringValue = deviceText("device.stale.badge")

    addSubview(iconView)
    addSubview(label)

    NSLayoutConstraint.activate([
      iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
      iconView.widthAnchor.constraint(equalToConstant: 12),
      iconView.heightAnchor.constraint(equalToConstant: 12),

      label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 4),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel(deviceText("device.stale.badge"))
    setAccessibilityIdentifier("device.stale.badge")
  }

  required init?(coder: NSCoder) { nil }

  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private struct DeviceHistoryLoadingView: View {
  var body: some View {
    ProgressView {
      Text("history.loading", tableName: "HistoryLocalizable")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .underPageBackgroundColor))
    .accessibilityIdentifier("device.history.loading")
  }
}

private struct DeviceEmptyStageView: View {
  var model: DeviceWorkspaceViewModel

  var body: some View {
    ContentUnavailableView {
      Label(deviceText("device.screen.empty.title"), systemImage: "iphone")
    } description: {
      Text(model.emptyMessage)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .underPageBackgroundColor))
    .accessibilityIdentifier("device.screen.empty")
  }
}
