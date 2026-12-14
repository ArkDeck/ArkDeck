// GENERATED FILE - DO NOT EDIT BY HAND.
// Source of truth: catalog/operations/*.json (CHG-2026-046 T04).
// Regenerate: python3 hack/catalog_gen/generate.py --write
// Drift is a check-repo error (bidirectional byte comparison).

extension RuntimeOperationCatalog {
  public static let catalogDigest = "3ea47f589cf169fdd778ebedbb9be8003de276383122d4d604948c779a482853"

  public static let operations: [CatalogOperationDescriptor] = [
    CatalogOperationDescriptor(
      id: "analyzer.analyze-trace",
      version: 1,
      title: "Run bounded typed context or deterministic analysis over a trace artifact",
      provider: .analyzer,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "endNs", type: .integer, isRequired: false, minimum: 1, summary: "Exclusive range end; required together with startNs and greater than startNs."),
        CatalogFieldDescriptor(name: "kind", type: .string, isRequired: true, enumValues: ["context", "cpu", "scheduling", "slices", "range", "hot-intervals"], summary: "Closed ArkTrace context or deterministic analysis family."),
        CatalogFieldDescriptor(name: "limit", type: .integer, isRequired: false, minimum: 1, maximum: 1000, summary: "Per-analysis section limit, additionally bounded by maxRows and maxEvents."),
        CatalogFieldDescriptor(name: "maxEvents", type: .integer, isRequired: true, minimum: 1, maximum: 100000, summary: "Upper bound on trace events the analyzer may read while producing the answer. Bounds the work, where maxRows bounds the result."),
        CatalogFieldDescriptor(name: "maxOutputBytes", type: .integer, isRequired: true, minimum: 1024, maximum: 67108864, summary: "Upper bound on the analysis document's size in bytes. The analyzer fails rather than truncating, so a bound this small for the requested kind is a refusal, not a shorter answer."),
        CatalogFieldDescriptor(name: "maxRows", type: .integer, isRequired: true, minimum: 1, maximum: 100000, summary: "Upper bound on rows the analyzer may return, applied on top of `limit`. Bounds the answer's size independently of how many the query would match."),
        CatalogFieldDescriptor(name: "pid", type: .integer, isRequired: false, minimum: 0, summary: "Operating-system process id to filter to, as recorded in the trace; omit for every process. Distinct from processKey, which is the trace's own internal identity."),
        CatalogFieldDescriptor(name: "processKey", type: .integer, isRequired: false, summary: "Stable process internal identity; zero is the absent sentinel and is rejected."),
        CatalogFieldDescriptor(name: "sourceArtifactRef", type: .artifactLease, isRequired: true, summary: "Existing immutable trace artifact resolved by the Runtime lease boundary."),
        CatalogFieldDescriptor(name: "startNs", type: .integer, isRequired: false, minimum: 0, summary: "Inclusive range start; required together with endNs and mutually exclusive with timestampNs."),
        CatalogFieldDescriptor(name: "threadKey", type: .integer, isRequired: false, summary: "Stable thread internal identity; zero is the absent sentinel and is rejected."),
        CatalogFieldDescriptor(name: "thresholdNs", type: .integer, isRequired: false, minimum: 0, summary: "Minimum long-slice duration for analysis kinds; absent means zero."),
        CatalogFieldDescriptor(name: "tid", type: .integer, isRequired: false, minimum: 0, summary: "Operating-system thread id to filter to, as recorded in the trace; omit for every thread. Distinct from threadKey, which is the trace's own internal identity."),
        CatalogFieldDescriptor(name: "timeoutMs", type: .integer, isRequired: true, minimum: 100, maximum: 120000, summary: "Wall-clock budget for the analyzer process. The provider also derives its own process deadline from this, rounded up to whole seconds and capped at 120."),
        CatalogFieldDescriptor(name: "timestampNs", type: .integer, isRequired: false, minimum: 0, summary: "Center timestamp for the reviewed 100 ms context/range window; mutually exclusive with startNs/endNs.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "analysis", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "analyze-trace", kind: .runDeterministicAnalyzer, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 67108864,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "trace-analysis.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "analyzer.extract-crash-signature",
      version: 1,
      title: "Extract a crash signature from a collected artifact",
      provider: .analyzer,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "sourceArtifactRef", type: .artifactLease, isRequired: true, summary: "Existing artifact this analysis reads; the engine resolves its lease.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "analysis", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "extract-crash-signature", kind: .runDeterministicAnalyzer, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 67108864,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "crash-signature.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "analyzer.summarize-hilog",
      version: 1,
      title: "Summarize a collected HiLog artifact",
      provider: .analyzer,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "sourceArtifactRef", type: .artifactLease, isRequired: true, summary: "Existing artifact this analysis reads; the engine resolves its lease.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "analysis", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "summarize-hilog", kind: .runDeterministicAnalyzer, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 67108864,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "hilog-summary.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "analyzer.summarize-trace",
      version: 1,
      title: "Summarize a collected trace artifact",
      provider: .analyzer,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "sourceArtifactRef", type: .artifactLease, isRequired: true, summary: "Existing artifact this analysis reads; the engine resolves its lease.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "analysis", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "summarize-trace", kind: .runDeterministicAnalyzer, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 67108864,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "trace-summary.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "capture.diagnostic-session",
      version: 1,
      title: "Capture an interactive bounded trace session with Runtime-timed markers",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "durationSeconds", type: .integer, isRequired: true, minimum: 1, maximum: 120, summary: "Maximum host monotonic wait after a verified trace-ring anchor; an explicit stop may end the wait earlier."),
        CatalogFieldDescriptor(name: "hilogFilters", type: .stringArray, isRequired: false, maxLength: 200, maxItems: 16, summary: "Typed HiLog filter expressions; no shell fragments."),
        CatalogFieldDescriptor(name: "maximumMarkers", type: .integer, isRequired: false, minimum: 1, maximum: 200, summary: "Maximum Runtime-timed host annotations accepted while this session is recording. Markers do not dispatch screenshots or device input.", defaultValue: .integer(50)),
        CatalogFieldDescriptor(name: "redactionProfile", type: .string, isRequired: false, enumValues: ["standard"], summary: "Redaction applied to published text. This field is retained as a forward-compatible policy dimension, but currently has one executable value: `standard`. Stronger redaction is not published until its implementation exists.", defaultValue: .string("standard")),
        CatalogFieldDescriptor(name: "totalArtifactByteBudget", type: .integer, isRequired: false, minimum: 1048576, maximum: 536870912, summary: "Ceiling on the total bytes this job may publish across all of its artifacts. Reaching it ends collection rather than silently dropping a product.", defaultValue: .integer(134217728)),
        CatalogFieldDescriptor(name: "traceBufferKB", type: .integer, isRequired: false, minimum: 1024, maximum: 65536, summary: "Per-capture trace buffer size in KiB. Only consulted when traceCategories selects the trace leg; ignored otherwise.", defaultValue: .integer(8192)),
        CatalogFieldDescriptor(name: "traceCategories", type: .stringArray, isRequired: true, maxLength: 64, maxItems: 24, summary: "Required bounded trace categories. Runtime verifies the target supports every category before arming.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "artifactIndex", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "captureSummary", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "preflight-host-storage", kind: .preflightHostStorage, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "preflight-device-storage", kind: .preflightDeviceStorage, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-session-trace", kind: .captureRemoteFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "capture-hilog", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "receive-trace-artifact", kind: .receiveFile, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-remote-temp", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "postprocess-index", kind: .postprocessArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 536870912,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "trace.htrace", role: .raw, mediaType: "application/octet-stream", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "capture.log", role: .log, mediaType: "text/plain", privacy: .standard, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "markers.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "artifact-index.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "capture-summary.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "diagnostic-session.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "capture.diagnostics",
      version: 1,
      title: "Capture bounded HiLog, UI dump and trace with a structured artifact index",
      provider: .hdc,
      minimumEffect: .readOnly,
      permittedEffects: [.readOnly, .deviceMutation],
      authorization: [.readOnly: .defaultReadOnly, .deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "abilityName", type: .string, isRequired: false, pattern: "^[a-zA-Z][a-zA-Z0-9_.]*$", maxLength: 200, summary: "Optional ability identity carried into the liveness artifact; never lowered as caller-supplied argv."),
        CatalogFieldDescriptor(name: "advancedDump", type: .boolean, isRequired: false, summary: "Capture ArkUI componentDetail output for one selected component. Requires the typed windowId and componentId inputs; absent or false leaves the plan unchanged.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "bundleName", type: .string, isRequired: false, pattern: "^[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+$", maxLength: 200, summary: "Optional typed application identity. When present, the same bounded job publishes an application-specific process readback."),
        CatalogFieldDescriptor(name: "captureHilog", type: .boolean, isRequired: false, summary: "Capture the bounded HiLog artifact. Set false for a typed UI snapshot that needs the component tree and PNG but not diagnostic logs.", defaultValue: .bool(true)),
        CatalogFieldDescriptor(name: "componentId", type: .string, isRequired: false, pattern: "^[0-9]{1,20}$", maxLength: 20, summary: "Validated ArkUI accessibility/component identifier used only by the componentDetail recipe."),
        CatalogFieldDescriptor(name: "crashLogName", type: .string, isRequired: false, pattern: "^[a-z]+-[A-Za-z0-9._-]{1,180}$", maxLength: 200, summary: "One Faultlogger entry to fetch, named exactly as the index lists it. An entry name, never a path."),
        CatalogFieldDescriptor(name: "crashLogs", type: .boolean, isRequired: false, summary: "Capture the device's Faultlogger index. Read-only: unlike the trace, tree and screenshot legs this does not raise the effective effect.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "durationSeconds", type: .integer, isRequired: true, minimum: 1, maximum: 600, summary: "Bounded HiLog capture window."),
        CatalogFieldDescriptor(name: "expectedDeployedArtifactDigest", type: .string, isRequired: false, pattern: "^[0-9a-f]{64}$", maxLength: 64, summary: "Caller-supplied expected digest of the deployment whose liveness is being sampled. Recorded with the observation so a later reader can tell which build was live; it is not trusted as a fact about the device."),
        CatalogFieldDescriptor(name: "hilogFilters", type: .stringArray, isRequired: false, maxLength: 200, maxItems: 16, summary: "Typed HiLog filter expressions; no shell fragments."),
        CatalogFieldDescriptor(name: "markers", type: .stringArray, isRequired: false, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,3})?Z(#[A-Za-z0-9 ._-]{1,64})?$", maxLength: 96, maxItems: 200, summary: "Host-side marks collected during the captured window, each an RFC 3339 instant with an optional `#label`. They reach no device: a mark is an annotation on host time, and the capture only carries it into `markers.json` so a reader can line it up with what the device recorded."),
        CatalogFieldDescriptor(name: "processName", type: .string, isRequired: false, pattern: "^[a-zA-Z][a-zA-Z0-9_.:]*$", maxLength: 200, summary: "Optional process identity. Defaults to bundleName and is lowered only by the HDC provider."),
        CatalogFieldDescriptor(name: "redactionProfile", type: .string, isRequired: false, enumValues: ["standard"], summary: "Redaction applied to published text. This field is retained as a forward-compatible policy dimension, but currently has one executable value: `standard`. Stronger redaction is not published until its implementation exists.", defaultValue: .string("standard")),
        CatalogFieldDescriptor(name: "ringBuffered", type: .boolean, isRequired: false, summary: "Arm the trace ring, let the window pass, then snapshot it, instead of blocking for the window with `-t N`. The snapshot carries everything since the arm, bounded by the buffer, so the decision to keep a trace can be made after the thing worth keeping rather than before it. Only consulted when traceCategories selects the trace leg.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "screenshotImageType", type: .string, isRequired: false, enumValues: ["png", "jpeg"], summary: "Encoding for the screenshot leg. PNG is the evidence format and stays the default; JPEG is measurably cheaper - p50 638 ms against 858 ms and 40,947 bytes against 448,352, over 50 captures each on 2026-08-26 - and is for work that wants a current picture rather than a record. The device validates the file suffix against this, so the type and the owned path are one decision.", defaultValue: .string("png")),
        CatalogFieldDescriptor(name: "totalArtifactByteBudget", type: .integer, isRequired: false, minimum: 1048576, maximum: 536870912, summary: "Ceiling on the total bytes this job may publish across all of its artifacts. Reaching it ends collection rather than silently dropping a product.", defaultValue: .integer(134217728)),
        CatalogFieldDescriptor(name: "traceBufferKB", type: .integer, isRequired: false, minimum: 1024, maximum: 65536, summary: "Per-capture trace buffer size in KiB. Only consulted when traceCategories selects the trace leg; ignored otherwise.", defaultValue: .integer(8192)),
        CatalogFieldDescriptor(name: "traceCategories", type: .stringArray, isRequired: false, maxLength: 64, maxItems: 24, summary: "Trace categories; presence selects the remote-file trace leg and escalates the effective effect to deviceMutation."),
        CatalogFieldDescriptor(name: "uiComponentTree", type: .boolean, isRequired: false, summary: "Capture the on-screen component tree. Presence selects the file-producing dumpLayout leg and escalates the effective effect to deviceMutation; absent or false leaves the plan unchanged.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "uiDump", type: .boolean, isRequired: false, summary: "Capture the accessibility/window dump. Read-only: unlike the trace, screenshot and component-tree legs this does not raise the effective effect.", defaultValue: .bool(true)),
        CatalogFieldDescriptor(name: "uiScreenshot", type: .boolean, isRequired: false, summary: "Capture a PNG screenshot of the display. Presence selects the file-producing snapshot_display leg and escalates the effective effect to deviceMutation; absent or false leaves the plan unchanged.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "windowId", type: .string, isRequired: false, pattern: "^[0-9]{1,20}$", maxLength: 20, summary: "Validated ArkUI host window identifier used only by the componentDetail recipe.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "applicationLiveness", type: .artifactReference, isRequired: false),
        CatalogFieldDescriptor(name: "artifactIndex", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "captureSummary", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "preflight-host-storage", kind: .preflightHostStorage, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "preflight-device-storage", kind: .preflightDeviceStorage, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "observe-application-liveness", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-hilog", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "capture-ui-dump", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "windowInventory")),
        CatalogStepDescriptor(stepID: "capture-advanced-ui-dump", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "componentDetail")),
        CatalogStepDescriptor(stepID: "capture-crash-index", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "crashIndex")),
        CatalogStepDescriptor(stepID: "capture-crash-log", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "crashLog")),
        CatalogStepDescriptor(stepID: "capture-ui-tree", kind: .captureRemoteFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "receive-ui-tree", kind: .receiveFile, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-ui-tree-temp", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "capture-screenshot", kind: .captureRemoteFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "receive-screenshot", kind: .receiveFile, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-screenshot-temp", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "capture-trace", kind: .captureRemoteFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "receive-trace-artifact", kind: .receiveFile, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-remote-temp", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "postprocess-index", kind: .postprocessArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 536870912,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "ui-dump.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "advanced-dump.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "ui-tree.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "screenshot.png", role: .raw, mediaType: "image/png", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "screenshot.jpeg", role: .raw, mediaType: "image/jpeg", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "crash-index.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "crash-log.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "application-liveness.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "trace.htrace", role: .raw, mediaType: "application/octet-stream", privacy: .sensitive, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "capture.log", role: .log, mediaType: "text/plain", privacy: .standard, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "markers.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: false, retentionClass: .default),
        CatalogArtifactDescriptor(name: "artifact-index.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "capture-summary.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "capture.screen-sequence",
      version: 1,
      title: "Capture a bounded run of stills off one display, collected into one archive",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "displayId", type: .integer, isRequired: false, minimum: 0, maximum: 64, summary: "Target display for multi-display devices. Omitted lowers to the device's default display."),
        CatalogFieldDescriptor(name: "frameCount", type: .integer, isRequired: true, minimum: 2, maximum: 300, summary: "How many stills to take. There is no duration field: the rate is the device's display readback and cannot be asked for, so a caller bounds the run by frames and reads back what it actually achieved."),
        CatalogFieldDescriptor(name: "height", type: .integer, isRequired: false, minimum: 1, maximum: 32767, summary: "Scaled capture height. Requires width: a lone dimension lets the device pick the other one, and frames of differing size compose into nothing."),
        CatalogFieldDescriptor(name: "imageType", type: .string, isRequired: false, enumValues: ["png", "jpeg"], summary: "Image type for every frame. The device validates the file suffix against this, so the two are lowered together. jpeg by default because it is the cheaper of the two by 222 ms a frame and a tenth of the bytes.", defaultValue: .string("jpeg")),
        CatalogFieldDescriptor(name: "totalArtifactByteBudget", type: .integer, isRequired: false, minimum: 1048576, maximum: 536870912, summary: "Ceiling on the bytes this capture may publish, checked against free device storage before the first frame.", defaultValue: .integer(134217728)),
        CatalogFieldDescriptor(name: "width", type: .integer, isRequired: false, minimum: 1, maximum: 32767, summary: "Scaled capture width. Requires height. Measured to save no time at all - the cost is the readback, not the encode - so this is about bytes, not rate.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "artifactIndex", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "preflight-host-storage", kind: .preflightHostStorage, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "preflight-device-storage", kind: .preflightDeviceStorage, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-screen-sequence", kind: .captureRemoteFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "receive-screen-sequence", kind: .receiveFile, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-screen-sequence-temp", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "postprocess-index", kind: .postprocessArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 536870912,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "sequence.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "frames.tar", role: .raw, mediaType: "application/x-tar", privacy: .sensitive, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "debug.hap",
      version: 1,
      title: "Install, start, observe, stop and optionally uninstall a HAP from an artifact lease",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "abilityName", type: .string, isRequired: true, pattern: "^[a-zA-Z][a-zA-Z0-9_.]*$", maxLength: 200, summary: "Ability to start within the bundle, as declared in module.json5, for example `EntryAbility`. Never lowered as caller-supplied argv."),
        CatalogFieldDescriptor(name: "additionalHapArtifactLeases", type: .artifactLeaseArray, isRequired: false, maxItems: 16, summary: "Feature HAPs and HSPs of the same bundle. Present means the packages are sent into one provider-owned directory and installed by a single bm install -p <dir>; absent leaves the single-package plan unchanged."),
        CatalogFieldDescriptor(name: "bundleName", type: .string, isRequired: true, pattern: "^[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+$", maxLength: 200, summary: "Application bundle name exactly as the package declares it, for example `com.example.waterflow`. The provider matches package readback against this, so a bundle that is not installed by this exact name reads as a failed install."),
        CatalogFieldDescriptor(name: "captureDiagnostics", type: .boolean, isRequired: false, summary: "Collect the bounded HiLog window while the ability runs. Read-only, and its absence does not fail the job — the diagnostics artifact is optional.", defaultValue: .bool(true)),
        CatalogFieldDescriptor(name: "cleanupPolicy", type: .string, isRequired: false, enumValues: ["uninstall", "retain"], summary: "What happens to the package when the job ends. `uninstall` removes it; `retain` leaves it installed, which an external observer needs together with postRunAbilityState `running` to keep watching after the job succeeds. Restoring a previous package is not published until a snapshot/restore plan exists.", defaultValue: .string("uninstall")),
        CatalogFieldDescriptor(name: "diagnosticsDurationSeconds", type: .integer, isRequired: false, minimum: 1, maximum: 300, summary: "Length of the bounded HiLog window in seconds. A crash that happens after this window is not in the artifact, so a delayed fault needs a window that outlasts it.", defaultValue: .integer(30)),
        CatalogFieldDescriptor(name: "hapArtifactLease", type: .artifactLease, isRequired: true, summary: "Entry HAP; must come from an artifact lease, arbitrary local paths are rejected."),
        CatalogFieldDescriptor(name: "installPolicy", type: .string, isRequired: false, enumValues: ["installOrReplace"], summary: "How an already-installed package is treated. This field is retained as a forward-compatible policy dimension, but currently has one executable value: `installOrReplace`. A fresh-only install is not published until a pre-install absence readback exists.", defaultValue: .string("installOrReplace")),
        CatalogFieldDescriptor(name: "portForwardProfile", type: .string, isRequired: false, enumValues: ["none"], summary: "Port forwarding to establish alongside the run. This field is retained as a forward-compatible policy dimension, but currently has one executable value: `none`. This operation publishes no port-forward steps; use `port-forward.create@1` separately.", defaultValue: .string("none")),
        CatalogFieldDescriptor(name: "postRunAbilityState", type: .string, isRequired: false, enumValues: ["stopped", "running"], summary: "Whether the started ability is stopped before cleanup. `running` skips stop-ability so the application is still live when the job succeeds, which is what an external observer needs; the operator then owns stopping it. A failed job still stops the ability during compensation.", defaultValue: .string("stopped"))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "diagnostics", type: .artifactReference, isRequired: false),
        CatalogFieldDescriptor(name: "installReadback", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "processReadback", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-hap-artifact", kind: .verifyArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "send-hap", kind: .sendFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "install-hap", kind: .installPackage, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "package-readback", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "packageInfo")),
        CatalogStepDescriptor(stepID: "start-ability", kind: .startApplication, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "process-readback", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-diagnostics", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "stop-ability", kind: .stopApplication, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-uninstall", kind: .uninstallPackage, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-remote-staging", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 67108864,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "install-readback.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "process-readback.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "debug-hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "debug.template",
      version: 1,
      title: "Run one approved read-only Debug command template on the bound device",
      provider: .hdc,
      minimumEffect: .readOnly,
      permittedEffects: [.readOnly],
      authorization: [.readOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceSharedReadOnly,
      inputs: [
        CatalogFieldDescriptor(name: "templateId", type: .string, isRequired: true, enumValues: ["device.packageInventory", "device.debugParameterRead", "device.windowInventory", "device.uptime"], summary: "Which closed read-only template to run. The remote command tokens, output budget and title of each member are provider-owned; the caller selects an identity and never supplies command text. `arkdeck debug template list` publishes the set with its disclosures.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "templateOutput", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "templateReport", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "run-debug-template", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 12582912,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "template-output.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "template-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "deploy.native-library.app-owned",
      version: 1,
      title: "Atomically publish an app-owned native library with verification and rollback",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "expectedABI", type: .string, isRequired: true, enumValues: ["arm64-v8a", "armeabi-v7a", "x86_64"], summary: "ABI the uploaded ELF must declare. Verified against the artifact's own header before anything is sent, so a mismatch fails on the host rather than on the device."),
        CatalogFieldDescriptor(name: "libraryArtifactLease", type: .artifactLease, isRequired: true, summary: "The .so must come from an artifact lease; arbitrary local paths are rejected."),
        CatalogFieldDescriptor(name: "libraryLogicalName", type: .string, isRequired: true, pattern: "^lib[a-zA-Z0-9_.-]+\\.so$", maxLength: 128, summary: "File name the library is published under inside the application's own directory. Must match `lib<name>.so` and be at most 128 characters; it names a file, never a path."),
        CatalogFieldDescriptor(name: "restartProfile", type: .string, isRequired: false, enumValues: ["restartAbility"], summary: "How the application is restarted so it loads the new library. This field is retained as a forward-compatible policy dimension, but currently has one executable value: `restartAbility`. Other restart modes are not published until they have complete restart/readback plans.", defaultValue: .string("restartAbility")),
        CatalogFieldDescriptor(name: "rollbackPolicy", type: .string, isRequired: false, enumValues: ["autoRollback", "retainBackup"], summary: "What happens to the previous library when verification fails. `autoRollback` restores it; `retainBackup` leaves the new one in place and keeps the backup for a later decision.", defaultValue: .string("autoRollback")),
        CatalogFieldDescriptor(name: "targetBundle", type: .string, isRequired: true, pattern: "^[a-zA-Z][a-zA-Z0-9_]*(?:\\.[a-zA-Z][a-zA-Z0-9_]*)+$", maxLength: 200, summary: "Remote destination is derived from this bundle's app-owned profile directory; callers cannot submit a remote path."),
        CatalogFieldDescriptor(name: "verificationProfile", type: .string, isRequired: false, enumValues: ["hashOnly", "hashAndProcess", "hashProcessAndMaps"], summary: "How much of the deployment is proven after publication. `hashOnly` compares the published bytes, `hashAndProcess` also requires the process to be live, and the default `hashProcessAndMaps` additionally requires the library to appear in the process's loaded maps.", defaultValue: .string("hashProcessAndMaps"))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "publishReport", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "verificationReport", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-elf-locally", kind: .verifyArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "hash-library", kind: .hashFile, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "send-to-staging", kind: .sendFile, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "verify-remote-staging", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "backup-current-version", kind: .runApprovedRemoteMutation, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "atomic-publish", kind: .runApprovedRemoteMutation, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "restart-target", kind: .stopApplication, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "start-target", kind: .startApplication, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "verify-loaded-library", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "cleanup-staging-and-backup", kind: .cleanupOwnedRemotePath, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: true, compensation: .bestEffortCleanup),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 134217728,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "publish-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "verification-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "flash.dayu200",
      version: nil,
      title: "Flash a bound DAYU200 (RK3568) from a trusted image bundle with rebind and post-flash verification",
      provider: .arkforge,
      aliasFor: "flash.full-restore@1",
      minimumEffect: .destructive,
      permittedEffects: [.destructive],
      authorization: [.destructive: .runtimeCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "deviceProfile", type: .string, isRequired: true, enumValues: ["dayu200"], summary: "Board profile whose partition vocabulary and layout the plan is checked against. `dayu200` is the only published board."),
        CatalogFieldDescriptor(name: "imageBundleLease", type: .artifactLease, isRequired: true, summary: "Trusted image bundle; every image hash is pinned by the Runtime-owned capability."),
        CatalogFieldDescriptor(name: "partitionPlan", type: .stringArray, isRequired: true, maxLength: 32, maxItems: 16, summary: "Ordered partition names from the profile's closed vocabulary; the Runtime capability pins the exact plan digest."),
        CatalogFieldDescriptor(name: "postFlashVerification", type: .string, isRequired: false, enumValues: ["basic", "full"], summary: "How much is verified after the write. `full` additionally captures post-flash diagnostics; `basic` omits that one optional leg and verifies the rest.", defaultValue: .string("full"))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "flashReport", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "postFlashFacts", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-image-bundle", kind: .verifyArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "hash-images", kind: .hashFile, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-flash-intent", kind: .requestConfirmation, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "enter-loader-mode", kind: .enterUpdater, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-disconnect", kind: .waitForDisconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-reconnect", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-loader-identity", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "flash-partitions", kind: .flashPartition, effect: .destructive, cancellation: .criticalNonInterruptible, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "verify-flash-readback", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "reboot-device", kind: .rebootDevice, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-for-hdc", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-and-verify-build", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-post-flash-diagnostics", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 1800,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "flash-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-facts.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default)
      ],
      profiles: ["dayu200"],
      completeOverwriteRecovery: CatalogCompleteOverwriteRecoveryDescriptor(
        contractVersion: "1.0.0",
        profiles: [CatalogCompleteOverwriteRecoveryProfileDescriptor(reference: "dayu200", coveredEffects: ["partition:uboot", "partition:resource", "partition:boot_linux", "partition:ramdisk", "partition:system", "partition:vendor", "partition:updater", "partition:chip_ckm", "partition:userdata"])],
        overwriteStepID: "flash-partitions",
        verificationStepIDs: ["verify-flash-readback", "reboot-device", "wait-for-hdc", "rebind-and-verify-build"])
    ),
    CatalogOperationDescriptor(
      id: "flash.full-restore",
      version: 1,
      title: "Fully restore a bound device from a trusted image bundle with rebind and post-flash verification",
      provider: .arkforge,
      minimumEffect: .destructive,
      permittedEffects: [.destructive],
      authorization: [.destructive: .runtimeCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "artifactLease", type: .artifactLease, isRequired: true, summary: "Trusted full-restore image bundle lease; Runtime resolves immutable Artifact bytes before authorization."),
        CatalogFieldDescriptor(name: "deviceProfileRef", type: .string, isRequired: true, enumValues: ["dayu200"], summary: "Published device profile reference selected after target admission; DAYU200 is the currently published profile."),
        CatalogFieldDescriptor(name: "intent", type: .string, isRequired: true, enumValues: ["fullRestore"], summary: "Closed restore intent. It requests the profile's complete overwrite contract and cannot name partitions, addresses or tools."),
        CatalogFieldDescriptor(name: "verification", type: .string, isRequired: false, enumValues: ["basic", "full"], summary: "Post-restore verification depth. `full` additionally captures bounded diagnostics after required readback and rebind checks.", defaultValue: .string("full"))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "flashReport", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "postFlashFacts", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-image-bundle", kind: .verifyArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "hash-images", kind: .hashFile, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-flash-intent", kind: .requestConfirmation, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "enter-loader-mode", kind: .enterUpdater, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-disconnect", kind: .waitForDisconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-reconnect", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-loader-identity", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "flash-partitions", kind: .flashPartition, effect: .destructive, cancellation: .criticalNonInterruptible, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "verify-flash-readback", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "reboot-device", kind: .rebootDevice, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-for-hdc", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-and-verify-build", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-post-flash-diagnostics", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 1800,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "flash-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-facts.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default)
      ],
      profiles: ["dayu200"],
      completeOverwriteRecovery: CatalogCompleteOverwriteRecoveryDescriptor(
        contractVersion: "1.0.0",
        profiles: [CatalogCompleteOverwriteRecoveryProfileDescriptor(reference: "dayu200", coveredEffects: ["partition:uboot", "partition:resource", "partition:boot_linux", "partition:ramdisk", "partition:system", "partition:vendor", "partition:updater", "partition:chip_ckm", "partition:userdata"])],
        overwriteStepID: "flash-partitions",
        verificationStepIDs: ["verify-flash-readback", "reboot-device", "wait-for-hdc", "rebind-and-verify-build"])
    ),
    CatalogOperationDescriptor(
      id: "flash.recommission",
      version: 1,
      title: "Recommission one expired archived unknown DAYU200 with an independent recovery budget and verified hardware identity chain",
      provider: .arkforge,
      minimumEffect: .destructive,
      permittedEffects: [.destructive],
      authorization: [.destructive: .runtimeCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "artifactLease", type: .artifactLease, isRequired: true, summary: "Trusted full-restore image bundle lease; Runtime resolves immutable Artifact bytes before authorization."),
        CatalogFieldDescriptor(name: "deviceProfileRef", type: .string, isRequired: true, enumValues: ["dayu200"], summary: "Published device profile reference selected after target admission; DAYU200 is the currently published profile."),
        CatalogFieldDescriptor(name: "failedRecommissionJobId", type: .string, isRequired: false, summary: "Explicit reference to the first consumed, expired and durably unknown recommission. Runtime may allocate exactly one controlled retry, preserving both histories and requiring their complete coverage. Requires restorationArtifactLease and the closed preboot verification plan."),
        CatalogFieldDescriptor(name: "intent", type: .string, isRequired: true, enumValues: ["fullRestore"], summary: "Closed restore intent. It requests the profile's complete overwrite contract and cannot name partitions, addresses or tools."),
        CatalogFieldDescriptor(name: "restorationArtifactLease", type: .artifactLease, isRequired: false, summary: "Immutable original-ramdisk restoration bundle for a controlled retry. Runtime pins the complete 4 MiB restoration and its verification into the same 1800-second budget before dispatch."),
        CatalogFieldDescriptor(name: "retainedJobId", type: .string, isRequired: true, summary: "One completed retained-risk archive. Runtime validates its unchanged history, expiry and complete uncertain-effect coverage; callers provide no proof or budget."),
        CatalogFieldDescriptor(name: "verification", type: .string, isRequired: true, enumValues: ["full"], summary: "Full readback, reboot, build and hardware identity-chain verification are mandatory.", defaultValue: .string("full"))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "flashReport", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "postFlashFacts", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-image-bundle", kind: .verifyArtifact, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "hash-images", kind: .hashFile, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-flash-intent", kind: .requestConfirmation, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "enter-loader-mode", kind: .enterUpdater, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-disconnect", kind: .waitForDisconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-loader-reconnect", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-loader-identity", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "flash-partitions", kind: .flashPartition, effect: .destructive, cancellation: .criticalNonInterruptible, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "verify-flash-readback", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "reboot-device", kind: .rebootDevice, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "wait-for-hdc", kind: .waitForReconnect, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "rebind-and-verify-build", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "capture-post-flash-diagnostics", kind: .captureRemoteStdout, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: true, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-diagnostics", actionID: "boundedHilog")),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 1800,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "flash-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-facts.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "post-flash-hilog.txt", role: .raw, mediaType: "text/plain", privacy: .sensitive, isRequired: false, retentionClass: .default)
      ],
      profiles: ["dayu200"],
      completeOverwriteRecovery: CatalogCompleteOverwriteRecoveryDescriptor(
        contractVersion: "1.0.0",
        profiles: [CatalogCompleteOverwriteRecoveryProfileDescriptor(reference: "dayu200", coveredEffects: ["partition:uboot", "partition:resource", "partition:boot_linux", "partition:ramdisk", "partition:system", "partition:vendor", "partition:updater", "partition:chip_ckm", "partition:userdata"])],
        overwriteStepID: "flash-partitions",
        verificationStepIDs: ["verify-flash-readback", "reboot-device", "wait-for-hdc", "rebind-and-verify-build"])
    ),
    CatalogOperationDescriptor(
      id: "flash.restore-boot-loop",
      version: 1,
      title: "Restore the original ramdisk and independently verify its full hash",
      provider: .arkforge,
      minimumEffect: .destructive,
      permittedEffects: [.destructive],
      authorization: [.destructive: .runtimeCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "artifactLease", type: .artifactLease, isRequired: true, summary: "Immutable original image bundle. Runtime materializes only the pinned original ramdisk."),
        CatalogFieldDescriptor(name: "budgetMs", type: .integer, isRequired: true, minimum: 1000, maximum: 600000, summary: "Total maintenance execution budget in milliseconds."),
        CatalogFieldDescriptor(name: "sourceJobId", type: .string, isRequired: true, pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$", maxLength: 128, summary: "Latest durable ArkDeck Flash Job for this exact bound target.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "maintenanceResult", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "restore-ramdisk", kind: .flashPartition, effect: .destructive, cancellation: .criticalNonInterruptible, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "verify-restored-ramdisk", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "maintenance-result.json", role: .derived, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default)
      ],
      profiles: ["dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "flash.verify",
      version: 1,
      title: "Verify sealed Flash partition ranges against independent full hashes",
      provider: .arkforge,
      minimumEffect: .readOnly,
      permittedEffects: [.readOnly],
      authorization: [.readOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "budgetMs", type: .integer, isRequired: true, minimum: 1000, maximum: 600000, summary: "Total maintenance execution budget in milliseconds."),
        CatalogFieldDescriptor(name: "sourceJobId", type: .string, isRequired: true, pattern: "^[A-Za-z0-9][A-Za-z0-9._-]*$", maxLength: 128, summary: "Latest durable ArkDeck Flash Job for this exact bound target.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "maintenanceResult", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "verify-flash-readback", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "maintenance-result.json", role: .derived, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default)
      ],
      profiles: ["dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "input.keyboard",
      version: 1,
      title: "Send one private key or UTF-8 text input to the focused default display",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "inputEpochUtc", type: .string, isRequired: true, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$", maxLength: 32, summary: "UTC time of the explicit input decision. Dispatch refuses future, invalid or older-than-ten-second intents; this is not a claim of current application focus or screen capture time."),
        CatalogFieldDescriptor(name: "keyboardArtifactLease", type: .artifactLease, isRequired: true, summary: "Immutable sensitive keyboard-input JSON Import; only its lease enters the Job.")
      ],
      outputs: [

      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "inject-keyboard-input", kind: .injectKeyboardInput, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [

      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "input.long-press",
      version: 1,
      title: "Inject one long-press at exact device coordinates",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "displayHeight", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Height in device pixels of the frame the gesture was computed from. Required for the same reason as displayWidth."),
        CatalogFieldDescriptor(name: "displayId", type: .integer, isRequired: false, minimum: 0, maximum: 64, summary: "Target display for multi-display devices. Omitted lowers to the device's default display."),
        CatalogFieldDescriptor(name: "displayWidth", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Width in device pixels of the frame the gesture was computed from. Required: the device-side injector does not validate coordinates against the live panel, so a gesture the runtime cannot bound host-side is refused rather than injected. It also joins the authorized subject, so a rotation or resolution change cannot reuse the session's authorization."),
        CatalogFieldDescriptor(name: "durationMs", type: .integer, isRequired: false, minimum: 500, maximum: 2000, summary: "The caller's real press-and-hold time. The device command takes an explicit hold interval, so this value passes through unchanged; omitted, the runtime uses its own bounded default."),
        CatalogFieldDescriptor(name: "screenEpochUtc", type: .string, isRequired: false, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$", maxLength: 32, summary: "Capture time of the frame the user acted on. The runtime refuses a gesture whose frame is older than its freshness bound at dispatch, so an input that waited behind a queue is discarded rather than landing late on a screen that has moved on."),
        CatalogFieldDescriptor(name: "x", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel X of the long-press, anchored at the pointer-down position after content-rect mapping; never a raw host coordinate."),
        CatalogFieldDescriptor(name: "y", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel Y of the long-press, anchored at the pointer-down position.")
      ],
      outputs: [

      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "inject-pointer-input", kind: .injectPointerInput, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [

      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "input.swipe",
      version: 1,
      title: "Inject one swipe between exact device coordinates",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "displayHeight", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Height in device pixels of the frame the gesture was computed from. Required for the same reason as displayWidth."),
        CatalogFieldDescriptor(name: "displayId", type: .integer, isRequired: false, minimum: 0, maximum: 64, summary: "Target display for multi-display devices. Omitted lowers to the device's default display."),
        CatalogFieldDescriptor(name: "displayWidth", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Width in device pixels of the frame the gesture was computed from. Required: the device-side injector does not validate coordinates against the live panel, so a gesture the runtime cannot bound host-side is refused rather than injected. It also joins the authorized subject, so a rotation or resolution change cannot reuse the session's authorization."),
        CatalogFieldDescriptor(name: "durationMs", type: .integer, isRequired: true, minimum: 80, maximum: 2000, summary: "The caller's real pointer-down-to-up hold time. The device command takes a velocity in px/s, so the provider derives it from this duration and records the conversion in the verified summary; the duration itself is never invented."),
        CatalogFieldDescriptor(name: "fromX", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel X of the pointer-down position after content-rect mapping; never a raw host coordinate."),
        CatalogFieldDescriptor(name: "fromY", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel Y of the pointer-down position."),
        CatalogFieldDescriptor(name: "screenEpochUtc", type: .string, isRequired: false, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$", maxLength: 32, summary: "Capture time of the frame the user acted on. The runtime refuses a gesture whose frame is older than its freshness bound at dispatch, so an input that waited behind a queue is discarded rather than landing late on a screen that has moved on."),
        CatalogFieldDescriptor(name: "toX", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel X of the pointer-up position."),
        CatalogFieldDescriptor(name: "toY", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel Y of the pointer-up position.")
      ],
      outputs: [

      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "inject-pointer-input", kind: .injectPointerInput, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [

      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "input.tap",
      version: 1,
      title: "Inject one tap at exact device coordinates",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "displayHeight", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Height in device pixels of the frame the gesture was computed from. Required for the same reason as displayWidth."),
        CatalogFieldDescriptor(name: "displayId", type: .integer, isRequired: false, minimum: 0, maximum: 64, summary: "Target display for multi-display devices. Omitted lowers to the device's default display."),
        CatalogFieldDescriptor(name: "displayWidth", type: .integer, isRequired: true, minimum: 1, maximum: 32767, summary: "Width in device pixels of the frame the gesture was computed from. Required: the device-side injector does not validate coordinates against the live panel, so a gesture the runtime cannot bound host-side is refused rather than injected. It also joins the authorized subject, so a rotation or resolution change cannot reuse the session's authorization."),
        CatalogFieldDescriptor(name: "screenEpochUtc", type: .string, isRequired: false, pattern: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\\.[0-9]{1,6})?Z$", maxLength: 32, summary: "Capture time of the frame the user acted on. The runtime refuses a gesture whose frame is older than its freshness bound at dispatch, so an input that waited behind a queue is discarded rather than landing late on a screen that has moved on."),
        CatalogFieldDescriptor(name: "x", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel X of the tap. The caller anchors this at the pointer-down position after content-rect mapping; it is never a raw host coordinate."),
        CatalogFieldDescriptor(name: "y", type: .integer, isRequired: true, minimum: 0, maximum: 32767, summary: "Device-pixel Y of the tap, anchored at the pointer-down position.")
      ],
      outputs: [

      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "inject-pointer-input", kind: .injectPointerInput, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [

      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "observe.device",
      version: 1,
      title: "Observe host tool, HDC server and bound device facts",
      provider: .hdc,
      minimumEffect: .readOnly,
      permittedEffects: [.readOnly],
      authorization: [.readOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceSharedReadOnly,
      inputs: [
        CatalogFieldDescriptor(name: "includeBootContext", type: .boolean, isRequired: false, summary: "Read a coherent boot ID, uptime and optional RAM-only reboot fault marker. A requested snapshot must verify successfully.", defaultValue: .bool(false)),
        CatalogFieldDescriptor(name: "refreshServerFacts", type: .boolean, isRequired: false, summary: "Re-probe HDC server facts even when a fresh snapshot exists.", defaultValue: .bool(true))
      ],
      outputs: [
        CatalogFieldDescriptor(name: "bindingSnapshot", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "bootContext", type: .artifactReference, isRequired: false),
        CatalogFieldDescriptor(name: "deviceFacts", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "toolFacts", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "probe-host-tool", kind: .probeHostTool, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "probe-hdc-server", kind: .probeHDCServer, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "read-boot-context", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "bootContext")),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "device-facts.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "tool-facts.json", role: .raw, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "binding-snapshot.json", role: .derived, mediaType: "application/json", privacy: .sensitive, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "boot-context.json", role: .raw, mediaType: "application/json", privacy: .sensitive, isRequired: false, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "port-forward.create",
      version: 1,
      title: "Create and verify one target-bound HDC TCP port rule",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "direction", type: .string, isRequired: true, enumValues: ["forward", "reverse"], summary: "Which way the rule points. `forward` lowers to hdc `fport` — a host port reaching a device port; `reverse` lowers to `rport` — a device port reaching a host port."),
        CatalogFieldDescriptor(name: "localPort", type: .integer, isRequired: true, minimum: 1024, maximum: 65535, summary: "Port on the host side of the rule. Unprivileged range only."),
        CatalogFieldDescriptor(name: "remotePort", type: .integer, isRequired: true, minimum: 1024, maximum: 65535, summary: "Port on the device side of the rule. Unprivileged range only.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "ruleReadback", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "create-port-rule", kind: .createPortForward, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "verify-port-rule", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "port-rule-readback.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "port-forward.remove",
      version: 1,
      title: "Remove and verify one target-bound HDC TCP port rule",
      provider: .hdc,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .confirmedDevice,
      concurrencyKey: .deviceExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "direction", type: .string, isRequired: true, enumValues: ["forward", "reverse"], summary: "Which rule to remove; must match the direction the rule was created with. `forward` is hdc `fport`, `reverse` is `rport`."),
        CatalogFieldDescriptor(name: "localPort", type: .integer, isRequired: true, minimum: 1024, maximum: 65535, summary: "Host-side port of the rule to remove; must match the rule exactly."),
        CatalogFieldDescriptor(name: "remotePort", type: .integer, isRequired: true, minimum: 1024, maximum: 65535, summary: "Device-side port of the rule to remove; must match the rule exactly.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "ruleReadback", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "confirm-evidence-target", kind: .probeDevice, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "read-evidence-model", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "deviceModel")),
        CatalogStepDescriptor(stepID: "read-evidence-firmware", kind: .runApprovedRemoteRead, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none, actionReference: CatalogActionReference(catalogID: "arkdeck-remote-operations", actionID: "firmwareBuild")),
        CatalogStepDescriptor(stepID: "remove-port-rule", kind: .removePortForward, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .confirmedDevice, isOptional: false, compensation: .rollbackPublished),
        CatalogStepDescriptor(stepID: "verify-port-rule", kind: .verifyRemoteState, effect: .readOnly, cancellation: .immediate, binding: .confirmedDevice, isOptional: false, compensation: .none),
        CatalogStepDescriptor(stepID: "finalize-session", kind: .finalizeSession, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 1048576,
      preflightAttempts: 2,
      artifacts: [
        CatalogArtifactDescriptor(name: "port-rule-readback.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["openharmony-standard@1", "dayu200"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.apply-patch",
      version: 1,
      title: "Apply an Artifact-backed patch inside declared ProjectProfile globs",
      provider: .workspace,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: false,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "allowedFileGlobs", type: .stringArray, isRequired: true, maxLength: 512, maxItems: 64, summary: "Paths the patch may touch, and it may not touch anything outside them. Narrower than the project profile's own globs, never wider — the request cannot widen its own scope."),
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: false, maxLength: 128, summary: "Workspace revision the caller decided against; the provider refuses if the tree moved."),
        CatalogFieldDescriptor(name: "patchArtifactRef", type: .artifactLease, isRequired: true, summary: "Lease of the unified diff to apply, in the form `lease-v1:<jobId>:<artifactId>` from `arkdeck artifact import-workspace-patch`. Arbitrary local paths are rejected."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project. This build ships `demo-app` (the WaterFlow OpenHarmony app) and `ArkDeck` (this repository); which one a host offers depends on how its daemon was configured.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "appliedPatch", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "patchAttemptRef", type: .string, isRequired: true, maxLength: 64)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "apply-patch", kind: .applyWorkspacePatch, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .rollbackPublished)
      ],
      timeoutSeconds: 180,
      outputByteBudget: 16777216,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "applied-patch.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .pinnedUntilVerified)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.build-openharmony",
      version: 1,
      title: "Build through an exact repository-managed ProjectProfile preset",
      provider: .workspace,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: false,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "buildPresetRef", type: .string, isRequired: true, maxLength: 128, summary: "Build preset within that project's profile: `waterflow-debug` for `demo-app`, `arkdeck-debug` for `ArkDeck`. The preset owns the executable and every argument; the request selects one and supplies none."),
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: false, maxLength: 128, summary: "Workspace revision the caller decided against; the provider refuses if the tree moved."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project. This build ships `demo-app` and `ArkDeck`; which one a host offers depends on how its daemon was configured.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "buildLog", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "unsignedHap", type: .artifactReference, isRequired: false, summary: "Immutable HAP when the selected ProjectProfile declares a build product.")
      ],
      steps: [
        CatalogStepDescriptor(stepID: "build-project", kind: .buildWorkspaceOpenHarmony, effect: .deviceMutation, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "build.log", role: .log, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default),
        CatalogArtifactDescriptor(name: "unsigned.hap", role: .derived, mediaType: "application/vnd.openharmony.hap", privacy: .standard, isRequired: false, retentionClass: .pinnedUntilVerified)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.create-checkpoint",
      version: 1,
      title: "Create a rollback checkpoint object for declared workspace source",
      provider: .workspace,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .runtimeCapability],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "checkpointFilePaths", type: .stringArray, isRequired: false, maxLength: 512, maxItems: 64, summary: "Exact profile-scoped files to seal when the ProjectProfile uses an archive checkpoint instead of Git."),
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: false, maxLength: 128, summary: "Workspace revision the caller decided against; the provider refuses if the tree moved."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, summary: "Declared project to checkpoint; the provider resolves its root.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "inspection", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "create-checkpoint", kind: .createWorkspaceCheckpoint, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "checkpoint.txt", role: .raw, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.inspect-diff",
      version: 1,
      title: "Observe a bounded diff of declared workspace source",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "baseRevision", type: .string, isRequired: true, summary: "Revision expression the diff is taken against; never a path."),
        CatalogFieldDescriptor(name: "pathScope", type: .string, isRequired: true, summary: "Pathspec the provider joins to the resolved project root; never a caller path."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, summary: "Declared project this observation reads; the provider resolves its root.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "inspection", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "inspect-diff", kind: .inspectWorkspaceDiff, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "diff-summary.txt", role: .raw, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.inspect-git-status",
      version: 1,
      title: "Observe declared workspace source-control status",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, summary: "Declared project this observation reads; the provider resolves its root.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "inspection", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "inspect-git-status", kind: .inspectWorkspaceGitStatus, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "git-status.txt", role: .raw, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.inspect-source",
      version: 1,
      title: "Inspect declared workspace source for a symbol",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "fileScope", type: .string, isRequired: true, summary: "Glob the provider joins to the resolved project root; never a caller path."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, summary: "Declared project this inspection reads; the provider resolves its root."),
        CatalogFieldDescriptor(name: "symbol", type: .string, isRequired: true, summary: "Symbol or literal to locate in the declared source scope.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "inspection", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "inspect-workspace-source", kind: .inspectWorkspaceSource, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 120,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "source-inspection.txt", role: .raw, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.prepare-isolated-copy",
      version: 1,
      title: "Prepare an exact Runtime-owned isolated ProjectProfile copy",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "allowedFileGlobs", type: .stringArray, isRequired: true, maxLength: 512, maxItems: 64, summary: "Exact scopes for the copy; each must narrow the source ProjectProfile."),
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: true, pattern: "^[0-9a-f]{64}$", maxLength: 64, summary: "Exact source revision copied and remeasured before publication."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Primary ProjectProfile to copy; the provider resolves its root.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "isolatedWorkspace", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "prepare-isolated-copy", kind: .prepareWorkspaceIsolation, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "isolated-workspace.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .pinnedUntilVerified)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.read-source-range",
      version: 1,
      title: "Read a bounded line range of declared workspace source",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "filePath", type: .string, isRequired: true, summary: "Repository-relative path the ProjectProfile already declares readable."),
        CatalogFieldDescriptor(name: "lineEnd", type: .integer, isRequired: true, summary: "Last line to read; the provider bounds the span."),
        CatalogFieldDescriptor(name: "lineStart", type: .integer, isRequired: true, summary: "First line to read, one-based."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, summary: "Declared project this read belongs to; the provider resolves its root.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "inspection", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "read-source-range", kind: .readWorkspaceSourceRange, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 60,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "source-range.txt", role: .raw, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.revert-patch",
      version: 1,
      title: "Revert an exact durable workspace patch attempt",
      provider: .workspace,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: false,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: false, maxLength: 128, summary: "Workspace revision the caller decided against; the provider refuses if the tree moved."),
        CatalogFieldDescriptor(name: "patchAttemptRef", type: .string, isRequired: true, maxLength: 64, summary: "The attempt to revert, as returned in the `patchAttemptRef` summary field of the `workspace.apply-patch@1` job that applied it. The runtime reverts from its own durable copy of that patch, not from anything the caller supplies."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project. This build ships `demo-app` and `ArkDeck`; which one a host offers depends on how its daemon was configured.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "revertReport", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "revert-patch", kind: .revertWorkspacePatch, effect: .deviceMutation, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 180,
      outputByteBudget: 16777216,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "revert-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.run-tests",
      version: 1,
      title: "Run tests through an exact repository-managed ProjectProfile preset",
      provider: .workspace,
      minimumEffect: .deviceMutation,
      permittedEffects: [.deviceMutation],
      authorization: [.deviceMutation: .standingCapability],
      defaultPolicyIssuanceEnabled: false,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "expectedWorkspaceRevision", type: .string, isRequired: false, maxLength: 128, summary: "Workspace revision the caller decided against; the provider refuses if the tree moved."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project. This build ships `demo-app` and `ArkDeck`; which one a host offers depends on how its daemon was configured."),
        CatalogFieldDescriptor(name: "testPresetRef", type: .string, isRequired: true, maxLength: 128, summary: "Test preset within that project's profile: `waterflow-tests` for `demo-app`, `arkdeck-tests` for `ArkDeck`. The preset owns the executable and every argument.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "testOutput", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "run-tests", kind: .runWorkspaceTests, effect: .deviceMutation, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "test-output.log", role: .log, mediaType: "text/plain", privacy: .standard, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.sign-openharmony-hap",
      version: 1,
      title: "Sign an immutable OpenHarmony HAP with the installed local preset",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project whose signing material this uses. Availability additionally requires `arkdeck signing install` to have run for that same project."),
        CatalogFieldDescriptor(name: "signingPresetRef", type: .string, isRequired: true, maxLength: 128, summary: "Closed ArkDeck signing preset identity; it is not a path or key alias."),
        CatalogFieldDescriptor(name: "unsignedHapArtifactLease", type: .artifactLease, isRequired: true, summary: "Immutable ZIP-based unsigned HAP resolved by the Runtime Artifact store.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "signedHap", type: .artifactReference, isRequired: true),
        CatalogFieldDescriptor(name: "signingReport", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "sign-workspace-hap", kind: .signWorkspaceOpenHarmonyHap, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 600,
      outputByteBudget: 134217728,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "signed.hap", role: .derived, mediaType: "application/vnd.openharmony.hap", privacy: .standard, isRequired: true, retentionClass: .pinnedUntilVerified),
        CatalogArtifactDescriptor(name: "signing-report.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .pinnedUntilVerified)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.sweep-isolated-copies",
      version: 1,
      title: "Sweep quiescent Runtime-owned isolated ProjectProfile copies",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "dryRun", type: .boolean, isRequired: true, summary: "Classify without destroying; dispositions must match a subsequent wet sweep."),
        CatalogFieldDescriptor(name: "minimumQuiescentSeconds", type: .integer, isRequired: true, minimum: 0, maximum: 7776000, summary: "How long every referencing runtime job must already be terminal before a tree may be destroyed."),
        CatalogFieldDescriptor(name: "retainLatestCount", type: .integer, isRequired: true, minimum: 0, maximum: 64, summary: "Newest quiescent trees kept regardless of age.")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "sweepFindings", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "sweep-isolated-copies", kind: .sweepWorkspaceIsolation, effect: .hostOnly, cancellation: .atSafeBoundary, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 900,
      outputByteBudget: 1048576,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "sweep-findings.json", role: .derived, mediaType: "application/json", privacy: .standard, isRequired: true, retentionClass: .pinnedUntilVerified)
      ],
      profiles: ["workspace-host@1"]
    ),
    CatalogOperationDescriptor(
      id: "workspace.symbolize-crash",
      version: 1,
      title: "Symbolize an Artifact-backed crash through an exact ProjectProfile preset",
      provider: .workspace,
      minimumEffect: .hostOnly,
      permittedEffects: [.hostOnly],
      authorization: [.hostOnly: .defaultReadOnly],
      defaultPolicyIssuanceEnabled: true,
      binding: .none,
      concurrencyKey: .hostExclusive,
      inputs: [
        CatalogFieldDescriptor(name: "dumpArtifactRef", type: .artifactLease, isRequired: true, summary: "Lease of the crash text to symbolize, in the form `lease-v1:<jobId>:<artifactId>`. It wants an obfuscated ArkTS stack — a `crash-log.txt` published by `capture.diagnostics@1` with `crashLogName` set — not the Faultlogger index that lists entries."),
        CatalogFieldDescriptor(name: "projectRef", type: .string, isRequired: true, maxLength: 128, summary: "Registered workspace project whose source maps resolve the stack. `demo-app` is the project that ships a symbolizer."),
        CatalogFieldDescriptor(name: "symbolPresetRef", type: .string, isRequired: true, maxLength: 128, summary: "Symbolizer preset within that project's profile. `arkts-sourcemap` is the only published one, and it exists only once the daemon is configured with an analyzer (`ARKDECK_ANALYZER_PATH`, which `arkdeck agentd install`/`update` sets).")
      ],
      outputs: [
        CatalogFieldDescriptor(name: "symbolizedCrash", type: .artifactReference, isRequired: true)
      ],
      steps: [
        CatalogStepDescriptor(stepID: "symbolize-crash", kind: .symbolizeWorkspaceCrash, effect: .hostOnly, cancellation: .immediate, binding: .none, isOptional: false, compensation: .none)
      ],
      timeoutSeconds: 300,
      outputByteBudget: 67108864,
      preflightAttempts: 1,
      artifacts: [
        CatalogArtifactDescriptor(name: "symbolized-crash.txt", role: .derived, mediaType: "text/plain", privacy: .sensitive, isRequired: true, retentionClass: .default)
      ],
      profiles: ["workspace-host@1"]
    ),
  ]
}
