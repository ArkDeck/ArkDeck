import AppKit
import ArkDeckClientKit
import Foundation
import QuartzCore

/// Xcode Scheme-inspired native AppKit toolbar status capsule.
///
/// Displays the active adopted/selected device, connection & trust indicator,
/// HDC daemon health dot, and a crisp pop-up menu to inspect devices, switch
/// the Overview target scope, or jump to HDC diagnostics.
final class DeviceStatusCapsuleControl: NSControl {
  private let shell: ArkDeckShellController
  private var observation: MainActorObservation?

  private let backgroundLayer = CALayer()
  private let contentStack = NSStackView()
  private let statusDot = NSView()
  private let deviceIcon = NSImageView()
  private let primaryLabel = NSTextField(labelWithString: "")
  private let stateBadgeLabel = NSTextField(labelWithString: "")
  private let separatorRule = NSView()
  private let hdcDot = NSView()
  private let hdcLabel = NSTextField(labelWithString: "")
  private let chevronIcon = NSImageView()

  private var isHovered = false
  private var isPressed = false
  private var trackingArea: NSTrackingArea?

  init(shell: ArkDeckShellController) {
    self.shell = shell
    super.init(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
    setupView()
    startObserving()
  }

  required init?(coder: NSCoder) { nil }

  deinit {
    observation?.cancel()
  }

  override var intrinsicContentSize: NSSize {
    let fitted = contentStack.fittingSize
    return NSSize(width: min(max(fitted.width + 20, 210), 420), height: 26)
  }

  private func setupView() {
    wantsLayer = true
    translatesAutoresizingMaskIntoConstraints = false
    setContentHuggingPriority(.defaultLow, for: .horizontal)
    setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    layer?.cornerRadius = 6
    layer?.masksToBounds = true
    layer?.borderWidth = 1

    statusDot.translatesAutoresizingMaskIntoConstraints = false
    statusDot.wantsLayer = true
    statusDot.layer?.cornerRadius = 3.5
    NSLayoutConstraint.activate([
      statusDot.widthAnchor.constraint(equalToConstant: 7),
      statusDot.heightAnchor.constraint(equalToConstant: 7),
    ])

    deviceIcon.translatesAutoresizingMaskIntoConstraints = false
    deviceIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
    deviceIcon.image = NSImage(systemSymbolName: "iphone", accessibilityDescription: nil)
    deviceIcon.contentTintColor = .secondaryLabelColor
    NSLayoutConstraint.activate([
      deviceIcon.widthAnchor.constraint(equalToConstant: 13),
      deviceIcon.heightAnchor.constraint(equalToConstant: 13),
    ])

    primaryLabel.font = .systemFont(ofSize: 12, weight: .medium)
    primaryLabel.textColor = .labelColor
    primaryLabel.lineBreakMode = .byTruncatingMiddle
    primaryLabel.maximumNumberOfLines = 1
    primaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    stateBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
    stateBadgeLabel.textColor = .secondaryLabelColor
    stateBadgeLabel.lineBreakMode = .byTruncatingTail
    stateBadgeLabel.maximumNumberOfLines = 1
    stateBadgeLabel.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

    separatorRule.translatesAutoresizingMaskIntoConstraints = false
    separatorRule.wantsLayer = true
    NSLayoutConstraint.activate([
      separatorRule.widthAnchor.constraint(equalToConstant: 1),
      separatorRule.heightAnchor.constraint(equalToConstant: 12),
    ])

    hdcDot.translatesAutoresizingMaskIntoConstraints = false
    hdcDot.wantsLayer = true
    hdcDot.layer?.cornerRadius = 3
    NSLayoutConstraint.activate([
      hdcDot.widthAnchor.constraint(equalToConstant: 6),
      hdcDot.heightAnchor.constraint(equalToConstant: 6),
    ])

    hdcLabel.font = .systemFont(ofSize: 11, weight: .regular)
    hdcLabel.textColor = .secondaryLabelColor
    hdcLabel.lineBreakMode = .byClipping
    hdcLabel.maximumNumberOfLines = 1
    hdcLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

    chevronIcon.translatesAutoresizingMaskIntoConstraints = false
    chevronIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
    chevronIcon.image = NSImage(
      systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)
    chevronIcon.contentTintColor = .tertiaryLabelColor
    NSLayoutConstraint.activate([
      chevronIcon.widthAnchor.constraint(equalToConstant: 10),
      chevronIcon.heightAnchor.constraint(equalToConstant: 12),
    ])

    contentStack.orientation = .horizontal
    contentStack.alignment = .centerY
    contentStack.spacing = 6
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(statusDot)
    contentStack.addArrangedSubview(deviceIcon)
    contentStack.addArrangedSubview(primaryLabel)
    contentStack.addArrangedSubview(stateBadgeLabel)
    contentStack.addArrangedSubview(separatorRule)
    contentStack.addArrangedSubview(hdcDot)
    contentStack.addArrangedSubview(hdcLabel)
    contentStack.addArrangedSubview(chevronIcon)

    addSubview(contentStack)
    NSLayoutConstraint.activate([
      heightAnchor.constraint(equalToConstant: 26),
      contentStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
      contentStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
      contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
    ])

    setAccessibilityElement(true)
    setAccessibilityRole(.popUpButton)
    setAccessibilityIdentifier("app.toolbar.deviceStatusCapsule")
    setAccessibilityLabel(String(localized: "app.toolbar.deviceCapsule.label"))
    updateChromeColors()
  }

  private func startObserving() {
    observation = MainActorObservation { [weak self] in
      self?.refreshContent()
    }
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
      owner: self,
      userInfo: nil)
    addTrackingArea(area)
    trackingArea = area
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateChromeColors()
  }

  override func mouseEntered(with event: NSEvent) {
    isHovered = true
    updateChromeColors()
  }

  override func mouseExited(with event: NSEvent) {
    isHovered = false
    isPressed = false
    updateChromeColors()
  }

  override func mouseDown(with event: NSEvent) {
    isPressed = true
    updateChromeColors()
    presentMenu()
    isPressed = false
    updateChromeColors()
  }

  override func accessibilityPerformPress() -> Bool {
    presentMenu()
    return true
  }

  private func updateChromeColors() {
    effectiveAppearance.performAsCurrentDrawingAppearance {
      let fill: NSColor
      if isPressed {
        fill = NSColor.controlAccentColor.withAlphaComponent(0.14)
      } else if isHovered {
        fill = NSColor.labelColor.withAlphaComponent(0.07)
      } else {
        fill = NSColor.controlBackgroundColor.withAlphaComponent(0.65)
      }
      layer?.backgroundColor = fill.cgColor
      layer?.borderColor = NSColor.separatorColor.cgColor
      separatorRule.layer?.backgroundColor = NSColor.separatorColor.cgColor
    }
  }

  private func refreshContent() {
    let deviceList = shell.models.deviceList
    let observation = deviceList.presentation
    let selectedTargetID = shell.models.hasInitializedOverviewCapabilities
      ? shell.models.overviewSelectedTargetID : nil

    let activeCandidate = resolveActiveCandidate(
      in: observation,
      selectedTargetID: selectedTargetID,
      selection: shell.selection)

    let primaryText: String
    let stateText: String
    let dotColor: NSColor
    let iconName: String

    switch observation.availability {
    case .checking:
      primaryText = String(localized: "app.toolbar.deviceCapsule.checking")
      stateText = ""
      dotColor = .tertiaryLabelColor
      iconName = "antenna.radiowaves.left.and.right"
    case .unavailable:
      primaryText = String(localized: "app.toolbar.deviceCapsule.unavailable")
      stateText = ""
      dotColor = .systemOrange
      iconName = "antenna.radiowaves.left.and.right.slash"
    case .available:
      if let candidate = activeCandidate {
        primaryText = deviceList.displayName(for: candidate)
        let summary = candidateStateSummary(candidate)
        let extraCount = observation.candidates.count > 1 ? " (+\(observation.candidates.count - 1))" : ""
        stateText = summary.text + extraCount
        dotColor = summary.color
        iconName = "iphone"
      } else {
        primaryText = String(localized: "app.toolbar.deviceCapsule.noDevice")
        stateText = ""
        dotColor = .tertiaryLabelColor
        iconName = "iphone.slash"
      }
    }

    primaryLabel.stringValue = primaryText
    stateBadgeLabel.stringValue = stateText
    stateBadgeLabel.isHidden = stateText.isEmpty
    deviceIcon.image = NSImage(systemSymbolName: iconName, accessibilityDescription: nil)

    let hdcStatus = resolveHDCHealth()
    hdcLabel.stringValue = hdcStatus.label

    effectiveAppearance.performAsCurrentDrawingAppearance {
      statusDot.layer?.backgroundColor = dotColor.cgColor
      hdcDot.layer?.backgroundColor = hdcStatus.color.cgColor
    }

    let axParts = [primaryText, stateText, hdcStatus.label].filter { !$0.isEmpty }
    setAccessibilityValue(axParts.joined(separator: " · "))
    invalidateIntrinsicContentSize()
  }

  private func resolveActiveCandidate(
    in observation: DeviceListPresentation,
    selectedTargetID: String?,
    selection: ShellSelection
  ) -> DeviceCandidatePresentation? {
    if case .device(let connectKey) = selection,
      let matching = observation.candidates.first(where: { $0.connectKey == connectKey })
    {
      return matching
    }
    if let selectedTargetID,
      let matching = observation.candidates.first(where: { $0.adoptedTargetID == selectedTargetID })
    {
      return matching
    }
    return observation.candidates.first(where: { $0.isAdopted && $0.state == "Connected" })
      ?? observation.candidates.first(where: { $0.state == "Connected" })
      ?? observation.candidates.first
  }

  private func candidateStateSummary(_ candidate: DeviceCandidatePresentation) -> (text: String, color: NSColor) {
    if candidate.stateObservationHealth == .stale {
      return (deviceString("device.state.needsRecheck"), .systemOrange)
    }
    switch candidate.state {
    case "Connected":
      let key = candidate.isAdopted ? "device.state.ready" : "device.state.authorizedUnadopted"
      return (deviceString(key), .systemGreen)
    case "Unauthorized":
      return (deviceString("device.state.needsTrust"), .systemOrange)
    case "Offline":
      return (deviceString("device.state.offline"), .secondaryLabelColor)
    default:
      return (candidate.state, .secondaryLabelColor)
    }
  }

  private func resolveHDCHealth() -> (label: String, color: NSColor) {
    guard shell.models.hasInitializedHDCDiagnostics else {
      return (String(localized: "app.toolbar.deviceCapsule.hdcChecking"), .tertiaryLabelColor)
    }
    let diagnostics = shell.models.hdcDiagnosticsPresentation
    if diagnostics.keyAccessError != nil || diagnostics.criticalGateMessage != nil
      || diagnostics.tcpUnprotectedWarning != nil || diagnostics.authorization != .ready
    {
      return (String(localized: "app.toolbar.deviceCapsule.hdcAttention"), .systemOrange)
    }
    switch diagnostics.serverHealth {
    case .healthy:
      return (String(localized: "app.toolbar.deviceCapsule.hdcHealthy"), .systemGreen)
    case .unknown:
      // The commandless identity check establishes ownership only. It does
      // not start a health probe, so "Checking" must not stay up forever.
      if shell.models.isHDCDiagnosticsRefreshing {
        return (String(localized: "app.toolbar.deviceCapsule.hdcChecking"), .tertiaryLabelColor)
      }
      if diagnostics.ownership == .arkDeckManaged {
        return (String(localized: "app.toolbar.deviceCapsule.hdcManaged"), .secondaryLabelColor)
      }
      return (String(localized: "app.toolbar.deviceCapsule.hdcUnverified"), .secondaryLabelColor)
    case .unavailable:
      return (String(localized: "app.toolbar.deviceCapsule.hdcAttention"), .systemOrange)
    }
  }

  private func presentMenu() {
    let menu = NSMenu(title: String(localized: "app.toolbar.deviceCapsule.label"))
    let deviceList = shell.models.deviceList
    let observation = deviceList.presentation

    if observation.availability == .available, !observation.candidates.isEmpty {
      for candidate in observation.candidates {
        let name = deviceList.displayName(for: candidate)
        let state = candidateStateSummary(candidate)
        let title = "\(name) — \(state.text)"
        let item = NSMenuItem(
          title: title,
          action: #selector(selectDeviceFromMenu(_:)),
          keyEquivalent: "")
        item.target = self
        item.representedObject = candidate.connectKey
        if case .device(candidate.connectKey) = shell.selection {
          item.state = .on
        } else if shell.models.hasInitializedOverviewCapabilities,
          let targetID = candidate.adoptedTargetID,
          shell.models.overviewSelectedTargetID == targetID
        {
          item.state = .on
        }
        if let symbol = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil) {
          let config = NSImage.SymbolConfiguration(pointSize: 8, weight: .regular)
            .applying(NSImage.SymbolConfiguration(hierarchicalColor: state.color))
          item.image = symbol.withSymbolConfiguration(config)
        }
        menu.addItem(item)
      }
      menu.addItem(.separator())
    } else {
      let empty = NSMenuItem(
        title: String(localized: "app.toolbar.deviceCapsule.noDevice"),
        action: nil,
        keyEquivalent: "")
      empty.isEnabled = false
      menu.addItem(empty)
      menu.addItem(.separator())
    }

    let overviewItem = NSMenuItem(
      title: String(localized: "app.toolbar.deviceCapsule.openOverview"),
      action: #selector(openOverviewFromMenu),
      keyEquivalent: "")
    overviewItem.target = self
    menu.addItem(overviewItem)

    let refreshItem = NSMenuItem(
      title: String(localized: "app.toolbar.deviceCapsule.refreshDevices"),
      action: #selector(refreshDevicesFromMenu),
      keyEquivalent: "")
    refreshItem.target = self
    refreshItem.isEnabled = !deviceList.isRefreshing
    menu.addItem(refreshItem)

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 4), in: self)
  }

  @objc private func selectDeviceFromMenu(_ sender: NSMenuItem) {
    guard let connectKey = sender.representedObject as? String else { return }
    if let candidate = shell.models.deviceList.candidate(forConnectKey: connectKey),
      let targetID = candidate.adoptedTargetID,
      shell.selectedNavigationItem == .overview,
      shell.models.hasInitializedOverviewCapabilities
    {
      shell.models.selectOverviewTarget(id: targetID)
      return
    }
    shell.select(.device(connectKey: connectKey))
  }

  @objc private func openOverviewFromMenu() {
    shell.selectNavigation(.overview)
  }

  @objc private func refreshDevicesFromMenu() {
    shell.models.deviceList.refresh()
    if shell.models.hasInitializedHDCDiagnostics {
      shell.models.refreshHDCDiagnostics()
    }
  }
}
