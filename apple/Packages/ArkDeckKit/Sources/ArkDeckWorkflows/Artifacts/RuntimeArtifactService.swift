// Runtime Artifact service boundaries.
//
// This service owns the runtime-only relationship between an executed typed
// step and the Artifact products it may publish.  Catalog declarations stay
// the public contract; these tables are deliberately private implementation
// detail, kept out of RuntimeJobEngine so admission, recovery and job-running
// code do not become the source of truth for Artifact policy.

import ArkDeckClientKit
import ArkDeckCore
import ArkDeckRuntime
import Foundation

enum RuntimeArtifactService {
  static func traceSummaryDerivation(
    name: String,
    descriptor: CatalogOperationDescriptor,
    summary: [String: String]
  ) -> RuntimeArtifactDerivation? {
    guard name == "trace-summary.json",
      descriptor.reference == AnalyzerProvider.traceSummary,
      let analyzerRef = summary["analyzerRef"],
      let analyzerVersion = summary["analyzerVersion"],
      let sourceArtifactID = summary["sourceArtifactId"],
      let sourceSHA256 = summary["sourceSha256"],
      let sourceByteCount = summary["sourceByteCount"].flatMap(Int.init),
      let toolSHA256 = summary["toolSha256"],
      let parserSHA256 = summary["parserSha256"],
      let parserVersion = summary["parserVersion"],
      let parserUpstreamRevision = summary["parserUpstreamRevision"],
      let parserBuildRecipeVersion = summary["parserBuildRecipeVersion"],
      let parserAdapterVersion = summary["parserAdapterVersion"],
      let schemaAdapterVersion = summary["schemaAdapterVersion"],
      let indexSchemaVersion = summary["indexSchemaVersion"].flatMap(Int.init),
      let timeoutMs = summary["requestTimeoutMs"].flatMap(Int.init),
      let maxRows = summary["requestMaxRows"].flatMap(Int.init),
      let maxEvents = summary["requestMaxEvents"].flatMap(Int.init),
      let maxOutputBytes = summary["requestMaxOutputBytes"].flatMap(Int.init)
    else { return nil }
    return RuntimeArtifactDerivation(
      analyzerRef: analyzerRef, analyzerVersion: analyzerVersion,
      sourceArtifactID: sourceArtifactID, sourceSHA256: sourceSHA256,
      sourceByteCount: sourceByteCount, toolSHA256: toolSHA256,
      parserSHA256: parserSHA256, parserVersion: parserVersion,
      parserUpstreamRevision: parserUpstreamRevision,
      parserBuildRecipeVersion: parserBuildRecipeVersion,
      parserAdapterVersion: parserAdapterVersion,
      schemaAdapterVersion: schemaAdapterVersion, indexSchemaVersion: indexSchemaVersion,
      timeoutMs: timeoutMs, maxRows: maxRows, maxEvents: maxEvents,
      maxOutputBytes: maxOutputBytes)
  }

  static func traceAnalysisDerivation(
    name: String,
    descriptor: CatalogOperationDescriptor,
    summary: [String: String]
  ) -> RuntimeArtifactDerivation? {
    func optionalInt64(_ key: String) -> (present: Bool, value: Int64?) {
      guard let raw = summary[key] else { return (false, nil) }
      if raw == "null" { return (true, nil) }
      guard let value = Int64(raw) else { return (false, nil) }
      return (true, value)
    }
    let timestamp = optionalInt64("requestTimestampNs")
    let start = optionalInt64("requestStartNs")
    let end = optionalInt64("requestEndNs")
    let processKey = optionalInt64("requestProcessKey")
    let pid = optionalInt64("requestPid")
    let threadKey = optionalInt64("requestThreadKey")
    let tid = optionalInt64("requestTid")
    guard name == "trace-analysis.json",
      descriptor.reference == AnalyzerProvider.traceAnalysis,
      let analyzerRef = summary["analyzerRef"],
      let analyzerVersion = summary["analyzerVersion"],
      let sourceArtifactID = summary["sourceArtifactId"],
      let sourceSHA256 = summary["sourceSha256"],
      let sourceByteCount = summary["sourceByteCount"].flatMap(Int.init),
      let toolSHA256 = summary["toolSha256"],
      let parserSHA256 = summary["parserSha256"],
      let parserVersion = summary["parserVersion"],
      let parserUpstreamRevision = summary["parserUpstreamRevision"],
      let parserBuildRecipeVersion = summary["parserBuildRecipeVersion"],
      let parserAdapterVersion = summary["parserAdapterVersion"],
      let schemaAdapterVersion = summary["schemaAdapterVersion"],
      let indexSchemaVersion = summary["indexSchemaVersion"].flatMap(Int.init),
      let timeoutMs = summary["requestTimeoutMs"].flatMap(Int.init),
      let maxRows = summary["requestMaxRows"].flatMap(Int.init),
      let maxEvents = summary["requestMaxEvents"].flatMap(Int.init),
      let maxOutputBytes = summary["requestMaxOutputBytes"].flatMap(Int.init),
      let requestCommand = summary["requestCommand"],
      let requestKind = summary["requestKind"],
      timestamp.present, start.present, end.present, processKey.present,
      pid.present, threadKey.present, tid.present,
      let thresholdNs = summary["requestThresholdNs"].flatMap(Int64.init),
      let limit = summary["requestLimit"].flatMap(Int.init)
    else { return nil }
    return RuntimeArtifactDerivation(
      analyzerRef: analyzerRef, analyzerVersion: analyzerVersion,
      sourceArtifactID: sourceArtifactID, sourceSHA256: sourceSHA256,
      sourceByteCount: sourceByteCount, toolSHA256: toolSHA256,
      parserSHA256: parserSHA256, parserVersion: parserVersion,
      parserUpstreamRevision: parserUpstreamRevision,
      parserBuildRecipeVersion: parserBuildRecipeVersion,
      parserAdapterVersion: parserAdapterVersion,
      schemaAdapterVersion: schemaAdapterVersion, indexSchemaVersion: indexSchemaVersion,
      timeoutMs: timeoutMs, maxRows: maxRows, maxEvents: maxEvents,
      maxOutputBytes: maxOutputBytes,
      requestCommand: requestCommand, requestKind: requestKind,
      requestTimestampNs: timestamp.value, requestStartNs: start.value,
      requestEndNs: end.value, requestProcessKey: processKey.value,
      requestPID: pid.value, requestThreadKey: threadKey.value,
      requestTID: tid.value,
      requestThresholdNs: thresholdNs, requestLimit: limit)
  }

  /// Declared products whose bytes come from a device file transfer rather
  /// than from a captured stream. They publish from the host file the
  /// dispatcher measured, and a missing file is a recorded absence — there
  /// is no path from "the step ran" to a published trace.
  static let fileBackedArtifacts: Set<String> = [
    "trace.htrace", "screenshot.png", "screenshot.jpeg", "frames.tar",
    "signed.hap", "unsigned.hap",
  ]

  /// A confirmed process failure still owns useful bounded diagnostics.
  /// Publishing those bytes does not turn the Job into success; it prevents
  /// the failure path from discarding the only actionable build/test output.
  static let failedDiagnosticArtifactOperations: Set<String> = [
    "workspace.build-openharmony@1",
    "workspace.run-tests@1",
  ]

  static let workspaceOperationReferences: Set<String> = [
    "workspace.prepare-isolated-copy@1",
    "workspace.sweep-isolated-copies@1",
    "workspace.apply-patch@1",
    "workspace.build-openharmony@1",
    "workspace.create-checkpoint@1",
    "workspace.revert-patch@1",
    "workspace.run-tests@1",
    OpenHarmonyLocalSigning.operationReference,
    "workspace.symbolize-crash@1",
  ]

  /// Received text products must go through the redacting publication path.
  static let receivedRedactedArtifacts: Set<String> = ["ui-tree.json"]

  /// Which step produces which declared Artifact. This stays outside the
  /// Catalog schema because it is a runtime publication implementation detail.
  static let artifactMapping: [String: [String: [String]]] = [
    "analyzer.extract-crash-signature@1": [
      "extract-crash-signature": ["crash-signature.json"]
    ],
    "analyzer.summarize-hilog@1": [
      "summarize-hilog": ["hilog-summary.json"]
    ],
    "analyzer.summarize-trace@1": [
      "summarize-trace": ["trace-summary.json"]
    ],
    "analyzer.analyze-trace@1": [
      "analyze-trace": ["trace-analysis.json"]
    ],
    "workspace.inspect-source@1": [
      "inspect-workspace-source": ["source-inspection.txt"]
    ],
    // The three reads below declare a required Artifact in the Catalog but had
    // no entry here, so the bytes they observed were never published and the
    // required product was silently absent. Same omission as the missing
    // journal arms in `RuntimeJobEngine`: a published operation depends on two
    // hand-maintained tables, and neither is checked against the Catalog.
    "workspace.inspect-git-status@1": [
      "inspect-git-status": ["git-status.txt"]
    ],
    "workspace.inspect-diff@1": [
      "inspect-diff": ["diff-summary.txt"]
    ],
    "workspace.read-source-range@1": [
      "read-source-range": ["source-range.txt"]
    ],
    "workspace.prepare-isolated-copy@1": [
      "prepare-isolated-copy": ["isolated-workspace.json"]
    ],
    "workspace.sweep-isolated-copies@1": [
      "sweep-isolated-copies": ["sweep-findings.json"]
    ],
    "workspace.apply-patch@1": [
      "apply-patch": ["applied-patch.json"]
    ],
    "workspace.build-openharmony@1": [
      "build-project": ["build.log", "unsigned.hap"]
    ],
    OpenHarmonyLocalSigning.operationReference: [
      "sign-workspace-hap": ["signed.hap", "signing-report.json"]
    ],
    "workspace.create-checkpoint@1": [
      "create-checkpoint": ["checkpoint.txt"]
    ],
    "workspace.run-tests@1": [
      "run-tests": ["test-output.log"]
    ],
    "workspace.symbolize-crash@1": [
      "symbolize-crash": ["symbolized-crash.txt"]
    ],
    "workspace.revert-patch@1": [
      "revert-patch": ["revert-report.json"]
    ],
    "observe.device@1": [
      "probe-host-tool": ["tool-facts.json"],
      "read-evidence-firmware": ["device-facts.json", "binding-snapshot.json"],
      "read-boot-context": ["boot-context.json"],
    ],
    "capture.screen-sequence@1": [
      "receive-screen-sequence": ["frames.tar"]
    ],
    "capture.diagnostics@1": [
      "observe-application-liveness": ["application-liveness.json"],
      "capture-hilog": ["hilog.txt"],
      "capture-ui-dump": ["ui-dump.json"],
      "capture-advanced-ui-dump": ["advanced-dump.txt"],
      "receive-trace-artifact": ["trace.htrace"],
      "receive-ui-tree": ["ui-tree.json"],
      // Whichever encoding was asked for. Both are declared and both are
      // optional: a capture publishes the one it took, and the other's
      // absence is a recorded absence rather than a missing product.
      "receive-screenshot": ["screenshot.png", "screenshot.jpeg"],
      "capture-crash-index": ["crash-index.txt"],
      "capture-crash-log": ["crash-log.txt"],
    ],
    "capture.diagnostic-session@1": [
      "capture-hilog": ["hilog.txt"],
      "receive-trace-artifact": ["trace.htrace"],
    ],
    "debug.template@1": [
      "run-debug-template": ["template-output.txt", "template-report.json"]
    ],
    "debug.hap@1": [
      "package-readback": ["install-readback.json"],
      "process-readback": ["process-readback.json"],
      "capture-diagnostics": ["debug-hilog.txt"],
    ],
    "port-forward.create@1": [
      "verify-port-rule": ["port-rule-readback.json"]
    ],
    "port-forward.remove@1": [
      "verify-port-rule": ["port-rule-readback.json"]
    ],
    "deploy.native-library.app-owned@1": [
      "atomic-publish": ["publish-report.json"],
      "verify-loaded-library": ["verification-report.json"],
    ],
    ArkForgeFlashOperation.canonicalReference: [
      "rebind-and-verify-build": ["post-flash-facts.json"],
      "capture-post-flash-diagnostics": ["post-flash-hilog.txt"],
    ],
    "flash.recommission@1": [
      "rebind-and-verify-build": ["post-flash-facts.json"],
      "capture-post-flash-diagnostics": ["post-flash-hilog.txt"],
    ],
    "flash.verify@1": [
      "verify-flash-readback": ["maintenance-result.json"]
    ],
    "flash.restore-boot-loop@1": [
      "verify-restored-ramdisk": ["maintenance-result.json"]
    ],
  ]

  /// Products synthesized at finalization rather than by one typed step.
  static let finalizeArtifacts: [String: [String]] = [
    "capture.diagnostics@1": [
      "capture.log", "markers.json", "artifact-index.json", "capture-summary.json",
    ],
    "capture.diagnostic-session@1": [
      "capture.log", "markers.json", "artifact-index.json", "capture-summary.json",
      "diagnostic-session.json",
    ],
    "capture.screen-sequence@1": ["sequence.json"],
    ArkForgeFlashOperation.canonicalReference: ["flash-report.json"],
    "flash.recommission@1": ["flash-report.json"],
  ]

  /// Names that are two encodings of one product rather than two products.
  ///
  /// A step publishes exactly one of a group - whichever it received - and the
  /// other's absence is not a missing product. Without this the screenshot leg
  /// would publish both names from the same bytes, so a PNG capture would also
  /// produce a `screenshot.jpeg` holding PNG bytes.
  ///
  /// Deliberately not "any step with several names": signing publishes a HAP
  /// and a report from one step, and those are two products.
  static let alternativeArtifactGroups: [Set<String>] = [
    ["screenshot.png", "screenshot.jpeg"]
  ]

  /// The one name in `mapping` that a step actually produced, with the
  /// alternatives it did not take removed.
  ///
  /// Decided from the request rather than from the received file's name: the
  /// request is what the device was told, and the same field the provider read
  /// when it chose the flag and the suffix. Reading the landed file's name
  /// instead would make this depend on something a test double gets to
  /// choose - which is how the first version of this passed against a fake
  /// and dropped the real product.
  static func publishableArtifacts(
    mapping: [String], requestInputs: [String: JSONValue]
  ) -> [String] {
    var encoding = "png"
    if case .string(let requested)? = requestInputs["screenshotImageType"],
      ["png", "jpeg"].contains(requested)
    {
      encoding = requested
    }
    return mapping.filter { name in
      guard let group = alternativeArtifactGroups.first(where: { $0.contains(name) }),
        mapping.contains(where: { $0 != name && group.contains($0) })
      else { return true }
      return name.hasSuffix("." + encoding)
    }
  }

  static func artifacts(reference: String, stepID: String) -> [String]? {
    let key = ArkForgeFlashOperation.canonicalReference(for: reference) ?? reference
    return artifactMapping[key]?[stepID]
  }

  static func finalArtifacts(reference: String) -> [String]? {
    let key = ArkForgeFlashOperation.canonicalReference(for: reference) ?? reference
    return finalizeArtifacts[key]
  }

  /// A Runtime without an Artifact store cannot admit an operation whose
  /// contract consumes or produces durable Artifact bytes. Keep this derived
  /// from the same publication tables used at execution so a new mapped
  /// product cannot accidentally inherit an optional-store admission path.
  static func requiresArtifactStore(reference: String) -> Bool {
    workspaceOperationReferences.contains(reference)
      || artifactsByOperation(reference: reference) != nil
      || finalArtifacts(reference: reference) != nil
  }

  private static func artifactsByOperation(
    reference: String
  ) -> [String: [String]]? {
    let key = ArkForgeFlashOperation.canonicalReference(for: reference) ?? reference
    return artifactMapping[key]
  }

  /// The marks on a capture's timeline, and what the runtime could and could
  /// not derive for itself.
  ///
  /// A manual mark is an annotation on host time that reached no device. An
  /// automatic one is derived here from facts the run already established -
  /// not from re-reading the artifacts, which this composer holds only the
  /// metadata of. What that rules out is stated in the document rather than
  /// left to be inferred from an empty list: a reader who finds no frame
  /// marker should learn that nothing looked, not conclude that nothing
  /// happened.
  static func markersDocument(
    record: RuntimeJobRecord,
    recorded: [RuntimeArtifactMetadata],
    diagnosticDocument: RuntimeDiagnosticSessionDocument? = nil
  ) throws -> Data {
    var marks: [JSONValue] = []

    if let diagnosticDocument {
      for marker in diagnosticDocument.markers {
        var entry: [String: JSONValue] = [
          "kind": .string("manual"),
          "markerId": .string(marker.markerId),
          "atHostUTC": .string(marker.atHostUTC),
          "offsetFromReadyMs": .integer(Int64(marker.offsetMs)),
        ]
        if let label = marker.label { entry["label"] = .string(label) }
        marks.append(.object(entry))
      }
    }

    if case .array(let requested)? = record.request.inputs["markers"] {
      for case .string(let raw) in requested {
        let parts = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        var mark: [String: JSONValue] = [
          "kind": .string("manual"),
          "atHostUTC": .string(String(parts[0])),
        ]
        if parts.count == 2, !parts[1].isEmpty { mark["label"] = .string(String(parts[1])) }
        marks.append(.object(mark))
      }
    }

    // A crash log that arrived with bytes in it is a fact about this window,
    // and the run already knows it without opening the file.
    if let crash = recorded.first(where: { $0.name == "crash-log.txt" }),
      crash.status.isPublished, crash.byteCount > 0
    {
      marks.append(
        .object([
          "kind": .string("auto"),
          "trigger": .string("crashLogCaptured"),
          "evidenceArtifact": .string(crash.name),
          "evidenceByteCount": .integer(Int64(crash.byteCount)),
        ]))
    }
    for entry in record.timeline where entry.hasPrefix("failed ") {
      marks.append(
        .object([
          "kind": .string("auto"),
          "trigger": .string("stepFailed"),
          "detail": .string(entry),
        ]))
    }

    var document: [String: JSONValue] = [
      "documentType": .string("arkdeck-diagnostic-markers"),
      "schemaVersion": .string("1.0.0"),
      "jobId": .string(record.jobID),
      "markers": .array(marks),
      // Absence of a marker kind must not read as absence of the thing.
      "notDerived": .array([
        .object([
          "kind": .string("frameDeadline"),
          "reason": .string(
            "deriving it means reading the trace, and finalization holds artifact metadata "
              + "rather than artifact bytes"),
        ]),
        .object([
          "kind": .string("logKeyword"),
          "reason": .string(
            "deriving it means reading the captured log, which finalization does not open"),
        ]),
      ]),
    ]

    if let observation = diagnosticDocument?.clockObservation {
      document["clockObservation"] = try observation.jsonValue()
    }

    // The ring's coverage anchor, when this capture armed one. The document
    // records what to look for and where; it does not claim the search
    // succeeded, because the runtime never opened the trace.
    let isInteractiveSession =
      record.operationReference == RuntimeDiagnosticSessionDocument.operationReference
    if isInteractiveSession || record.request.inputs["ringBuffered"] == .bool(true) {
      let stepID = isInteractiveSession ? "capture-session-trace" : "capture-trace"
      let anchor = HDCTraceCaptureRequest.anchor(
        sessionID: record.jobID, stepID: stepID)
      let trace = recorded.first { $0.name == "trace.htrace" }
      var coverage: [String: JSONValue] = [
        "anchor": .string(record.ringCoverage?.anchor ?? anchor),
        "writtenIntoTheDeviceRingAt": .string(stepID),
        "checkAgainst": .string("trace.htrace"),
        "traceStatus": .string(trace?.status.isPublished == true ? "published" : "absent"),
        "how": .string(
          "the anchor marks where this snapshot reaches back to; finding it in the trace "
            + "is a string search, no decoder needed"),
      ]
      // The verdict already asked the ring whether it was holding the anchor,
      // so that answer travels here as a fact. Where it did not - an older
      // record, a capture whose trace step never reported - the document says
      // the check did not happen rather than implying either outcome.
      if let proved = record.ringCoverage {
        coverage["ringHeldAnchor"] = .bool(proved.ringHeldAnchor)
      } else {
        coverage["ringHeldAnchor"] = .string("notEstablished")
      }
      document["coverage"] = .object(coverage)
    }

    let encoder = CanonicalJSONEncoders.canonicalPretty()
    return try encoder.encode(JSONValue.object(document))
  }

  static func sequenceBudget(
    descriptor: CatalogOperationDescriptor, inputs: [String: JSONValue]
  ) -> Int {
    guard case .integer(let bytes)? = CatalogOperationEffectResolver.resolvedInputValue(
      "totalArtifactByteBudget", descriptor: descriptor, inputs: inputs)
    else { return 0 }
    return Int(bytes)
  }

  /// Count the two immutable names once, including when replay sees a
  /// published member. The store independently verifies digests on retries.
  static func sequenceRefusal(
    archiveBytes: Int, indexBytes: Int, budget: Int, recorded: [RuntimeArtifactMetadata]
  ) -> String? {
    var names = Set<String>()
    for entry in recorded where entry.status.isPublished {
      guard names.insert(entry.name).inserted,
        (entry.name == "frames.tar" && entry.byteCount == archiveBytes)
          || (entry.name == "sequence.json" && entry.byteCount == indexBytes)
      else { return "inconsistent recording Artifact inventory" }
    }
    guard archiveBytes > 0, indexBytes > 0, archiveBytes <= budget,
      indexBytes <= budget - archiveBytes
    else {
      let product = archiveBytes > budget ? "frames.tar" : "sequence.json"
      return "recording budget \(budget) exceeded at \(product): frames.tar \(archiveBytes), sequence.json \(indexBytes)"
    }
    return nil
  }

  /// What the run achieved, published so the frames can be laid out on the
  /// spacing they were actually taken at.
  ///
  /// Nothing downstream can reconstruct this: the device's wall clock reads
  /// years off the host's, so the frames carry no usable instants of their
  /// own, and the archive is only bytes in an order. Without this a composed
  /// recording would have to invent a cadence.
  static func sequenceDocument(record: RuntimeJobRecord) throws -> Data {
    var document: [String: JSONValue] = ["schemaVersion": .string("1.0.0")]
    if let sequence = record.screenSequence {
      document["requestedFrameCount"] = .integer(Int64(sequence.requestedFrameCount))
      document["capturedFrameCount"] = .integer(Int64(sequence.capturedFrameCount))
      document["frameDurationsSeconds"] = .array(
        sequence.frameDurationsSeconds.map(JSONValue.number))
      document["observedFramesPerSecond"] = .number(sequence.framesPerSecond)
      // A run that lost frames says so here rather than leaving a caller to
      // notice the archive is short.
      document["framesMissing"] = .integer(
        Int64(max(0, sequence.requestedFrameCount - sequence.capturedFrameCount)))
    } else {
      // Recorded as an absence, never as an empty run: "nothing measured" and
      // "measured nothing" are different, and only one of them is a recording.
      document["measured"] = .bool(false)
      document["reason"] = .string("the capture step published no observed frame timings")
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    return try encoder.encode(JSONValue.object(document))
  }

  static func diagnosticSessionDocument(
    record: RuntimeJobRecord,
    diagnosticDocument: RuntimeDiagnosticSessionDocument?
  ) throws -> Data {
    var fields: [String: JSONValue]
    if let diagnosticDocument, case .object(let encoded) = try diagnosticDocument.jsonValue() {
      fields = encoded
    } else {
      fields = [
        "schemaVersion": .string("1.0.0"),
        "jobId": .string(record.jobID),
        "phase": .string("notStarted"),
        "markers": .array([]),
      ]
    }
    fields["documentType"] = .string("arkdeck-diagnostic-session")
    fields["operationReference"] = .string(RuntimeDiagnosticSessionDocument.operationReference)
    fields["alignment"] = .string("cannotAlign")
    let hasArmed: Bool
    if case .string? = fields["armedAtHostUTC"] { hasArmed = true } else { hasArmed = false }
    fields["traceReadiness"] = .string(
      hasArmed ? "verifiedUniqueRingAnchor" : "notEstablished")
    fields["hilogCoverage"] = .string("retrospectiveDrainOnly")
    fields["markerScreenshots"] = .string("notCaptured")
    return try CanonicalJSONEncoders.canonicalPretty().encode(JSONValue.object(fields))
  }

  static func finalArtifactContents(
    name: String,
    descriptor: CatalogOperationDescriptor,
    record: RuntimeJobRecord,
    recorded: [RuntimeArtifactMetadata],
    finalizeArtifactNames: [String],
    completedStepIDs: Set<String>,
    diagnosticDocument: RuntimeDiagnosticSessionDocument? = nil
  ) throws -> Data {
    let isDiagnosticCapture =
      descriptor.reference == "capture.diagnostics@1"
      || descriptor.reference == RuntimeDiagnosticSessionDocument.operationReference
    if isDiagnosticCapture, name == "capture.log" {
      return Data((record.timeline.joined(separator: "\n") + "\n").utf8)
    }
    if isDiagnosticCapture, name == "markers.json" {
      return try markersDocument(
        record: record, recorded: recorded, diagnosticDocument: diagnosticDocument)
    }
    if descriptor.reference == RuntimeDiagnosticSessionDocument.operationReference,
      name == "diagnostic-session.json"
    {
      return try diagnosticSessionDocument(
        record: record, diagnosticDocument: diagnosticDocument)
    }
    if descriptor.reference == "capture.screen-sequence@1", name == "sequence.json" {
      return try sequenceDocument(record: record)
    }
    var perArtifact: [String: JSONValue] = [:]
    for declaration in descriptor.artifacts
    where !finalizeArtifactNames.contains(declaration.name) {
      let match = recorded.first { $0.name == declaration.name }
      let state: String
      var detail: String?
      switch match?.status {
      case .some(.published): state = "published"
      case .some(.missing(let reason)):
        state = "missing"
        detail = reason
      case .some(.truncated(let atBytes)):
        state = "truncated"
        detail = "at \(atBytes) bytes"
      case nil:
        state = "missing"
        detail = "never produced"
      }
      var entry: [String: JSONValue] = [
        "status": .string(state),
        "required": .bool(declaration.isRequired),
      ]
      if let detail { entry["detail"] = .string(detail) }
      if let match, match.status.isPublished {
        entry["artifactId"] = .string(match.artifactID)
        entry["byteCount"] = .integer(Int64(match.byteCount))
        entry["sha256"] = .string(match.sha256)
      }
      perArtifact[declaration.name] = .object(entry)
    }
    let missingRequired = descriptor.artifacts.filter { declaration in
      guard declaration.isRequired,
        !finalizeArtifactNames.contains(declaration.name)
      else { return false }
      return recorded.first { $0.name == declaration.name }?.status.isPublished != true
    }
    var payload: [String: JSONValue] = [
      "operation": .string(descriptor.reference),
      "jobId": .string(record.jobID),
      "artifacts": .object(perArtifact),
    ]
    if !name.contains("index") {
      payload["completeness"] = .string(
        missingRequired.isEmpty ? "complete" : "incomplete")
      payload["missingRequired"] = .array(
        missingRequired.map { .string($0.name) })
    }
    if ArkForgeFlashOperation.contains(descriptor.reference) {
      appendFlashArtifactLineage(to: &payload, record: record)
      payload["verifiedSteps"] = .array(
        completedStepIDs.sorted().map { .string($0) })
      var requestFields: [String: JSONValue] = [:]
      requestFields = (try? ArkForgeFlashRequest.canonicalInputs(
        submittedReference: descriptor.reference,
        inputs: record.request.inputs)) ?? [:]
      payload["request"] = .object(requestFields)
    }
    if isDiagnosticCapture,
      case .array(let requestedTags)? = record.request.inputs["traceCategories"],
      !requestedTags.isEmpty
    {
      let beforeByName = Dictionary(
        uniqueKeysWithValues: (record.traceProbeBefore?.parameters ?? []).map { ($0.name, $0) })
      let afterByName = Dictionary(
        uniqueKeysWithValues: (record.traceProbeAfter?.parameters ?? []).map { ($0.name, $0) })
      let parameterRecords: [JSONValue] = TraceDebugParameterCatalog.definitions.map { definition in
        .object([
          "name": .string(definition.name),
          "desired": .string(definition.profileValue),
          "before": traceParameterJSON(beforeByName[definition.name]),
          "after": traceParameterJSON(afterByName[definition.name]),
          "restored": .null,
        ])
      }
      var trace: [String: JSONValue] = [
        "toolIdentity": record.traceProbeBefore?.tool.map(JSONValue.string) ?? .null,
        "adapterFamily": record.traceProbeBefore?.family.map(JSONValue.string) ?? .null,
        "tags": .array(requestedTags),
        "parameters": .array(parameterRecords),
      ]
      if case .integer(let duration)? = record.request.inputs["durationSeconds"] {
        trace["durationSeconds"] = .integer(duration)
      }
      if case .integer(let buffer)? = record.request.inputs["traceBufferKB"] {
        trace["bufferKB"] = .integer(buffer)
      }
      if let raw = recorded.first(where: { $0.name == "trace.htrace" && $0.status.isPublished }) {
        trace["rawArtifactId"] = .string(raw.artifactID)
        trace["rawSha256"] = .string(raw.sha256)
        trace["rawByteCount"] = .integer(Int64(raw.byteCount))
      }
      payload["trace"] = .object(trace)
    }
    let encoder = CanonicalJSONEncoders.canonicalPretty()
    return try encoder.encode(payload)
  }

  private static func traceParameterJSON(
    _ observation: TraceRuntimeParameterObservation?
  ) -> JSONValue {
    guard let observation else { return .object(["state": .string("unobserved")]) }
    var fields: [String: JSONValue] = ["state": .string(observation.state.rawValue)]
    if let value = observation.value { fields["value"] = .string(value) }
    if let detail = observation.detail { fields["detail"] = .string(detail) }
    return .object(fields)
  }

  static func artifactContents(
    name: String,
    summary: [String: String],
    receipt: ProviderProcessReceipt,
    descriptor: CatalogOperationDescriptor,
    record: RuntimeJobRecord,
    observationWindow: ArtifactObservationWindow? = nil
  ) -> Data {
    switch name {
    case "application-liveness.json":
      var fields: [String: JSONValue] = [
        "documentType": .string("arkdeck-application-liveness"),
        "schemaVersion": .string("1.0.0"),
        "applicationRef": .string(summary["applicationRef"] ?? ""),
        "state": .string(summary["state"] ?? "UNKNOWN"),
        "reasonCode": .string(summary["reasonCode"] ?? "processReadbackUnavailable"),
        "abilityState": .string(summary["abilityState"] ?? "UNKNOWN"),
        "processState": .string(summary["processState"] ?? "UNKNOWN"),
        "pidObserved": .bool(summary["pidObserved"] == "true"),
        "sourceRuntimeJobId": .string(record.jobID),
        "sourceOperationRef": .string(descriptor.reference),
        "observedAtUtc": .string(summary["observedAtUtc"] ?? ""),
      ]
      if let revision = record.request.target.expectedBindingRevision {
        fields["targetBindingRevision"] = .integer(Int64(revision))
      }
      if let digest = summary["deployedArtifactDigest"] {
        fields["deployedArtifactDigest"] = .string(digest)
      }
      fields["observationWindow"] = .object([
        "startedAtUtc": .string(summary["observedAtUtc"] ?? ""),
        "endedAtUtc": .string(summary["observedAtUtc"] ?? ""),
      ])
      let encoder = CanonicalJSONEncoders.canonicalPretty()
      return (try? encoder.encode(fields)) ?? Data("{}".utf8)
    case "source-inspection.txt", "symbolized-crash.txt",
      "git-status.txt", "diff-summary.txt", "source-range.txt":
      // The inspection itself is the Artifact, not a synthetic summary.
      return receipt.stdout
    case "crash-signature.json"
    where descriptor.reference == AnalyzerProvider.crashSignature:
      guard let result = try? JSONDecoder().decode(
        HarnessCrashLedgerAnalysis.self, from: receipt.stdout),
        let analyzerRef = summary["analyzerRef"],
        let analyzerVersion = summary["analyzerVersion"],
        let sourceArtifactID = summary["sourceArtifactId"],
        let sourceSHA256 = summary["sourceSha256"],
        let sourceByteCount = summary["sourceByteCount"].flatMap(Int.init),
        let outputSHA256 = summary["derivedSha256"],
        let outputByteCount = summary["derivedByteCount"].flatMap(Int.init)
      else { return Data("{}".utf8) }
      let envelope = HarnessCrashLedgerDerivedArtifact(
        analyzerRef: analyzerRef, analyzerVersion: analyzerVersion,
        sourceArtifactID: sourceArtifactID, sourceSHA256: sourceSHA256,
        sourceByteCount: sourceByteCount, analyzerOutputSHA256: outputSHA256,
        analyzerOutputByteCount: outputByteCount, result: result)
      let encoder = CanonicalJSONEncoders.canonical()
      return (try? encoder.encode(envelope)) ?? Data("{}".utf8)
    case "hilog-summary.json"
    where descriptor.reference == AnalyzerProvider.hilogSummary:
      guard
        let result = try? JSONDecoder().decode(
          HilogSummaryAnalysis.self, from: receipt.stdout),
        let sourceArtifactID = summary["sourceArtifactId"],
        let toolSHA256 = summary["toolSha256"],
        let outputSHA256 = summary["derivedSha256"],
        let outputByteCount = summary["derivedByteCount"].flatMap(Int.init)
      else { return Data("{}".utf8) }
      let envelope = HilogSummaryDerivedArtifact(
        sourceArtifactID: sourceArtifactID, analyzerExecutableSHA256: toolSHA256,
        analyzerOutputSHA256: outputSHA256, analyzerOutputByteCount: outputByteCount,
        result: result)
      return (try? CanonicalJSONEncoders.canonical().encode(envelope)) ?? Data("{}".utf8)
    case "trace-summary.json"
    where descriptor.reference == AnalyzerProvider.traceSummary:
      // ArkTrace's validated machine envelope is already deterministic and
      // carries its own complete request/tool/parser/source provenance.
      // Publishing a wrapper would change those reviewed bytes.
      return receipt.stdout
    case "sweep-findings.json":
      // The dispatcher's canonical findings document is the Artifact; its
      // digest is pinned in the verified summary (`findingsSha256`).
      return receipt.stdout
    case "trace-analysis.json"
    where descriptor.reference == AnalyzerProvider.traceAnalysis:
      // Context and deterministic analysis share the same closed ArkTrace
      // machine-envelope boundary. Preserve the validator-approved bytes.
      return receipt.stdout
    case "build.log", "test-output.log":
      var output = receipt.stdout
      output.append(receipt.stderr)
      return output
    case "hilog.txt", "ui-dump.json", "advanced-dump.txt", "debug-hilog.txt", "post-flash-hilog.txt",
      "crash-index.txt", "crash-log.txt", "template-output.txt":
      // These products are the bounded bytes received from the provider.
      return receipt.stdout
    default:
      break
    }
    var fields: [String: JSONValue] = [
      "artifact": .string(name),
      "operation": .string(descriptor.reference),
      "jobId": .string(record.jobID),
      "catalogDigest": .string(record.catalogDigest),
    ]
    if let observation = record.evidenceObservation {
      if let model = observation.model { fields["model"] = .string(model) }
      if let firmware = observation.firmware { fields["firmware"] = .string(firmware) }
      if let transport = observation.transport { fields["transport"] = .string(transport) }
      if let identity = observation.stableIdentitySHA256 {
        fields["stableIdentitySha256"] = .string(identity)
      }
    }
    for (key, value) in summary {
      fields[key] = .string(value)
    }
    if name == "boot-context.json", let observationWindow {
      fields["observationWindow"] = .object([
        "startedAtUTC": .string(observationWindow.startUTC),
        "endedAtUTC": .string(observationWindow.endUTC),
      ])
    }
    if name == "binding-snapshot.json" {
      fields["targetId"] = .string(record.request.target.targetID)
      if let revision = record.request.target.expectedBindingRevision {
        fields["expectedBindingRevision"] = .integer(Int64(revision))
      }
    }
    if ArkForgeFlashOperation.contains(descriptor.reference) {
      appendFlashArtifactLineage(to: &fields, record: record)
    }
    let encoder = CanonicalJSONEncoders.canonicalPretty()
    return (try? encoder.encode(fields)) ?? Data("{}".utf8)
  }

  static func bindingSnapshot(for record: RuntimeJobRecord) -> ArtifactBindingSnapshot {
    ArtifactBindingSnapshot(
      targetID: record.request.target.targetID,
      bindingRevision: record.request.target.expectedBindingRevision,
      stableIdentitySHA256: record.evidenceObservation?.stableIdentitySHA256
        ?? record.materializedStableTargetIdentitySHA256)
  }

  private static func appendFlashArtifactLineage(
    to fields: inout [String: JSONValue], record: RuntimeJobRecord
  ) {
    fields["catalogDigest"] = .string(record.catalogDigest)
    fields["providerId"] = .string(record.providerID)
    fields["targetId"] = .string(record.request.target.targetID)
    if let revision = record.request.target.expectedBindingRevision {
      fields["expectedBindingRevision"] = .integer(Int64(revision))
    }
    if let identity = record.evidenceObservation?.stableIdentitySHA256
      ?? record.materializedStableTargetIdentitySHA256
    {
      fields["stableIdentitySha256"] = .string(identity)
    }
    if let digest = record.materializedPlanDigest {
      fields["materializedPlanDigest"] = .string(digest)
    }
    if let evidence = record.admissionEvidence {
      var authority: [String: JSONValue] = [
        "kind": .string(evidence.kind.rawValue),
        "reference": .string(evidence.reference),
      ]
      if let fingerprint = evidence.consumptionFingerprintSHA256 {
        authority["consumptionFingerprintSha256"] = .string(fingerprint)
      }
      fields["authority"] = .object(authority)
    }
  }
}
