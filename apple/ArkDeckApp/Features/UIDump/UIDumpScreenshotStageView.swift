import AppKit
import ArkDeckClientKit
import QuartzCore

/// Left column of the UI Dump workbench: a native AppKit `NSView` + `CALayer`
/// interactive screenshot stage with pinch-to-zoom, pan, Zoom to Fit / 100%,
/// crisp 1px wireframe overlays, live hover inspection badge, and pixel-exact
/// accessibility regions linked with the component tree.
final class UIDumpScreenshotStageViewController: NSViewController {
  private let model: UIDumpWorkspaceViewModel
  private var observations: [MainActorObservation] = []

  private let headerView = NSView()
  private let titleLabel = NSTextField(labelWithString: "")
  private let detailLabel = NSTextField(labelWithString: "")
  private let zoomReadoutLabel = NSTextField(labelWithString: "")
  private let fitButton = NSButton(title: "", target: nil, action: nil)
  private let actualSizeButton = NSButton(title: "", target: nil, action: nil)
  private let headerSeparator = NSBox()

  let stageView: UIDumpScreenshotStageView

  private let unverifiedBanner = NSView()
  private let unverifiedLabel = NSTextField(wrappingLabelWithString: "")
  private var unverifiedHeightConstraint: NSLayoutConstraint?

  init(model: UIDumpWorkspaceViewModel) {
    self.model = model
    self.stageView = UIDumpScreenshotStageView(model: model)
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

    configureHeader()
    configureUnverifiedBanner()

    stageView.translatesAutoresizingMaskIntoConstraints = false
    stageView.onZoomChanged = { [weak self] modeLabel in
      self?.zoomReadoutLabel.stringValue = modeLabel
    }

    root.addSubview(headerView)
    root.addSubview(headerSeparator)
    root.addSubview(stageView)
    root.addSubview(unverifiedBanner)

    let unverifiedZero = unverifiedBanner.heightAnchor.constraint(equalToConstant: 0)
    unverifiedZero.isActive = true
    unverifiedHeightConstraint = unverifiedZero

    NSLayoutConstraint.activate([
      headerView.topAnchor.constraint(equalTo: root.topAnchor),
      headerView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      headerView.heightAnchor.constraint(equalToConstant: 28),

      headerSeparator.topAnchor.constraint(equalTo: headerView.bottomAnchor),
      headerSeparator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      headerSeparator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      headerSeparator.heightAnchor.constraint(equalToConstant: 1),

      stageView.topAnchor.constraint(equalTo: headerSeparator.bottomAnchor),
      stageView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      stageView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      stageView.bottomAnchor.constraint(equalTo: unverifiedBanner.topAnchor),

      unverifiedBanner.leadingAnchor.constraint(equalTo: root.leadingAnchor),
      unverifiedBanner.trailingAnchor.constraint(equalTo: root.trailingAnchor),
      unverifiedBanner.bottomAnchor.constraint(equalTo: root.bottomAnchor),
    ])

    self.view = root
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    installObservers()
  }

  private func configureHeader() {
    headerView.translatesAutoresizingMaskIntoConstraints = false
    headerView.wantsLayer = true
    headerView.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.font = .systemFont(ofSize: 11, weight: .semibold)
    titleLabel.textColor = .labelColor
    titleLabel.stringValue = viewerText("viewer.pane.screenshot")
    titleLabel.setAccessibilityIdentifier("viewer.pane.screenshot")

    detailLabel.translatesAutoresizingMaskIntoConstraints = false
    detailLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    detailLabel.textColor = .systemOrange
    detailLabel.lineBreakMode = .byTruncatingTail

    zoomReadoutLabel.translatesAutoresizingMaskIntoConstraints = false
    zoomReadoutLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    zoomReadoutLabel.textColor = .secondaryLabelColor
    zoomReadoutLabel.alignment = .right
    zoomReadoutLabel.stringValue = viewerText("viewer.zoom.fit")
    zoomReadoutLabel.setAccessibilityIdentifier("viewer.zoom.readout")

    fitButton.translatesAutoresizingMaskIntoConstraints = false
    fitButton.title = viewerText("viewer.zoom.fit")
    fitButton.bezelStyle = .recessed
    fitButton.controlSize = .small
    fitButton.font = .systemFont(ofSize: 10.5, weight: .medium)
    fitButton.showsBorderOnlyWhileMouseInside = true
    fitButton.target = self
    fitButton.action = #selector(zoomToFitAction(_:))
    fitButton.toolTip = viewerText("viewer.zoom.fitTooltip")
    fitButton.setAccessibilityIdentifier("viewer.zoom.fit")

    actualSizeButton.translatesAutoresizingMaskIntoConstraints = false
    actualSizeButton.title = viewerText("viewer.zoom.actual")
    actualSizeButton.bezelStyle = .recessed
    actualSizeButton.controlSize = .small
    actualSizeButton.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    actualSizeButton.showsBorderOnlyWhileMouseInside = true
    actualSizeButton.target = self
    actualSizeButton.action = #selector(zoomToActualSizeAction(_:))
    actualSizeButton.toolTip = viewerText("viewer.zoom.actualTooltip")
    actualSizeButton.setAccessibilityIdentifier("viewer.zoom.actual")

    let controlsStack = NSStackView(views: [zoomReadoutLabel, fitButton, actualSizeButton])
    controlsStack.translatesAutoresizingMaskIntoConstraints = false
    controlsStack.orientation = .horizontal
    controlsStack.alignment = .centerY
    controlsStack.spacing = 4

    headerView.addSubview(titleLabel)
    headerView.addSubview(detailLabel)
    headerView.addSubview(controlsStack)

    headerSeparator.translatesAutoresizingMaskIntoConstraints = false
    headerSeparator.boxType = .separator

    NSLayoutConstraint.activate([
      titleLabel.leadingAnchor.constraint(equalTo: headerView.leadingAnchor, constant: 10),
      titleLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),

      detailLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
      detailLabel.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
      detailLabel.trailingAnchor.constraint(lessThanOrEqualTo: controlsStack.leadingAnchor, constant: -8),

      controlsStack.trailingAnchor.constraint(equalTo: headerView.trailingAnchor, constant: -8),
      controlsStack.centerYAnchor.constraint(equalTo: headerView.centerYAnchor),
    ])
  }

  private func configureUnverifiedBanner() {
    unverifiedBanner.translatesAutoresizingMaskIntoConstraints = false
    unverifiedBanner.isHidden = true

    unverifiedLabel.translatesAutoresizingMaskIntoConstraints = false
    unverifiedLabel.font = .systemFont(ofSize: 11)
    unverifiedLabel.textColor = .systemOrange
    unverifiedLabel.stringValue = viewerText("viewer.screenshot.unverifiedDetail")

    unverifiedBanner.addSubview(unverifiedLabel)
    NSLayoutConstraint.activate([
      unverifiedLabel.topAnchor.constraint(equalTo: unverifiedBanner.topAnchor, constant: 6),
      unverifiedLabel.leadingAnchor.constraint(equalTo: unverifiedBanner.leadingAnchor, constant: 10),
      unverifiedLabel.trailingAnchor.constraint(equalTo: unverifiedBanner.trailingAnchor, constant: -10),
      unverifiedLabel.bottomAnchor.constraint(equalTo: unverifiedBanner.bottomAnchor, constant: -6),
    ])
  }

  private func installObservers() {
    observations.append(MainActorObservation { [weak self] in
      guard let self else { return }
      let capture = self.model.capture
      let rootID = self.model.selectedRootIdentity
      let selectedID = self.model.selectedNodeIdentity
      let showBounds = self.model.showBounds

      if let capture {
        let verified = capture.coordinatesAreVerified
        self.detailLabel.stringValue = verified
          ? "\(capture.screenshotWidth)×\(capture.screenshotHeight)"
          : viewerText("viewer.pane.coordinatesUnverified")
        self.detailLabel.textColor = verified ? .secondaryLabelColor : .systemOrange
        self.unverifiedBanner.isHidden = verified
        self.unverifiedHeightConstraint?.isActive = verified
      } else {
        self.detailLabel.stringValue = ""
        self.unverifiedBanner.isHidden = true
        self.unverifiedHeightConstraint?.isActive = true
      }

      self.stageView.updateState(
        capture: capture,
        rootIdentity: rootID,
        selectedNodeIdentity: selectedID,
        showBounds: showBounds)
    })
  }

  @objc func zoomToFitAction(_ sender: Any?) {
    stageView.zoomToFit()
  }

  @objc func zoomToActualSizeAction(_ sender: Any?) {
    stageView.zoomToActualSize()
  }
}

/// Interactive AppKit `NSView` + `CALayer` screenshot inspection canvas.
///
/// Renders the device screenshot, batched 1px component wireframes, live hover
/// highlight + dimension badge, and selected node outline + corner tag on crisp
/// GPU layers, while publishing pixel-accurate `NSAccessibilityElement` children
/// for `viewer.screenshot.hitTest` and `viewer.screenshot.node.<id>`.
final class UIDumpScreenshotStageView: NSView {
  private let model: UIDumpWorkspaceViewModel

  var onZoomChanged: ((String) -> Void)?

  private var capture: ViewerCapture?
  private var captureJobID: String?
  private var cachedImage: CGImage?
  private var cachedScreenshotNodes: [ViewerNode] = []
  private var rootIdentity = ""
  private var selectedNodeIdentity: String?
  private var hoveredNodeIdentity: String?
  private var showBounds = false

  // Zoom & pan state
  private var isZoomToFit = true
  private var zoomScale: CGFloat = 1.0
  private var panOffset: CGPoint = .zero
  private var dragStartPoint: CGPoint?
  private var dragStartPanOffset: CGPoint = .zero
  private var didDragPan = false

  // Layers
  private let canvasContainerLayer = CALayer()
  private let imageLayer = CALayer()
  private let allBoundsLayer = CAShapeLayer()
  private let hoverBoundsLayer = CAShapeLayer()
  private let selectionBoundsLayer = CAShapeLayer()
  private let selectionBadge = BadgeOverlayController()
  private let hoverBadge = BadgeOverlayController()
  private let unavailableLabel = NSTextField(labelWithString: "")

  private var trackingAreaRef: NSTrackingArea?
  private var cachedAXChildren: [Any] = []
  private var needsAXRebuild = true

  private static let stageInset: CGFloat = 16
  private static let minimumZoom: CGFloat = 0.2
  private static let maximumZoom: CGFloat = 8.0

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }

  init(model: UIDumpWorkspaceViewModel) {
    self.model = model
    super.init(frame: .zero)
    setupLayers()
    setupUnavailableLabel()
    setAccessibilityElement(false)
    setAccessibilityRole(.group)
  }

  required init?(coder: NSCoder) { nil }

  private func setupLayers() {
    wantsLayer = true
    clipsToBounds = true
    layerContentsRedrawPolicy = .onSetNeedsDisplay

    guard let rootLayer = self.layer else { return }
    rootLayer.backgroundColor = NSColor.underPageBackgroundColor.cgColor

    canvasContainerLayer.masksToBounds = true
    canvasContainerLayer.shadowColor = NSColor.black.cgColor
    canvasContainerLayer.shadowOpacity = 0.14
    canvasContainerLayer.shadowRadius = 8
    canvasContainerLayer.shadowOffset = CGSize(width: 0, height: -2)
    rootLayer.addSublayer(canvasContainerLayer)

    imageLayer.contentsGravity = .resize
    imageLayer.minificationFilter = .trilinear
    imageLayer.magnificationFilter = .linear
    canvasContainerLayer.addSublayer(imageLayer)

    allBoundsLayer.fillColor = nil
    allBoundsLayer.lineWidth = 1.0
    allBoundsLayer.isHidden = true
    canvasContainerLayer.addSublayer(allBoundsLayer)

    hoverBoundsLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor
    hoverBoundsLayer.lineWidth = 1.0
    hoverBoundsLayer.lineDashPattern = [3, 2]
    hoverBoundsLayer.isHidden = true
    canvasContainerLayer.addSublayer(hoverBoundsLayer)

    selectionBoundsLayer.lineWidth = 2.0
    selectionBoundsLayer.isHidden = true
    canvasContainerLayer.addSublayer(selectionBoundsLayer)

    hoverBadge.layer.isHidden = true
    canvasContainerLayer.addSublayer(hoverBadge.layer)

    selectionBadge.layer.isHidden = true
    canvasContainerLayer.addSublayer(selectionBadge.layer)
  }

  private func setupUnavailableLabel() {
    unavailableLabel.translatesAutoresizingMaskIntoConstraints = false
    unavailableLabel.stringValue = viewerText("viewer.screenshot.unavailable")
    unavailableLabel.font = .systemFont(ofSize: 12, weight: .medium)
    unavailableLabel.textColor = .secondaryLabelColor
    unavailableLabel.isHidden = true
    addSubview(unavailableLabel)
    NSLayoutConstraint.activate([
      unavailableLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
      unavailableLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingAreaRef {
      removeTrackingArea(trackingAreaRef)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    trackingAreaRef = area
  }

  override func layout() {
    super.layout()
    relayoutCanvas(animated: false)
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    applyAppearanceColors()
  }

  func updateState(
    capture: ViewerCapture?,
    rootIdentity: String,
    selectedNodeIdentity: String?,
    showBounds: Bool
  ) {
    let captureChanged = capture?.identity.jobID != captureJobID
      || capture?.screenshotWidth != self.capture?.screenshotWidth
      || capture?.screenshotHeight != self.capture?.screenshotHeight
    let rootChanged = rootIdentity != self.rootIdentity
    let selectionChanged = selectedNodeIdentity != self.selectedNodeIdentity
    let boundsVisibilityChanged = showBounds != self.showBounds

    self.capture = capture
    self.rootIdentity = rootIdentity
    self.selectedNodeIdentity = selectedNodeIdentity
    self.showBounds = showBounds

    if captureChanged {
      captureJobID = capture?.identity.jobID
      hoveredNodeIdentity = nil
      if let data = capture?.screenshotData,
        let nsImage = NSImage(data: data),
        let cgImage = unsafe nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
      {
        cachedImage = cgImage
        imageLayer.contents = cgImage
        unavailableLabel.isHidden = true
        canvasContainerLayer.isHidden = false
      } else {
        cachedImage = nil
        imageLayer.contents = nil
        unavailableLabel.isHidden = (capture == nil)
        canvasContainerLayer.isHidden = true
      }
      isZoomToFit = true
      panOffset = .zero
      notifyZoomChanged()
    }

    if captureChanged || rootChanged {
      cachedScreenshotNodes = capture.map { model.screenshotNodes($0) } ?? []
      needsAXRebuild = true
    } else if selectionChanged {
      needsAXRebuild = true
    }

    if captureChanged || rootChanged || selectionChanged || boundsVisibilityChanged {
      relayoutCanvas(animated: false)
    }
  }

  func zoomToFit() {
    isZoomToFit = true
    panOffset = .zero
    relayoutCanvas(animated: false)
    notifyZoomChanged()
  }

  func zoomToActualSize() {
    guard capture != nil else { return }
    let backingScale = unsafe window?.backingScaleFactor ?? 2.0
    isZoomToFit = false
    // 100% pixel-aligned: 1 device pixel == 1 screen pixel (1 / backingScale pt)
    zoomScale = max(Self.minimumZoom, min(Self.maximumZoom, 1.0 / backingScale))
    panOffset = .zero
    relayoutCanvas(animated: false)
    notifyZoomChanged()
  }

  private func effectiveScale(for capture: ViewerCapture) -> CGFloat {
    let imgW = CGFloat(max(1, capture.screenshotWidth))
    let imgH = CGFloat(max(1, capture.screenshotHeight))
    let availW = max(1, bounds.width - Self.stageInset * 2)
    let availH = max(1, bounds.height - Self.stageInset * 2)
    let fitScale = min(availW / imgW, availH / imgH)
    if isZoomToFit {
      return max(0.05, fitScale)
    }
    return max(Self.minimumZoom, min(Self.maximumZoom, zoomScale))
  }

  private func renderedImageRect(for capture: ViewerCapture) -> CGRect {
    let scale = effectiveScale(for: capture)
    let width = max(1, CGFloat(capture.screenshotWidth) * scale)
    let height = max(1, CGFloat(capture.screenshotHeight) * scale)
    let centeredX = (bounds.width - width) / 2
    let centeredY = (bounds.height - height) / 2
    if isZoomToFit {
      return CGRect(x: centeredX, y: centeredY, width: width, height: height).integral
    }
    return CGRect(
      x: centeredX + panOffset.x,
      y: centeredY + panOffset.y,
      width: width,
      height: height)
  }

  private func relayoutCanvas(animated: Bool) {
    applyAppearanceColors()
    guard let capture, cachedImage != nil else {
      canvasContainerLayer.isHidden = true
      needsAXRebuild = true
      return
    }
    canvasContainerLayer.isHidden = false
    let rect = renderedImageRect(for: capture)
    let scale = effectiveScale(for: capture)

    CATransaction.begin()
    CATransaction.setDisableActions(!animated)

    canvasContainerLayer.frame = rect
    imageLayer.frame = CGRect(origin: .zero, size: rect.size)
    // Switch to crisp nearest-neighbor pixel grid when zoomed in >= 1.5x
    imageLayer.magnificationFilter = scale >= 1.5 ? .nearest : .linear

    let backingScale = unsafe window?.backingScaleFactor ?? 2.0
    let hairline = 1.0 / max(1.0, backingScale)
    allBoundsLayer.frame = imageLayer.bounds
    allBoundsLayer.lineWidth = max(1.0, hairline)
    hoverBoundsLayer.frame = imageLayer.bounds
    hoverBoundsLayer.lineWidth = max(1.0, hairline)
    selectionBoundsLayer.frame = imageLayer.bounds
    selectionBoundsLayer.lineWidth = 2.0

    updateOverlayPaths(capture: capture, contentSize: rect.size)

    CATransaction.commit()
    needsAXRebuild = true
    unsafe NSAccessibility.post(element: self, notification: .layoutChanged)
  }

  private func applyAppearanceColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      layer?.backgroundColor = NSColor.underPageBackgroundColor.cgColor
      allBoundsLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.35).cgColor
      hoverBoundsLayer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
      hoverBoundsLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.06).cgColor
      selectionBoundsLayer.strokeColor = NSColor.controlAccentColor.cgColor
      selectionBoundsLayer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor
      selectionBadge.updateAppearance(isSelection: true)
      hoverBadge.updateAppearance(isSelection: false)
    }
  }

  private func updateOverlayPaths(capture: ViewerCapture, contentSize: CGSize) {
    guard capture.coordinatesAreVerified else {
      allBoundsLayer.isHidden = true
      hoverBoundsLayer.isHidden = true
      selectionBoundsLayer.isHidden = true
      hoverBadge.layer.isHidden = true
      selectionBadge.layer.isHidden = true
      return
    }

    // 1. Optional all-node wireframes (batched in a single CGPath)
    if showBounds {
      let path = CGMutablePath()
      for node in cachedScreenshotNodes where node.identity != selectedNodeIdentity {
        if let rect = mappedRect(for: node, in: capture, contentSize: contentSize) {
          path.addRect(rect.insetBy(dx: 0.5, dy: 0.5))
        }
      }
      allBoundsLayer.path = path
      allBoundsLayer.isHidden = false
    } else {
      allBoundsLayer.path = nil
      allBoundsLayer.isHidden = true
    }

    // 2. Hover wireframe + floating dimension pill
    updateHoverOverlay(capture: capture, contentSize: contentSize)

    // 3. Selected node outline + corner tag
    if let selectedID = selectedNodeIdentity,
      let selectedNode = capture.node(identity: selectedID),
      let rect = mappedRect(for: selectedNode, in: capture, contentSize: contentSize)
    {
      selectionBoundsLayer.path = unsafe CGPath(rect: rect.insetBy(dx: 1.0, dy: 1.0), transform: nil)
      selectionBoundsLayer.isHidden = false
      let dims = selectedNode.bounds.map { " · \($0.width)×\($0.height)" } ?? ""
      let badgeText = "#\(selectedNode.deviceID ?? "—") \(selectedNode.type)\(dims)"
      selectionBadge.configure(
        text: badgeText,
        anchorRect: rect,
        containerSize: contentSize,
        isSelection: true,
        contentsScale: unsafe window?.backingScaleFactor ?? 2.0)
      selectionBadge.layer.isHidden = false
    } else {
      selectionBoundsLayer.isHidden = true
      selectionBadge.layer.isHidden = true
    }
  }

  private func mappedRect(
    for node: ViewerNode,
    in capture: ViewerCapture,
    contentSize: CGSize
  ) -> CGRect? {
    guard let bounds = ViewerScreenshotMapping.visibleBounds(of: node, in: capture),
      capture.screenshotWidth > 0, capture.screenshotHeight > 0
    else { return nil }
    let scaleX = contentSize.width / CGFloat(capture.screenshotWidth)
    let scaleY = contentSize.height / CGFloat(capture.screenshotHeight)
    return CGRect(
      x: CGFloat(bounds.x) * scaleX,
      y: CGFloat(bounds.y) * scaleY,
      width: max(1, CGFloat(bounds.width) * scaleX),
      height: max(1, CGFloat(bounds.height) * scaleY))
  }

  private func notifyZoomChanged() {
    guard let capture else {
      onZoomChanged?(viewerText("viewer.zoom.fit"))
      return
    }
    if isZoomToFit {
      onZoomChanged?(viewerText("viewer.zoom.fit"))
    } else {
      let backingScale = unsafe window?.backingScaleFactor ?? 2.0
      let pixelPercent = Int((effectiveScale(for: capture) * backingScale * 100).rounded())
      onZoomChanged?("\(pixelPercent)%")
    }
  }

  // MARK: - Pointer, Trackpad Pinch/Pan & Keyboard

  override func magnify(with event: NSEvent) {
    guard let capture else { return }
    let currentScale = effectiveScale(for: capture)
    let nextScale = max(
      Self.minimumZoom,
      min(Self.maximumZoom, currentScale * (1.0 + event.magnification)))
    let cursor = convert(event.locationInWindow, from: nil)
    let oldRect = renderedImageRect(for: capture)
    let relX = (cursor.x - oldRect.midX) / max(1, currentScale)
    let relY = (cursor.y - oldRect.midY) / max(1, currentScale)

    isZoomToFit = false
    zoomScale = nextScale

    let newWidth = CGFloat(capture.screenshotWidth) * nextScale
    let newHeight = CGFloat(capture.screenshotHeight) * nextScale
    let centeredMidX = bounds.width / 2
    let centeredMidY = bounds.height / 2
    panOffset = CGPoint(
      x: cursor.x - relX * nextScale - centeredMidX,
      y: cursor.y - relY * nextScale - centeredMidY)
    clampPanOffset(contentSize: CGSize(width: newWidth, height: newHeight))

    relayoutCanvas(animated: false)
    notifyZoomChanged()
  }

  override func scrollWheel(with event: NSEvent) {
    guard let capture, !isZoomToFit else {
      super.scrollWheel(with: event)
      return
    }
    if event.modifierFlags.contains(.option) {
      let factor = 1.0 + event.scrollingDeltaY * 0.01
      let nextScale = max(
        Self.minimumZoom,
        min(Self.maximumZoom, effectiveScale(for: capture) * factor))
      zoomScale = nextScale
      relayoutCanvas(animated: false)
      notifyZoomChanged()
      return
    }
    panOffset.x += event.scrollingDeltaX
    panOffset.y += event.scrollingDeltaY
    let scale = effectiveScale(for: capture)
    clampPanOffset(contentSize: CGSize(
      width: CGFloat(capture.screenshotWidth) * scale,
      height: CGFloat(capture.screenshotHeight) * scale))
    relayoutCanvas(animated: false)
  }

  override func mouseMoved(with event: NSEvent) {
    guard let capture, capture.coordinatesAreVerified else { return }
    let point = convert(event.locationInWindow, from: nil)
    let rect = renderedImageRect(for: capture)
    guard rect.contains(point) else {
      setHoveredNode(nil)
      return
    }
    let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
    let sx = Double(local.x / rect.width) * Double(capture.screenshotWidth)
    let sy = Double(local.y / rect.height) * Double(capture.screenshotHeight)
    let hit = ViewerHitTesting.node(
      in: capture,
      rootIdentity: rootIdentity,
      x: sx,
      y: sy)
    setHoveredNode(hit?.identity)
  }

  override func mouseExited(with event: NSEvent) {
    setHoveredNode(nil)
  }

  override func mouseDown(with event: NSEvent) {
    unsafe window?.makeFirstResponder(self)
    dragStartPoint = convert(event.locationInWindow, from: nil)
    dragStartPanOffset = panOffset
    didDragPan = false
  }

  override func mouseDragged(with event: NSEvent) {
    guard let start = dragStartPoint, !isZoomToFit, let capture else { return }
    let current = convert(event.locationInWindow, from: nil)
    let dx = current.x - start.x
    let dy = current.y - start.y
    if hypot(dx, dy) > 4 {
      didDragPan = true
      panOffset = CGPoint(x: dragStartPanOffset.x + dx, y: dragStartPanOffset.y + dy)
      let scale = effectiveScale(for: capture)
      clampPanOffset(contentSize: CGSize(
        width: CGFloat(capture.screenshotWidth) * scale,
        height: CGFloat(capture.screenshotHeight) * scale))
      relayoutCanvas(animated: false)
    }
  }

  override func mouseUp(with event: NSEvent) {
    defer {
      dragStartPoint = nil
      didDragPan = false
    }
    guard !didDragPan, let capture, capture.coordinatesAreVerified else { return }
    let point = convert(event.locationInWindow, from: nil)
    let rect = renderedImageRect(for: capture)
    guard rect.contains(point) else { return }
    let local = CGPoint(x: point.x - rect.minX, y: point.y - rect.minY)
    model.select(in: capture, at: local, renderedSize: rect.size)
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    guard unsafe window?.firstResponder === self else {
      return super.performKeyEquivalent(with: event)
    }
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard let chars = event.charactersIgnoringModifiers else {
      return super.performKeyEquivalent(with: event)
    }
    if flags == .command && chars == "0" {
      zoomToFit()
      return true
    }
    if flags == .command && chars == "1" {
      zoomToActualSize()
      return true
    }
    if flags == .command && (chars == "+" || chars == "=") {
      stepZoom(factor: 1.25)
      return true
    }
    if flags == .command && chars == "-" {
      stepZoom(factor: 0.8)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

  override func keyDown(with event: NSEvent) {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    guard flags.isEmpty, let chars = event.charactersIgnoringModifiers else {
      super.keyDown(with: event)
      return
    }
    switch chars {
    case "0": zoomToFit()
    case "1": zoomToActualSize()
    case "+", "=": stepZoom(factor: 1.25)
    case "-": stepZoom(factor: 0.8)
    default: super.keyDown(with: event)
    }
  }

  private func stepZoom(factor: CGFloat) {
    guard let capture else { return }
    let next = max(Self.minimumZoom, min(Self.maximumZoom, effectiveScale(for: capture) * factor))
    isZoomToFit = false
    zoomScale = next
    relayoutCanvas(animated: false)
    notifyZoomChanged()
  }

  private func clampPanOffset(contentSize: CGSize) {
    let limitX = max(80, contentSize.width / 2)
    let limitY = max(80, contentSize.height / 2)
    panOffset.x = min(limitX, max(-limitX, panOffset.x))
    panOffset.y = min(limitY, max(-limitY, panOffset.y))
  }

  private func updateHoverOverlay(capture: ViewerCapture, contentSize: CGSize) {
    guard capture.coordinatesAreVerified else {
      hoverBoundsLayer.isHidden = true
      hoverBadge.layer.isHidden = true
      return
    }
    if let hoveredID = hoveredNodeIdentity,
      hoveredID != selectedNodeIdentity,
      let hoveredNode = capture.node(identity: hoveredID),
      let rect = mappedRect(for: hoveredNode, in: capture, contentSize: contentSize)
    {
      hoverBoundsLayer.path = unsafe CGPath(rect: rect.insetBy(dx: 0.5, dy: 0.5), transform: nil)
      hoverBoundsLayer.isHidden = false
      let dims = hoveredNode.bounds.map { " · \($0.width)×\($0.height)" } ?? ""
      let badgeText = "#\(hoveredNode.deviceID ?? "—") \(hoveredNode.type)\(dims)"
      hoverBadge.configure(
        text: badgeText,
        anchorRect: rect,
        containerSize: contentSize,
        isSelection: false,
        contentsScale: unsafe window?.backingScaleFactor ?? 2.0)
      hoverBadge.layer.isHidden = false
    } else {
      hoverBoundsLayer.isHidden = true
      hoverBadge.layer.isHidden = true
    }
  }

  private func setHoveredNode(_ identity: String?) {
    guard hoveredNodeIdentity != identity else { return }
    hoveredNodeIdentity = identity
    guard let capture else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    updateHoverOverlay(capture: capture, contentSize: renderedImageRect(for: capture).size)
    CATransaction.commit()
  }

  // MARK: - Accessibility Children (Pixel-Exact HitTest & Component Regions)

  override func accessibilityChildren() -> [Any]? {
    if needsAXRebuild {
      rebuildAccessibilityChildren()
    }
    return cachedAXChildren
  }

  private func rebuildAccessibilityChildren() {
    needsAXRebuild = false
    guard let capture, capture.coordinatesAreVerified, cachedImage != nil else {
      cachedAXChildren = unavailableLabel.isHidden ? [] : [unavailableLabel]
      return
    }

    let imageRectInView = renderedImageRect(for: capture)
    let imageRectOnScreen = unsafe NSAccessibility.screenRect(fromView: self, rect: imageRectInView)

    var elements: [Any] = []

    let hitElement = NSAccessibilityElement()
    hitElement.setAccessibilityParent(self)
    hitElement.setAccessibilityRole(.group)
    hitElement.setAccessibilityIdentifier("viewer.screenshot.hitTest")
    hitElement.setAccessibilityLabel(viewerText("viewer.screenshot.selectLabel"))
    hitElement.setAccessibilityHelp(viewerText("viewer.screenshot.selectHint"))
    hitElement.setAccessibilityFrame(imageRectOnScreen)
    elements.append(hitElement)

    for node in cachedScreenshotNodes {
      guard let localNodeRect = mappedRect(
        for: node,
        in: capture,
        contentSize: imageRectInView.size)
      else { continue }
      let viewRect = CGRect(
        x: imageRectInView.minX + localNodeRect.minX,
        y: imageRectInView.minY + localNodeRect.minY,
        width: localNodeRect.width,
        height: localNodeRect.height)
      let screenRect = unsafe NSAccessibility.screenRect(fromView: self, rect: viewRect)
      let isSelected = node.identity == selectedNodeIdentity
      let nodeElement = ScreenshotNodeAXElement(
        parent: self,
        nodeIdentity: node.identity,
        label: model.nodeTitle(node.identity) ?? node.type,
        isSelected: isSelected,
        frame: screenRect,
        onSelect: { [weak model] in model?.select(node.identity) })
      elements.append(nodeElement)
    }

    cachedAXChildren = elements
  }
}

private nonisolated final class ScreenshotNodeAXElement: NSAccessibilityElement {
  private let onSelect: @MainActor @Sendable () -> Void

  init(
    parent: NSView,
    nodeIdentity: String,
    label: String,
    isSelected: Bool,
    frame: NSRect,
    onSelect: @escaping @MainActor @Sendable () -> Void
  ) {
    self.onSelect = onSelect
    super.init()
    setAccessibilityParent(parent)
    setAccessibilityRole(.button)
    setAccessibilityIdentifier("viewer.screenshot.node.\(nodeIdentity)")
    setAccessibilityLabel(label)
    setAccessibilitySelected(isSelected)
    setAccessibilityFrame(frame)
  }

  override func accessibilityPerformPress() -> Bool {
    let action = onSelect
    MainActor.assumeIsolated {
      action()
    }
    return true
  }
}

/// Crisp GPU-rendered corner tag showing component ID, type, and dimensions.
private final class BadgeOverlayController {
  let layer = CALayer()
  private let textLayer = CATextLayer()

  init() {
    layer.cornerRadius = 3
    layer.masksToBounds = true
    textLayer.alignmentMode = .left
    textLayer.truncationMode = .end
    layer.addSublayer(textLayer)
  }

  func updateAppearance(isSelection: Bool) {
    if isSelection {
      layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.92).cgColor
      layer.borderWidth = 0
      textLayer.foregroundColor = NSColor.white.cgColor
    } else {
      layer.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.92).cgColor
      layer.borderColor = NSColor.separatorColor.cgColor
      layer.borderWidth = 1
      textLayer.foregroundColor = NSColor.labelColor.cgColor
    }
  }

  func configure(
    text: String,
    anchorRect: CGRect,
    containerSize: CGSize,
    isSelection: Bool,
    contentsScale: CGFloat
  ) {
    let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
    let measured = (text as NSString).size(withAttributes: [.font: font])
    let padH: CGFloat = 5
    let padV: CGFloat = 2
    let badgeWidth = min(max(44, ceil(measured.width) + padH * 2), max(44, containerSize.width - 8))
    let badgeHeight = ceil(measured.height) + padV * 2

    let preferTrailing = anchorRect.midX > containerSize.width / 2
    var x = preferTrailing ? (anchorRect.maxX - badgeWidth) : anchorRect.minX
    x = max(2, min(containerSize.width - badgeWidth - 2, x))
    let y = anchorRect.minY >= badgeHeight + 4
      ? (anchorRect.minY - badgeHeight - 2)
      : min(containerSize.height - badgeHeight - 2, anchorRect.minY + 3)

    layer.contentsScale = contentsScale
    layer.frame = CGRect(x: x, y: y, width: badgeWidth, height: badgeHeight).integral
    updateAppearance(isSelection: isSelection)

    textLayer.contentsScale = contentsScale
    textLayer.font = font
    textLayer.fontSize = 10
    textLayer.string = text
    textLayer.frame = CGRect(
      x: padH,
      y: padV,
      width: badgeWidth - padH * 2,
      height: badgeHeight - padV * 2)
  }
}
