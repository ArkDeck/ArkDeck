import AppKit
import ArkDeckClientKit
import ArkDeckCore
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

struct DebugLogsWorkspace: View {
  var model: DebugWorkspaceViewModel
  let operation: DebugOperationPresentation?
  let target: DebugTargetPresentation?
  let relatedJobs: [DebugJobPresentation]
  let runtimeArtifacts: [DebugRuntimeArtifactRow]

  @State private var durationSeconds = 30
  @State private var minimumLevel = "Warn"
  @State private var domain = ""
  @State private var tag = ""
  @State private var pid = ""
  @State private var keyword = ""
  @State private var marker = ""
  @State private var isViewportPaused = false
  @State private var isFollowingTail = true
  @State private var jumpToBottomToken: UInt64 = 0
  @State private var isRequestPopoverPresented = false
  @State private var isShardsCollapsed = false
  @State private var pendingExport: DebugRuntimeArtifactRow?
  @State private var isExportPreviewPresented = false

  private var enteredFilters: [(name: String, value: String)] {
    [
      ("domain", domain), ("tag", tag), ("pid", pid), ("keyword", keyword),
      ("marker", marker),
    ].filter { !$0.value.isEmpty }
  }

  private var invalidFilterNames: [String] {
    enteredFilters.filter { !DebugTypedValueValidator.isSafeHilogComponent($0.value) }
      .map(\.name)
  }

  private var filterTokens: [String] {
    enteredFilters.compactMap { field in
      guard DebugTypedValueValidator.isSafeHilogComponent(field.value) else { return nil }
      return "\(field.name):\(field.value)"
    } + ["level:\(minimumLevel.lowercased())"]
  }

  private var operationIsAvailable: Bool {
    guard let operation else { return false }
    if case .available = operation.availability { return true }
    return false
  }

  private var feedbackMatchesTarget: Bool {
    model.logFeedbackMatches(target: target)
  }

  private var scopedActiveJobID: String? {
    feedbackMatchesTarget ? model.activeLogJobID : nil
  }

  private var scopedTerminal: DebugLogJobTerminalPresentation? {
    feedbackMatchesTarget ? model.logTerminal : nil
  }

  var body: some View {
    VStack(spacing: 0) {
      controlStrip
      Divider()
      filterStrip
      if let blockerNotice = blockerBanner {
        Divider()
        blockerNotice
      }
      Divider()
      DebugLogsVerticalSplitView(isBottomCollapsed: isShardsCollapsed) {
        consolePane
      } bottom: {
        shardsAndJobsDrawer
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  // MARK: - Row 1: Compact Capture & Console Control Bar

  private var controlStrip: some View {
    HStack(spacing: 10) {
      if scopedActiveJobID != nil {
        Button(DebugL10n.text("debug.action.cancel")) { model.cancelLogs() }
          .controlSize(.small)
          .disabled(model.isCancellingLogs)
          .accessibilityIdentifier("debug.logs.cancel")
      } else {
        Button {
          guard let target else { return }
          model.submitLogs(
            target: target, durationSeconds: durationSeconds, filters: filterTokens)
        } label: {
          Label(DebugL10n.text("debug.logs.start"), systemImage: "record.circle")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .disabled(
          target == nil || !operationIsAvailable || !invalidFilterNames.isEmpty
            || model.isSubmittingLogs
        )
        .accessibilityIdentifier("debug.logs.start")
      }

      Picker(DebugL10n.text("debug.logs.level"), selection: $minimumLevel) {
        Text(verbatim: "I").tag("Info")
          .accessibilityLabel("Info")
        Text(verbatim: "W").tag("Warn")
          .accessibilityLabel("Warn")
        Text(verbatim: "E").tag("Error")
          .accessibilityLabel("Error")
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .controlSize(.small)
      .frame(width: 96)
      .help(DebugL10n.text("debug.logs.level"))
      .accessibilityIdentifier("debug.logs.level")

      Stepper(value: $durationSeconds, in: 1...600) {
        Text("\(durationSeconds)s")
          .font(.system(size: 11, design: .monospaced).monospacedDigit())
          .foregroundStyle(.secondary)
          .frame(minWidth: 34, alignment: .trailing)
      }
      .controlSize(.small)
      .help(
        String(
          localized: LocalizedStringResource.DebugLocalizable.debugLogsDuration(
            Int32(clamping: durationSeconds))))

      if let jobID = scopedActiveJobID {
        ProgressView().controlSize(.small)
        Text(jobID)
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
      } else {
        DebugAvailabilityStatus(operation: operation)
      }

      Spacer(minLength: 6)

      // Viewport controls: Pause (local only) & Follow Tail
      Button {
        isViewportPaused.toggle()
      } label: {
        Label(
          DebugL10n.text(isViewportPaused ? "debug.logs.resume" : "debug.logs.pause"),
          systemImage: isViewportPaused ? "play.fill" : "pause.fill")
      }
      .controlSize(.small)
      .disabled(scopedActiveJobID == nil)
      .help(DebugL10n.text("debug.logs.pause.requiresCapture"))
      .accessibilityIdentifier("debug.logs.pauseViewport")

      Button {
        if isFollowingTail {
          isFollowingTail = false
        } else {
          isFollowingTail = true
          jumpToBottomToken &+= 1
        }
      } label: {
        Label(
          DebugL10n.text(isFollowingTail ? "debug.logs.followTail" : "debug.logs.jumpToBottom"),
          systemImage: isFollowingTail ? "arrow.down.to.line.compact" : "arrow.down.circle")
      }
      .controlSize(.small)
      .tint(isFollowingTail ? .accentColor : nil)
      .accessibilityIdentifier("debug.logs.followTail")

      // Typed request preview popover (preserves debug.logs.request)
      Button {
        isRequestPopoverPresented.toggle()
      } label: {
        Label(DebugL10n.text("debug.logs.request.title"), systemImage: "doc.text.magnifyingglass")
          .labelStyle(.iconOnly)
      }
      .controlSize(.small)
      .help(DebugL10n.text("debug.logs.request.title"))
      .accessibilityLabel(DebugL10n.text("debug.logs.request.title"))
      .accessibilityIdentifier("debug.logs.request")
      .popover(isPresented: $isRequestPopoverPresented, arrowEdge: .bottom) {
        typedRequestPopoverContent
      }

      // Disabled destructive buffer action menu (kept explicit per safety boundary)
      Menu {
        Button(DebugL10n.text("debug.logs.destructive.clear")) {}
          .disabled(true)
      } label: {
        Image(systemName: "trash")
      }
      .menuStyle(.borderlessButton)
      .controlSize(.small)
      .disabled(true)
      .fixedSize()
      .help(
        "\(DebugL10n.text("debug.logs.destructive.scope")) \(DebugL10n.text("debug.blocked.bufferOperation"))"
      )
      .accessibilityLabel(DebugL10n.text("debug.logs.destructive.menu"))

      Button {
        isShardsCollapsed.toggle()
      } label: {
        Label(
          DebugL10n.text("debug.logs.toggleShards"),
          systemImage: "rectangle.bottomhalf.inset.filled")
          .labelStyle(.iconOnly)
      }
      .controlSize(.small)
      .tint(isShardsCollapsed ? nil : .accentColor)
      .help(DebugL10n.text("debug.logs.toggleShards"))
      .accessibilityLabel(DebugL10n.text("debug.logs.toggleShards"))
      .accessibilityIdentifier("debug.logs.toggleShards")
    }
    .padding(.horizontal, 12)
    .frame(height: 36)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  // MARK: - Row 2: Single-Line Compact Filter Strip

  private var filterStrip: some View {
    HStack(spacing: 8) {
      compactFilterInput("debug.logs.domain", text: $domain, prompt: "0xD003900", width: 108)
      compactFilterInput("debug.logs.tag", text: $tag, prompt: "ArkUI", width: 100)
      compactFilterInput("debug.logs.pid", text: $pid, prompt: "1234", width: 72)
      compactFilterInput("debug.logs.keyword", text: $keyword, prompt: "render", width: 120)
      compactFilterInput("debug.logs.marker", text: $marker, prompt: "checkout-start", width: 118)

      Spacer(minLength: 4)

      captureStatusInline
    }
    .padding(.horizontal, 12)
    .frame(height: 32)
    .background(Color(nsColor: .controlBackgroundColor))
  }

  private func compactFilterInput(
    _ key: String,
    text: Binding<String>,
    prompt: String,
    width: CGFloat
  ) -> some View {
    HStack(spacing: 4) {
      Text(DebugL10n.text(key))
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      TextField(DebugL10n.text(key), text: text, prompt: Text(prompt))
        .textFieldStyle(.roundedBorder)
        .controlSize(.small)
        .font(.system(size: 11, design: .monospaced))
        .labelsHidden()
        .frame(width: width)
    }
  }

  private var blockerBanner: AnyView? {
    let hasUnavailable: Bool = {
      guard let operation else { return false }
      if case .unavailable = operation.availability { return true }
      return false
    }()
    guard hasUnavailable || !invalidFilterNames.isEmpty else { return nil }
    return AnyView(
      VStack(alignment: .leading, spacing: 6) {
        DebugAvailabilityNotice(operation: operation)
        if !invalidFilterNames.isEmpty {
          WorkspaceNotice(tone: .danger, identifier: "debug.logs.filters.invalid") {
            Text(
              String(
                localized: LocalizedStringResource.DebugLocalizable.debugLogsFiltersInvalid(
                  invalidFilterNames.joined(separator: ", "))))
          }
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(Color(nsColor: .windowBackgroundColor))
    )
  }

  @ViewBuilder
  private var captureStatusInline: some View {
    if feedbackMatchesTarget, let failure = model.logFailure {
      Label(failure, systemImage: "xmark.octagon")
        .font(.system(size: 11))
        .foregroundStyle(.red)
        .lineLimit(1)
        .help(failure)
    } else if let terminal = scopedTerminal {
      HStack(spacing: 6) {
        Label(
          "\(terminal.state) · \(terminal.jobID)",
          systemImage: terminal.state == "succeeded" ? "checkmark.circle.fill" : "info.circle"
        )
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundStyle(terminal.state == "succeeded" ? .green : .secondary)
        .lineLimit(1)
        if let failure = terminal.operationFailure {
          Text(DebugL10n.text("debug.failure.\(failure.code.rawValue)"))
            .font(.system(size: 10.5))
            .foregroundStyle(.orange)
            .lineLimit(1)
            .accessibilityIdentifier("debug.logs.typedFailure")
        }
      }
    } else {
      Label(DebugL10n.text("debug.logs.rawSave"), systemImage: "checkmark.circle")
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .help(DebugL10n.text("debug.logs.filters.note"))
    }
  }

  private var typedRequestPopoverContent: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(DebugL10n.text("debug.logs.request.title"))
        .font(.system(size: 12, weight: .semibold))
      Divider()
      DebugCodeRow(
        label: DebugL10n.text("debug.availability.operation"),
        value: DebugApplicationFacade.captureDiagnosticsReference)
      DebugCodeRow(label: "durationSeconds", value: String(durationSeconds))
      DebugCodeRow(
        label: "hilogFilters",
        value: filterTokens.isEmpty ? "[]" : "[\(filterTokens.joined(separator: ", "))]")
      DebugCodeRow(label: "uiDump", value: "false")
      if let operation {
        Text(
          LocalizedStringResource.DebugLocalizable.debugAvailabilityEffect(
            operation.minimumEffect)
        )
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
      }
      Divider()
      Text(DebugL10n.text("debug.logs.filters.note"))
        .font(.system(size: 10.5))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      DebugBlockedReason(text: DebugL10n.text("debug.blocked.bufferOperation"))
    }
    .padding(12)
    .frame(width: 360)
  }

  // MARK: - Top Split Pane: Full-Bleed AppKit HiLog Console

  private var consolePane: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Text(DebugL10n.text("debug.logs.live.title"))
          .font(.system(size: 11, weight: .semibold))
        Spacer(minLength: 0)
        Text(DebugL10n.text("debug.logs.viewport.bounded"))
          .font(.system(size: 10.5))
          .foregroundStyle(.secondary)
      }
      .padding(.horizontal, 10)
      .frame(height: 24)
      .background(Color(nsColor: .windowBackgroundColor))
      Divider()
      if let terminal = scopedTerminal, !terminal.timeline.isEmpty {
        DebugHiLogConsoleView(
          lines: terminal.timeline,
          isPaused: isViewportPaused,
          isFollowingTail: $isFollowingTail,
          jumpToBottomToken: jumpToBottomToken)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        VStack(spacing: 8) {
          Image(systemName: "text.page.badge.magnifyingglass")
            .font(.system(size: 24))
            .foregroundStyle(.secondary)
          Text(DebugL10n.text("debug.logs.live.empty"))
            .font(.system(size: 12.5, weight: .medium))
          Text(DebugL10n.text("debug.logs.live.empty.detail"))
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("debug.logs.viewport")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Bottom Split Drawer: Shards & Recent Jobs

  private var shardsAndJobsDrawer: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        shardsSection
        DebugRecentJobsSection(model: model, jobs: relatedJobs)
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var shardsSection: some View {
    WorkspaceSection(Text(DebugL10n.text("debug.logs.shards.title"))) {
      HStack {
        Text(DebugL10n.text("debug.logs.shards.sequence"))
        Spacer()
        Text(DebugL10n.text("debug.logs.shards.size"))
          .frame(width: 72, alignment: .trailing)
        Text(DebugL10n.text("debug.logs.shards.hash"))
          .frame(width: 100, alignment: .trailing)
        Color.clear.frame(width: 96, height: 1)
      }
      .font(WorkspaceFont.label)
      .foregroundStyle(.secondary)
      Divider()
      if runtimeArtifacts.isEmpty {
        ContentUnavailableView {
          Label(
            DebugL10n.text("debug.logs.shards.empty"),
            systemImage: "externaldrive.badge.questionmark")
        } description: {
          Text(DebugL10n.text("debug.logs.shards.empty.detail"))
        }
        .frame(minHeight: 80)
      } else {
        ForEach(runtimeArtifacts) { row in
          shardRow(row)
        }
      }
      Divider()
      HStack(spacing: 12) {
        Label(
          DebugL10n.text("debug.logs.exportBoundary"),
          systemImage: "checkmark.shield"
        )
        .font(WorkspaceFont.caption)
        .foregroundStyle(.secondary)
        Spacer(minLength: 8)
        if let operation {
          Text(
            String(
              localized: LocalizedStringResource.DebugLocalizable.debugLogsStorageTotalBudget(
                ByteCountFormatter.string(
                  fromByteCount: Int64(operation.outputByteBudget), countStyle: .file)))
          )
          .font(WorkspaceFont.monospacedDense.monospacedDigit())
          .foregroundStyle(.secondary)
        }
      }
    }
  }

  private func shardRow(_ row: DebugRuntimeArtifactRow) -> some View {
    let artifact = row.artifact
    return VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
      HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.contentGap) {
        VStack(alignment: .leading, spacing: 2) {
          Text(artifact.name).font(WorkspaceFont.monospacedValue)
          Text("\(artifact.status) · \(artifact.privacy)")
            .font(WorkspaceFont.caption)
            .foregroundStyle(.secondary)
        }
        Spacer(minLength: WorkspaceMetrics.contentGap)
        Text(
          ByteCountFormatter.string(
            fromByteCount: artifact.byteCount, countStyle: .file)
        )
        .font(WorkspaceFont.monospacedDense.monospacedDigit())
        .frame(width: 72, alignment: .trailing)
        Text(String(artifact.sha256.prefix(12)))
          .font(WorkspaceFont.monospacedDense)
          .frame(width: 100, alignment: .trailing)
          .help(artifact.sha256)
        HStack(spacing: WorkspaceMetrics.tightGap) {
          Button(DebugL10n.text("debug.logs.export")) {
            pendingExport = row
            isExportPreviewPresented = true
          }
          .controlSize(.small)
          .disabled(
            artifact.status != "published"
              || model.exportStatesByArtifactID[artifact.id] == .exporting
          )
          .accessibilityIdentifier("debug.logs.export.\(artifact.id)")
          .confirmationDialog(
            DebugL10n.text("debug.logs.exportPreview.title"),
            isPresented: exportDialogPresented(for: artifact.id),
            presenting: pendingExport
          ) { pendingRow in
            Button(
              DebugL10n.text(
                pendingRow.artifact.privacy == "sensitive"
                  ? "debug.logs.exportSensitive" : "debug.logs.exportConfirm")
            ) {
              chooseExportDestination(for: pendingRow)
            }
            Button(DebugL10n.text("debug.logs.exportCancel"), role: .cancel) {}
          } message: { pendingRow in
            Text(
              String(
                localized: LocalizedStringResource.DebugLocalizable
                  .debugLogsExportPreviewMessage(
                    pendingRow.artifact.name,
                    ByteCountFormatter.string(
                      fromByteCount: pendingRow.artifact.byteCount, countStyle: .file),
                    pendingRow.artifact.privacy,
                    pendingRow.artifact.sha256)))
          }
          if model.exportStatesByArtifactID[artifact.id] == .exporting {
            ProgressView()
              .controlSize(.small)
              .accessibilityLabel(DebugL10n.text("debug.logs.exporting"))
          }
          if case .completed(let url) = model.exportStatesByArtifactID[artifact.id] {
            Button(DebugL10n.text("debug.logs.showInFinder")) {
              NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            .controlSize(.small)
            .accessibilityIdentifier("debug.logs.showInFinder.\(artifact.id)")
          }
        }
        .frame(minWidth: 96, alignment: .trailing)
      }
      if case .failed(let reason) = model.exportStatesByArtifactID[artifact.id] {
        Label(reason, systemImage: "xmark.octagon")
          .font(WorkspaceFont.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("debug.logs.exportFailure.\(artifact.id)")
      }
    }
  }

  private func chooseExportDestination(for row: DebugRuntimeArtifactRow) {
    let panel = NSSavePanel()
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.nameFieldStringValue = safeExportName(row.artifact.name)
    Task { @MainActor in
      guard await panel.begin() == .OK, let url = panel.url else { return }
      model.exportArtifact(
        jobID: row.jobID,
        artifact: row.artifact,
        destinationURL: url,
        allowSensitive: row.artifact.privacy == "sensitive")
    }
  }

  private func exportDialogPresented(for artifactID: String) -> Binding<Bool> {
    Binding(
      get: { isExportPreviewPresented && pendingExport?.artifact.id == artifactID },
      set: { if !$0 { isExportPreviewPresented = false } })
  }

  private func safeExportName(_ value: String) -> String {
    let sanitized =
      value
      .replacing("/", with: "_")
      .replacing(":", with: "_")
    return sanitized.isEmpty ? "ArkDeck-Artifact" : sanitized
  }
}
