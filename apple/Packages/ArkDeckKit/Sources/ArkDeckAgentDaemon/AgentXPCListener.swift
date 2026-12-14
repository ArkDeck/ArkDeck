// The daemon's second transport: a launchd-vended Mach service.
//
// The Unix socket stays exactly as it is and remains the only transport for
// the CLI, CI and host agents. This adds a strictly narrower door for App
// Sandbox clients, which cannot reach an AF_UNIX path at all.
//
// Narrower in one specific way: every frame is checked against an exact App
// allowlist before it reaches `RuntimeControlPlaneHandler`. Besides reads,
// effectful entries are limited to closed App-owned Artifact uploads,
// typed Job requests and confirmation of a current device choice. A refused frame is never handled.

import ArkDeckCore
import ArkDeckWorkflows
import Foundation
import XPC
import Darwin
import os

package final class AgentXPCListener: @unchecked Sendable {
  public static var machServiceName: String { ArkDeckAgentXPC.machServiceName }
  private let listener: ArkDeckRawXPCObject
  private let makeEndpoint: @Sendable () -> AgentXPCEndpoint

  public init(handler: RuntimeControlPlaneHandler) {
    // Job runs use a second channel, but all workspace submissions use one
    // persistent channel. Its identity is minted here, never read off the wire.
    let jobs = AgentXPCAppJobGate()
    makeEndpoint = {
      AgentXPCEndpoint(
        handler: handler, appJobs: jobs, connectionID: UUID(), enableSelection: true)
    }
    listener = ArkDeckRawXPCObject(xpc_connection_create_mach_service(
      ArkDeckAgentXPC.machServiceName, nil, UInt64(XPC_CONNECTION_MACH_SERVICE_LISTENER)))
  }

  public func activate() {
    let makeEndpoint = self.makeEndpoint
    xpc_connection_set_event_handler(listener.value) { event in
      guard xpc_get_type(event) == XPC_TYPE_CONNECTION else { return }
      let peer = ArkDeckRawXPCObject(event)
      guard xpc_connection_get_euid(peer.value) == geteuid(),
        xpc_connection_set_peer_code_signing_requirement(
          peer.value, ArkDeckAgentXPC.appCodeRequirement) == 0 else {
        xpc_connection_cancel(peer.value)
        return
      }
      let endpoint = makeEndpoint()
      let busy = OSAllocatedUnfairLock(initialState: false)
      xpc_connection_set_event_handler(peer.value) { event in
        guard xpc_get_type(event) == XPC_TYPE_DICTIONARY,
          let replyObject = xpc_dictionary_create_reply(event) else { return }
        guard busy.withLock({ value in
          guard !value else { return false }; value = true; return true
        }) else { xpc_connection_cancel(peer.value); return }
        let reply = ArkDeckRawXPCObject(replyObject)
        var length = 0
        let bytes = xpc_dictionary_get_data(event, "frame", &length)
        let frame: Data
        if xpc_dictionary_get_count(event) == 1, let bytes,
          length < ArkDeckControlProtocol.maximumRequestFrameBytes {
          frame = Data(bytes: bytes, count: length)
        } else { frame = Data() }
        Task {
          let response = await endpoint.responseFrame(frame)
          response.withUnsafeBytes {
            xpc_dictionary_set_data(reply.value, "frame", $0.baseAddress, $0.count)
          }
          busy.withLock { $0 = false }
          xpc_connection_send_message(peer.value, reply.value)
        }
      }
      xpc_connection_activate(peer.value)
    }
    xpc_connection_activate(listener.value)
  }

  package func invalidate() { xpc_connection_cancel(listener.value) }
}

/// Jobs are the one place where a method-name allowlist is not narrow enough:
/// `job.submit` can name any Catalog operation and `job.run` can name any
/// queued Job. The listener therefore shares the identifiers returned by
/// successful, typed App submissions across the App's short-lived XPC
/// connections. Only those identifiers may cross the run boundary, once.
enum AgentXPCAppJobKind: String, Sendable, Equatable {
  case continuation
  case flash
  case trace
  case diagnosticsSession
  case debugLogs
  case debugNativeLibrary
  case debugHAP
  case debugPorts
  case debugTemplate
  case deviceScreenshot
  case deviceRecording
  case deviceInput
}

actor AgentXPCAppJobGate {
  private var runnableJobs: [String: AgentXPCAppJobKind] = [:]
  private var runningJobs: [String: AgentXPCAppJobKind] = [:]

  func record(_ jobID: String, kind: AgentXPCAppJobKind) {
    guard !jobID.isEmpty, jobID.count <= 128 else { return }
    runnableJobs[jobID] = kind
  }

  func beginRun(_ jobID: String) -> Bool {
    guard runningJobs[jobID] == nil,
      let kind = runnableJobs.removeValue(forKey: jobID)
    else { return false }
    runningJobs[jobID] = kind
    return true
  }

  /// A separate explicit continuation of a durable safe boundary or archive.
  /// The Runtime checked the original closed App request before this claim;
  /// its runner rechecks the journal and authority before any new effect.
  func beginRecovery(_ jobID: String) -> Bool {
    guard runningJobs[jobID] == nil, runnableJobs[jobID] == nil else { return false }
    runningJobs[jobID] = .continuation
    return true
  }

  func owns(_ jobID: String) -> Bool {
    runnableJobs[jobID] != nil || runningJobs[jobID] != nil
  }

  func finish(_ jobID: String) {
    runningJobs.removeValue(forKey: jobID)
    runnableJobs.removeValue(forKey: jobID)
  }
}

/// The exported object. It owns exactly one decision — forward or refuse.
/// The only shared state is the fail-closed typed App Job gate above.
final class AgentXPCEndpoint: NSObject, ArkDeckAgentXPCProtocol, @unchecked Sendable {
  enum Admission: Equatable {
    case direct(method: String)
    case appSelect(TargetObservationReference)
    case appSubmit(requestID: String, kind: AgentXPCAppJobKind)
    case appRun(jobID: String)
    case appCancel(jobID: String)
    case appReconcile(jobID: String)
    case appArchivePreview(jobID: String)
    case appArchive(jobID: String)
    case appDiagnosticControl(jobID: String)
  }

  private let handler: RuntimeControlPlaneHandler
  private let appJobs: AgentXPCAppJobGate
  private let connectionID: UUID?
  private let enableSelection: Bool
  private let choices = OSAllocatedUnfairLock(initialState: Set<TargetObservationReference>())

  init(
    handler: RuntimeControlPlaneHandler, appJobs: AgentXPCAppJobGate,
    connectionID: UUID? = nil, enableSelection: Bool = false
  ) {
    self.enableSelection = enableSelection
    self.connectionID = connectionID
    self.handler = handler
    self.appJobs = appJobs
  }

  func sendRequestFrame(
    _ frame: Data,
    with reply: @escaping @Sendable (Data?, String?) -> Void
  ) {
    guard let admission = Self.admission(of: frame, choices: choices.withLock { $0 }) else {
      reply(nil, Self.refusal(for: frame).rawValue)
      return
    }
    let handler = self.handler
    let appJobs = self.appJobs
    let connectionID = self.connectionID
    Task {
      var releasesJobOnFinish: String?
      switch admission {
      case .appRun(let jobID):
        if await appJobs.beginRun(jobID) {
          releasesJobOnFinish = jobID
        } else if await handler.appJobRecoveryAllowed(
          jobID: jobID, resumingSafeBoundary: true,
          requestMatchesAppKind: { Self.typedAppJobKind($0) != nil }),
          await appJobs.beginRecovery(jobID)
        {
          releasesJobOnFinish = jobID
        } else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
      case .appCancel(let jobID), .appDiagnosticControl(let jobID):
        guard await appJobs.owns(jobID) else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
      case .appReconcile(let jobID):
        guard await handler.appJobRecoveryAllowed(
          jobID: jobID, resumingSafeBoundary: false,
          requestMatchesAppKind: { Self.typedAppJobKind($0) != nil })
        else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
      case .appArchivePreview(let jobID):
        guard await handler.appJobArchiveAllowed(
          jobID: jobID, requestMatchesAppKind: { Self.typedAppJobKind($0) != nil })
        else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
      case .appArchive(let jobID):
        guard await handler.appJobArchiveAllowed(
          jobID: jobID, requestMatchesAppKind: { Self.typedAppJobKind($0) != nil }),
          await appJobs.beginRecovery(jobID)
        else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
        releasesJobOnFinish = jobID
      case .appSelect(let selected):
        guard self.choices.withLock({ $0.remove(selected) != nil }) else {
          reply(nil, ArkDeckAgentXPC.RefusalReason.methodNotAllowlisted.rawValue)
          return
        }
      case .direct, .appSubmit:
        break
      }
      // This is the same request path the Unix socket uses: same decode, same
      // Runtime admission and same audit record. The XPC boundary adds only a
      // narrower operation/job ownership check.
      let context = RuntimeControlRequestContext(
        transport: .appXPC, hasForegroundConsole: false, appConnectionID: connectionID)
      let response = await handler.handleLine(frame, context: context)
      if self.enableSelection, case .direct("device.observations") = admission {
        let offered = Self.offeredChoices(response)
        self.choices.withLock { $0 = offered }
      }
      if case .appSubmit(let requestID, let kind) = admission,
        let jobID = Self.successfulSubmittedJobID(in: response, requestID: requestID)
      {
        await appJobs.record(jobID, kind: kind)
      }
      if let jobID = releasesJobOnFinish {
        await appJobs.finish(jobID)
      }
      reply(response, nil)
    }
  }

  /// Scope the next confirmation to one authenticated connection and the
  /// latest successful list returned on it. Runtime still re-proves identity.
  static func offeredChoices(_ response: Data) -> Set<TargetObservationReference> {
    guard let object = try? JSONSerialization.jsonObject(with: response) as? [String: Any],
      object["ok"] as? Bool == true, let result = object["result"] as? [String: Any],
      result["schemaVersion"] as? String == "arkdeck.device-observations/1",
      result["health"] as? String == "current",
      let generation = result["snapshotGeneration"] as? String,
      let rows = result["observations"] as? [[String: Any]], rows.count <= 1000 else { return [] }
    let grouped = Dictionary(grouping: rows) { $0["candidateKey"] as? String }
    return Set(rows.compactMap { row in
      guard let key = row["candidateKey"] as? String, grouped[key]?.count == 1,
        row["authorizationState"] as? String == "Connected", row["adoptedTargetId"] is NSNull,
        let id = row["observationId"] as? String, id.hasPrefix("obs-"),
        UUID(uuidString: String(id.dropFirst(4))) != nil else { return nil }
      return try? RuntimeControlPlaneHandler.targetObservationReference([
        "candidate": .string(key), "observationId": .string(id),
        "observationGeneration": .string(generation),
      ])
    })
  }

  /// Parses the exact wire envelope and classifies the request before the
  /// daemon handler sees it. `job.submit` is admitted only for the typed UI
  /// request families; `job.run` still requires the shared one-shot Job gate.
  static func admission(
    of frame: Data, choices: Set<TargetObservationReference> = []
  ) -> Admission? {
    guard (try? ControlProtocolContract.requestFields(frame)) != nil,
      let request = try? JSONDecoder().decode(AgentWireProtocol.Request.self, from: frame),
      ArkDeckControlProtocol.methods.contains(request.method)
    else { return nil }

    if request.method == "target.adopt" {
      guard let selected = try? RuntimeControlPlaneHandler.targetObservationReference(request.params),
        choices.contains(selected) else { return nil }
      return .appSelect(selected)
    }

    if request.method == "runtime.storage.status" {
      guard request.params == nil || request.params?.isEmpty == true else { return nil }
      return .direct(method: request.method)
    }
    if ArkDeckAgentXPC.forwardableRuntimeStorageMethods.contains(request.method) {
      guard runtimeStorageParamsAreClosed(request) else { return nil }
      return .direct(method: request.method)
    }
    if ArkDeckAgentXPC.forwardableSessionMethods.contains(request.method) {
      guard sessionParamsAreClosed(request) else { return nil }
      return .direct(method: request.method)
    }

    if ArkDeckAgentXPC.forwardableImportMethods.contains(request.method) {
      if request.method == "artifact.import.begin" {
        guard let intent = try? ArtifactImportIntent(request.params ?? [:]),
          ["hap", "native-library", "flash-bundle", "keyboard-input"].contains(intent.kind) else { return nil }
      }
      // The gateway checks exact generation/offset plus App ownership before
      // forwarding follow-up import mutations to the Runtime resource owner.
      return .direct(method: request.method)
    }

    if ArkDeckAgentXPC.forwardableReadOnlyMethods.contains(request.method)
      || ArkDeckAgentXPC.forwardableRockchipBindingMethods.contains(request.method)
      || ArkDeckAgentXPC.forwardableHistoryFilterMethods.contains(request.method)
      || ArkDeckAgentXPC.forwardableTraceCacheMethods.contains(request.method)
    {
      return .direct(method: request.method)
    }
    switch request.method {
    case "job.plan":
      guard
        request.params?.count == 1,
        case .string(let requestJSON)? = request.params?["requestJson"],
        typedAppJobKind(requestJSON) != nil
      else { return nil }
      return .direct(method: request.method)
    case "job.submit":
      guard
        request.params?.count == 1,
        case .string(let requestJSON)? = request.params?["requestJson"],
        let kind = typedAppJobKind(requestJSON)
      else { return nil }
      return .appSubmit(requestID: request.id, kind: kind)
    case "job.run":
      guard
        request.params?.count == 1,
        case .string(let jobID)? = request.params?["jobId"],
        !jobID.isEmpty, jobID.count <= 128
      else { return nil }
      return .appRun(jobID: jobID)
    case "job.cancel":
      guard
        request.params?.count == 1,
        case .string(let jobID)? = request.params?["jobId"],
        !jobID.isEmpty, jobID.count <= 128
      else { return nil }
      return .appCancel(jobID: jobID)
    case "job.reconcile":
      guard
        request.params?.count == 1,
        case .string(let jobID)? = request.params?["jobId"],
        !jobID.isEmpty, jobID.count <= 128
      else { return nil }
      return .appReconcile(jobID: jobID)
    case "job.archive.preview":
      guard
        let params = request.params,
        params.count == 1,
        case .string(let jobID)? = params["jobId"],
        Self.boundedNonControlString(jobID)
      else { return nil }
      return .appArchivePreview(jobID: jobID)
    case "job.archive":
      guard
        let params = request.params,
        Set(params.keys) == ["jobId", "expectedReviewSha256", "userConfirmationId"],
        case .string(let jobID)? = params["jobId"],
        case .string(let expected)? = params["expectedReviewSha256"],
        case .string(let confirmation)? = params["userConfirmationId"],
        Self.boundedNonControlString(jobID),
        Self.boundedNonControlString(expected),
        Self.boundedNonControlString(confirmation)
      else { return nil }
      return .appArchive(jobID: jobID)
    case "diagnostic.session.mark":
      guard let params = request.params,
        Set(params.keys).isSubset(of: ["jobId", "markerId", "label"]),
        case .string(let jobID)? = params["jobId"],
        !jobID.isEmpty, jobID.count <= 128,
        case .string(let markerID)? = params["markerId"],
        !markerID.isEmpty, markerID.count <= 128
      else { return nil }
      if let label = params["label"] {
        guard case .string = label else { return nil }
      }
      return .appDiagnosticControl(jobID: jobID)
    case "diagnostic.session.stop":
      guard
        request.params?.count == 1,
        case .string(let jobID)? = request.params?["jobId"],
        !jobID.isEmpty, jobID.count <= 128
      else { return nil }
      return .appDiagnosticControl(jobID: jobID)
    default:
      return nil
    }
  }

  private static func runtimeStorageParamsAreClosed(
    _ request: AgentWireProtocol.Request
  ) -> Bool {
    guard let fields = request.params else { return false }
    func positive(_ key: String) -> Bool {
      guard case .string(let text)? = fields[key], !text.isEmpty,
        text.first != "0", text.utf8.allSatisfy({ (48...57).contains($0) }),
        let value = UInt64(text), value <= UInt64(Int64.max)
      else { return false }
      return true
    }
    switch request.method {
    case "runtime.storage.policy":
      return Set(fields.keys) == [
        "expectedGeneration", "totalQuotaBytes", "safetyMarginBytes", "retentionDays",
      ] && [
        "expectedGeneration", "totalQuotaBytes", "safetyMarginBytes", "retentionDays",
      ].allSatisfy(positive)
    case "runtime.storage.root":
      guard positive("expectedGeneration") else { return false }
      if Set(fields.keys) == ["expectedGeneration", "rootPath"] {
        guard case .string(let path)? = fields["rootPath"] else { return false }
        return !path.isEmpty && path.utf8.count <= 4 * 1_024
          && path == path.trimmingCharacters(in: .whitespacesAndNewlines)
          && path.hasPrefix("/")
      }
      return Set(fields.keys) == ["expectedGeneration", "resetToDefault"]
        && fields["resetToDefault"] == .bool(true)
    default:
      return false
    }
  }

  private static func sessionParamsAreClosed(
    _ request: AgentWireProtocol.Request
  ) -> Bool {
    let fields = request.params ?? [:]
    func identifier(_ key: String) -> Bool {
      guard case .string(let value)? = fields[key] else { return false }
      return AgentExecutionIntent.validIdentifier(value)
    }
    func generation(_ key: String) -> Bool {
      guard case .string(let text)? = fields[key], !text.isEmpty,
        text.utf8.allSatisfy({ (48...57).contains($0) }),
        text == "0" || text.first != "0",
        let value = UInt64(text), value <= UInt64(Int64.max)
      else { return false }
      return true
    }
    switch request.method {
    case "session.cleanup.preview":
      return fields.isEmpty
    case "session.cleanup.apply":
      guard Set(fields.keys) == ["previewId", "previewDigest"],
        case .string(let previewID)? = fields["previewId"],
        let uuid = UUID(uuidString: previewID),
        uuid.uuidString.lowercased() == previewID,
        case .string(let previewDigest)? = fields["previewDigest"],
        SHA256Hex.isLowercaseSHA256(previewDigest)
      else { return false }
      return true
    case "session.export.preview":
      // The destination is a caller-named absent directory; the owner proves
      // its parent, volume and absence itself. The boundary only refuses a
      // shape that could never be a bounded absolute host path.
      guard Set(fields.keys) == ["sessionId", "destinationPath", "allowSensitive"],
        identifier("sessionId"),
        case .string(let destination)? = fields["destinationPath"],
        destination.hasPrefix("/"), destination.utf8.count <= 4 * 1_024,
        !destination.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
        case .bool? = fields["allowSensitive"]
      else { return false }
      return true
    case "session.export.apply":
      guard Set(fields.keys) == ["previewId", "previewDigest"],
        case .string(let previewID)? = fields["previewId"],
        let uuid = UUID(uuidString: previewID),
        uuid.uuidString.lowercased() == previewID,
        case .string(let previewDigest)? = fields["previewDigest"],
        SHA256Hex.isLowercaseSHA256(previewDigest)
      else { return false }
      return true
    case "session.list":
      guard Set(fields.keys).isSubset(of: ["pageSize", "cursor"]) else { return false }
      if let value = fields["pageSize"] {
        guard case .integer(let count) = value, (1...1_000).contains(count) else {
          return false
        }
      }
      if let value = fields["cursor"] {
        guard case .string(let cursor) = value, !cursor.isEmpty,
          cursor.utf8.count <= 2_048
        else { return false }
      }
      return true
    case "session.show":
      return Set(fields.keys) == ["sessionId"] && identifier("sessionId")
    case "session.pin", "session.unpin":
      return Set(fields.keys) == ["sessionId", "expectedGeneration"]
        && identifier("sessionId") && generation("expectedGeneration")
    default:
      return false
    }
  }

  private static func boundedNonControlString(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 128
      && !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
  }

  private static func typedAppJobKind(_ requestJSON: String) -> AgentXPCAppJobKind? {
    guard
      let data = requestJSON.data(using: .utf8),
      (try? RuntimeRequestEnvelope.validate(data)) != nil,
      case .object(let request)? = try? JSONDecoder().decode(JSONValue.self, from: data),
      case .string("runtime-operation-request")? = request["documentType"],
      request["schemaVersion"] == .string(RuntimeRequestEnvelope.schemaVersion),
      case .object(let operation)? = request["operation"],
      case .string(let operationID)? = operation["id"],
      request["authorization"] == nil,
      request["campaignReservation"] == nil,
      case .object(let context)? = request["clientContext"],
      case .string(let clientName)? = context["clientName"]
    else { return nil }
    if clientName == ArkDeckAgentClientName.flashWorkspace {
      let reference: String
      if case .integer(let version)? = operation["version"] {
        reference = "\(operationID)@\(version)"
      } else if operation["version"] == nil {
        reference = operationID
      } else {
        return nil
      }
      return ArkForgeFlashOperation.contains(reference) ? .flash : nil
    }
    if clientName == "arkdeck-overview-continuation" {
      guard case .integer(1)? = operation["version"],
        operationID == "observe.device" || operationID == "capture.diagnostics",
        case .object(let provenance)? = context["provenance"],
        case .string(let sourceJobID)? = provenance["arkdeck.continuedFromJob"],
        !sourceJobID.isEmpty, sourceJobID.count <= 128,
        case .object(let target)? = request["target"],
        target["expectedBindingRevision"] != nil,
        target["expectedBindingRevision"] != .null
      else { return nil }
      if case .object(let inputs)? = request["inputs"], let markers = inputs["markers"] {
        guard case .array(let items) = markers, items.isEmpty else { return nil }
      }
      if let parsed = try? JSONDecoder().decode(RuntimeOperationRequest.self, from: data),
        let descriptor = RuntimeOperationCatalog.descriptor(
          id: parsed.operation.id, version: parsed.operation.version),
        case .object(let inputs)? = request["inputs"]
      {
        let effect = CatalogOperationEffectResolver.effectiveEffect(
          descriptor: descriptor, inputs: inputs)
        if effect == .hostOnly || effect == .readOnly {
          return .continuation
        }
      }
      return nil
    }
    switch (clientName, operationID) {
    case (ArkDeckAgentClientName.traceWorkspace, "capture.diagnostics"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .trace
    case (ArkDeckAgentClientName.diagnosticsWorkspace, "capture.diagnostic-session"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .diagnosticsSession
    case (ArkDeckAgentClientName.debugLogsWorkspace, "capture.diagnostics"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .debugLogs
    case (
      ArkDeckAgentClientName.debugArtifactsWorkspace,
      "deploy.native-library.app-owned"
    ):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .debugNativeLibrary
    case (ArkDeckAgentClientName.debugAppsWorkspace, "debug.hap"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .debugHAP
    case (ArkDeckAgentClientName.debugCommandsWorkspace, "debug.template"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .debugTemplate
    case (ArkDeckAgentClientName.debugNetworkWorkspace, "port-forward.create"),
      (ArkDeckAgentClientName.debugNetworkWorkspace, "port-forward.remove"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .debugPorts
    case (ArkDeckAgentClientName.deviceControl, "capture.diagnostics"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .deviceScreenshot
    case (ArkDeckAgentClientName.deviceControl, "capture.screen-sequence"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .deviceRecording
    // The three gestures are separate operations but one admitted kind: they
    // are the same act from the workspace's side, and the runtime already
    // distinguishes them where it matters, in the plan and the capability.
    case (ArkDeckAgentClientName.deviceControl, "input.tap"),
      (ArkDeckAgentClientName.deviceControl, "input.long-press"),
      (ArkDeckAgentClientName.deviceControl, "input.swipe"),
      (ArkDeckAgentClientName.deviceControl, "input.keyboard"):
      guard case .integer(1)? = operation["version"] else { return nil }
      return .deviceInput
    default:
      return nil
    }
  }

  static func successfulSubmittedJobID(in response: Data, requestID: String) -> String? {
    guard
      let wire = try? JSONDecoder().decode(AgentWireProtocol.Response.self, from: response),
      wire.id == requestID, wire.ok,
      case .object(let result)? = wire.result,
      case .string(let jobID)? = result["jobId"],
      !jobID.isEmpty, jobID.count <= 128
    else { return nil }
    return jobID
  }

  static func refusal(for frame: Data) -> ArkDeckAgentXPC.RefusalReason {
    guard
      let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      object["method"] is String
    else { return .malformedRequestFrame }
    return .methodNotAllowlisted
  }
}
