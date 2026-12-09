// Bounded host annotations, monotonic stop signalling, and host clock
// observations for one admitted `capture.diagnostic-session@1` Job
// (CHG-2026-079 / TASK-DSC-001).
//
// This control document is never authority, a device receipt, or a replay
// cursor. A persisted document without its live process-local owner cannot
// accept marks or stop mutations.

import ArkDeckCore
import ArkDeckRuntime
import ArkDeckStorage
import Darwin
import Foundation

package struct RuntimeDiagnosticClockObservation: Codable, Equatable, Sendable {
  package let schemaVersion: String
  package let jobId: String
  package let anchor: String
  package let startedAtHostUTC: String
  package let finishedAtHostUTC: String
  package let elapsedNanoseconds: UInt64
  package let status: String

  package init?(
    jobID: String,
    startedAtHostUTC: String,
    finishedAtHostUTC: String,
    elapsedNanoseconds: UInt64
  ) {
    guard let status = Self.evaluateStatus(
      start: startedAtHostUTC, end: finishedAtHostUTC, elapsedNanoseconds: elapsedNanoseconds)
    else { return nil }
    self.schemaVersion = "arkdeck.trace-clock-observation/1"
    self.jobId = jobID
    self.anchor = HDCTraceCaptureRequest.anchor(sessionID: jobID, stepID: "capture-session-trace")
    self.startedAtHostUTC = startedAtHostUTC
    self.finishedAtHostUTC = finishedAtHostUTC
    self.elapsedNanoseconds = elapsedNanoseconds
    self.status = status
  }

  private static func evaluateStatus(
    start: String, end: String, elapsedNanoseconds: UInt64
  ) -> String? {
    // Bounded to two minutes (120s). Larger observations cannot acquire
    // apparent precision after host suspension or an expired run.
    guard elapsedNanoseconds <= 120_000_000_000,
      start.count == 24, start.hasSuffix("Z"),
      end.count == 24, end.hasSuffix("Z"),
      let before = ISO8601Timestamps.parse(start),
      let after = ISO8601Timestamps.parse(end)
    else { return nil }
    let wallMillis = (after.timeIntervalSince1970 * 1_000.0).rounded()
      - (before.timeIntervalSince1970 * 1_000.0).rounded()
    let wallNanos = wallMillis * 1_000_000.0
    if wallNanos >= 0.0 && abs(wallNanos - Double(elapsedNanoseconds)) <= 2_000_000.0 {
      return "unvalidated"
    }
    return "hostClockDiscontinuity"
  }

  package func isValid(for jobID: String) -> Bool {
    schemaVersion == "arkdeck.trace-clock-observation/1"
      && jobId == jobID
      && anchor == HDCTraceCaptureRequest.anchor(sessionID: jobID, stepID: "capture-session-trace")
      && Self.evaluateStatus(
        start: startedAtHostUTC, end: finishedAtHostUTC, elapsedNanoseconds: elapsedNanoseconds)
        == status
  }

  package func jsonValue() throws -> JSONValue {
    let data = try CanonicalJSONEncoders.canonical().encode(self)
    return try JSONDecoder().decode(JSONValue.self, from: data)
  }
}

package struct RuntimeDiagnosticSessionMarker: Codable, Equatable, Sendable {
  package let markerId: String
  package let atHostUTC: String
  package let offsetMs: Int
  package let label: String?
}

package struct RuntimeDiagnosticSessionDocument: Codable, Equatable, Sendable {
  package static let operationReference = "capture.diagnostic-session@1"
  package static let fileName = "diagnostic-control.json"
  package static let maximumBytes = 128 * 1024

  package let schemaVersion: String
  package let jobId: String
  package let targetId: String
  package let bindingRevision: Int
  package let maximumSeconds: Int
  package let maximumMarkers: Int
  package var phase: String
  package var stopRequested: Bool
  package var armedAtHostUTC: String?
  package var endedAtHostUTC: String?
  package var elapsedMs: Int
  package var markers: [RuntimeDiagnosticSessionMarker]
  package var clockObservation: RuntimeDiagnosticClockObservation?

  package static func initial(for record: RuntimeJobRecord) throws -> Self {
    let inputs = record.request.inputs
    guard case .integer(let rawSeconds)? = inputs["durationSeconds"],
      let maxSeconds = Int(exactly: rawSeconds), (1...120).contains(maxSeconds)
    else { throw Self.unavailable() }
    let maxMarkers: Int
    if let raw = inputs["maximumMarkers"] {
      guard case .integer(let value) = raw, let count = Int(exactly: value),
        (1...200).contains(count)
      else { throw Self.unavailable() }
      maxMarkers = count
    } else {
      maxMarkers = 50
    }
    guard AgentExecutionIntent.validIdentifier(record.request.target.targetID),
      let revision = record.request.target.expectedBindingRevision, revision >= 0
    else { throw Self.unavailable() }
    return Self(
      schemaVersion: "1.0.0",
      jobId: record.jobID,
      targetId: record.request.target.targetID,
      bindingRevision: revision,
      maximumSeconds: maxSeconds,
      maximumMarkers: maxMarkers,
      phase: "preparing",
      stopRequested: false,
      armedAtHostUTC: nil,
      endedAtHostUTC: nil,
      elapsedMs: 0,
      markers: [],
      clockObservation: nil)
  }

  package static func isValidLabel(_ label: String) -> Bool {
    guard (1...64).contains(label.utf8.count) else { return false }
    return label.utf8.allSatisfy { byte in
      (byte >= 0x30 && byte <= 0x39)
        || (byte >= 0x41 && byte <= 0x5A)
        || (byte >= 0x61 && byte <= 0x7A)
        || byte == 0x20 || byte == 0x2E || byte == 0x5F || byte == 0x2D
    }
  }

  package func validate(against record: RuntimeJobRecord) throws {
    let expected = try Self.initial(for: record)
    var seenIDs: Set<String> = []
    guard schemaVersion == "1.0.0",
      jobId == expected.jobId,
      targetId == expected.targetId,
      bindingRevision == expected.bindingRevision,
      maximumSeconds == expected.maximumSeconds,
      maximumMarkers == expected.maximumMarkers,
      ["preparing", "recording", "finalizing"].contains(phase),
      clockObservation.map({ $0.isValid(for: jobId) }) ?? true,
      markers.count <= maximumMarkers,
      elapsedMs >= 0, elapsedMs <= maximumSeconds * 1_000,
      armedAtHostUTC.map({ ISO8601Timestamps.parse($0) != nil }) ?? true,
      endedAtHostUTC.map({ ISO8601Timestamps.parse($0) != nil }) ?? true
    else { throw Self.unavailable() }
    for marker in markers {
      guard AgentExecutionIntent.validIdentifier(marker.markerId),
        seenIDs.insert(marker.markerId).inserted,
        ISO8601Timestamps.parse(marker.atHostUTC) != nil,
        marker.offsetMs >= 0, marker.offsetMs <= maximumSeconds * 1_000,
        marker.label.map(Self.isValidLabel) ?? true
      else { throw Self.unavailable() }
    }
  }

  package func jsonValue() throws -> JSONValue {
    var markerValues: [JSONValue] = []
    for marker in markers {
      var fields: [String: JSONValue] = [
        "markerId": .string(marker.markerId),
        "atHostUTC": .string(marker.atHostUTC),
        "offsetMs": .integer(Int64(marker.offsetMs)),
      ]
      if let label = marker.label { fields["label"] = .string(label) }
      markerValues.append(.object(fields))
    }
    var fields: [String: JSONValue] = [
      "schemaVersion": .string(schemaVersion),
      "jobId": .string(jobId),
      "targetId": .string(targetId),
      "bindingRevision": .integer(Int64(bindingRevision)),
      "maximumSeconds": .integer(Int64(maximumSeconds)),
      "maximumMarkers": .integer(Int64(maximumMarkers)),
      "phase": .string(phase),
      "stopRequested": .bool(stopRequested),
      "armedAtHostUTC": armedAtHostUTC.map(JSONValue.string) ?? .null,
      "endedAtHostUTC": endedAtHostUTC.map(JSONValue.string) ?? .null,
      "elapsedMs": .integer(Int64(elapsedMs)),
      "markers": .array(markerValues),
    ]
    if let clockObservation {
      fields["clockObservation"] = try clockObservation.jsonValue()
    }
    return .object(fields)
  }

  package static func unavailable() -> AgentExecutionControlFailure {
    AgentExecutionControlFailure(
      "recordUnreadable", "the Diagnostic Session control record is unavailable")
  }
}

package final class RuntimeDiagnosticLiveSession: @unchecked Sendable {
  private let documentURL: URL
  private let nowPreciseUTC: @Sendable () -> String
  private let condition = NSCondition()

  private var document: RuntimeDiagnosticSessionDocument
  private var startedMonotonic: DispatchTime?
  private var anchorStarted: (monotonic: DispatchTime, utc: String)?
  private var faulted = false
  private var ownerAlive = true

  init(
    documentURL: URL,
    initial: RuntimeDiagnosticSessionDocument,
    nowPreciseUTC: @escaping @Sendable () -> String
  ) {
    self.documentURL = documentURL
    self.document = initial
    self.nowPreciseUTC = nowPreciseUTC
  }

  private func persist(_ candidate: RuntimeDiagnosticSessionDocument) throws {
    let bytes = try CanonicalJSONEncoders.canonical().encode(candidate.jsonValue())
    guard bytes.count <= RuntimeDiagnosticSessionDocument.maximumBytes else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    do {
      try DurableFileWriter.createOrReplaceAtomically(destination: documentURL, data: bytes)
    } catch {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
  }

  private func replaceUnlocked(_ next: RuntimeDiagnosticSessionDocument) throws {
    guard !faulted, ownerAlive else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    do {
      try persist(next)
    } catch {
      faulted = true
      condition.broadcast()
      throw error
    }
    document = next
  }

  private func elapsedUnlocked() -> Int {
    if document.phase == "finalizing" { return document.elapsedMs }
    guard let start = startedMonotonic else { return document.elapsedMs }
    let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds
    let elapsedMs = Int(min(elapsedNanos / 1_000_000, UInt64(document.maximumSeconds * 1_000)))
    return max(0, elapsedMs)
  }

  package func statusDocument() throws -> RuntimeDiagnosticSessionDocument {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    var copy = document
    copy.elapsedMs = elapsedUnlocked()
    return copy
  }

  package func mark(id: String, label: String?) throws {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    if let previous = document.markers.first(where: { $0.markerId == id }) {
      if previous.label == label { return }
      throw AgentExecutionControlFailure("conflict", "marker ID already names a different label")
    }
    let expired: Bool
    if let start = startedMonotonic {
      let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds
      expired = elapsedNanos >= UInt64(document.maximumSeconds) * 1_000_000_000
    } else {
      expired = true
    }
    guard document.phase == "recording", !document.stopRequested, !expired else {
      throw AgentExecutionControlFailure("conflict", "Diagnostic Session is not accepting markers")
    }
    guard document.markers.count < document.maximumMarkers else {
      throw AgentExecutionControlFailure(
        "conflict", "Diagnostic Session marker budget is exhausted")
    }
    var next = document
    next.markers.append(
      RuntimeDiagnosticSessionMarker(
        markerId: id,
        atHostUTC: nowPreciseUTC(),
        offsetMs: elapsedUnlocked(),
        label: label))
    try replaceUnlocked(next)
  }

  package func stop() throws {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    if !document.stopRequested && document.phase != "finalizing" {
      var next = document
      next.stopRequested = true
      try replaceUnlocked(next)
      condition.broadcast()
    }
  }

  package func beforeAnchor() throws {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive, document.phase == "preparing",
      anchorStarted == nil, document.clockObservation == nil
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    anchorStarted = (DispatchTime.now(), nowPreciseUTC())
  }

  package func afterAnchor() throws {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive, document.phase == "preparing",
      let started = anchorStarted
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    anchorStarted = nil
    let endUTC = nowPreciseUTC()
    let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- started.monotonic.uptimeNanoseconds
    guard let observation = RuntimeDiagnosticClockObservation(
      jobID: document.jobId,
      startedAtHostUTC: started.utc,
      finishedAtHostUTC: endUTC,
      elapsedNanoseconds: elapsedNanos)
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    var next = document
    next.clockObservation = observation
    try replaceUnlocked(next)
  }

  package func waitUntilStop(maximumSeconds: Int) throws {
    condition.lock()
    defer { condition.unlock() }
    guard !faulted, ownerAlive, document.phase == "preparing",
      document.maximumSeconds == maximumSeconds
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    let start = DispatchTime.now()
    var next = document
    next.phase = "recording"
    next.armedAtHostUTC = nowPreciseUTC()
    try replaceUnlocked(next)
    startedMonotonic = start
    condition.broadcast()

    let maxNanos = UInt64(maximumSeconds) * 1_000_000_000
    while !document.stopRequested && !faulted && ownerAlive {
      let elapsedNanos = DispatchTime.now().uptimeNanoseconds &- start.uptimeNanoseconds
      if elapsedNanos >= maxNanos { break }
      let remainingSeconds = Double(maxNanos - elapsedNanos) / 1_000_000_000.0
      _ = condition.wait(until: Date().addingTimeInterval(remainingSeconds))
    }
    guard !faulted, ownerAlive else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    var finished = document
    finished.phase = "finalizing"
    finished.elapsedMs = elapsedUnlocked()
    finished.endedAtHostUTC = nowPreciseUTC()
    try replaceUnlocked(finished)
  }

  package func closeOwner() {
    condition.lock()
    ownerAlive = false
    condition.broadcast()
    condition.unlock()
  }
}

package final class RuntimeDiagnosticSessionRegistry: @unchecked Sendable {
  private let lock = NSLock()
  private var liveSessions: [String: RuntimeDiagnosticLiveSession] = [:]

  package init() {}

  package func begin(
    record: RuntimeJobRecord,
    jobDirectory: URL,
    nowPreciseUTC: @escaping @Sendable () -> String
  ) throws -> RuntimeDiagnosticLiveSession {
    guard record.operationReference == RuntimeDiagnosticSessionDocument.operationReference,
      record.state == JobState.running.rawValue
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    return try lock.withLock {
      guard liveSessions[record.jobID] == nil else {
        throw AgentExecutionControlFailure("conflict", "Diagnostic Session already has an owner")
      }
      let document = try RuntimeDiagnosticSessionDocument.initial(for: record)
      let bytes = try CanonicalJSONEncoders.canonical().encode(document.jsonValue())
      let url = jobDirectory.appending(path: RuntimeDiagnosticSessionDocument.fileName)
      let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard fd >= 0 else {
        throw RuntimeDiagnosticSessionDocument.unavailable()
      }
      do {
        try DurableFilePrimitives.writeAll(bytes, descriptor: fd, path: url.path)
        try DurableFilePrimitives.fullSync(fd, path: url.path)
        Darwin.close(fd)
      } catch {
        Darwin.close(fd)
        _ = Darwin.unlink(url.path)
        throw RuntimeDiagnosticSessionDocument.unavailable()
      }
      let session = RuntimeDiagnosticLiveSession(
        documentURL: url, initial: document, nowPreciseUTC: nowPreciseUTC)
      liveSessions[record.jobID] = session
      return session
    }
  }

  package func end(jobID: String) {
    let removed = lock.withLock { liveSessions.removeValue(forKey: jobID) }
    removed?.closeOwner()
  }

  package func liveSession(for jobID: String) -> RuntimeDiagnosticLiveSession? {
    lock.withLock { liveSessions[jobID] }
  }

  package func loadPersisted(
    record: RuntimeJobRecord,
    jobDirectory: URL
  ) throws -> RuntimeDiagnosticSessionDocument? {
    guard record.operationReference == RuntimeDiagnosticSessionDocument.operationReference else {
      throw AgentExecutionControlFailure("invalidParams", "Job is not a Diagnostic Session")
    }
    let url = jobDirectory.appending(path: RuntimeDiagnosticSessionDocument.fileName)
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 {
      if errno == ENOENT { return nil }
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    defer { Darwin.close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size > 0, info.st_size <= RuntimeDiagnosticSessionDocument.maximumBytes
    else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0, data.count + count <= RuntimeDiagnosticSessionDocument.maximumBytes else {
        throw RuntimeDiagnosticSessionDocument.unavailable()
      }
      if count == 0 { break }
      data.append(contentsOf: buffer.prefix(count))
    }
    do {
      _ = try ControlFrameJSON.decodeObject(
        data, maximumBytes: RuntimeDiagnosticSessionDocument.maximumBytes)
      let document = try JSONDecoder().decode(RuntimeDiagnosticSessionDocument.self, from: data)
      try document.validate(against: record)
      return document
    } catch let error as AgentExecutionControlFailure {
      throw error
    } catch {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
  }

  package func control(
    method: String,
    params: [String: JSONValue],
    record: RuntimeJobRecord,
    jobDirectory: URL
  ) throws -> JSONValue {
    let marking = method == "diagnostic.session.mark"
    let allowedKeys: Set<String> = marking ? ["jobId", "markerId", "label"] : ["jobId"]
    guard ["diagnostic.session.status", "diagnostic.session.mark", "diagnostic.session.stop"]
      .contains(method),
      Set(params.keys).isSubset(of: allowedKeys)
    else {
      throw AgentExecutionControlFailure(
        "invalidParams", "Diagnostic Session requires closed typed parameters")
    }
    guard record.operationReference == RuntimeDiagnosticSessionDocument.operationReference else {
      throw AgentExecutionControlFailure("invalidParams", "Job is not a Diagnostic Session")
    }
    let live = liveSession(for: record.jobID)
    let isTerminal = JobState(rawValue: record.state)?.isTerminal == true
    if marking {
      guard case .string(let markerID)? = params["markerId"],
        AgentExecutionIntent.validIdentifier(markerID)
      else {
        throw AgentExecutionControlFailure("invalidParams", "bounded marker ID required")
      }
      let label: String?
      if let rawLabel = params["label"] {
        guard case .string(let text) = rawLabel,
          RuntimeDiagnosticSessionDocument.isValidLabel(text)
        else {
          throw AgentExecutionControlFailure(
            "invalidParams",
            "marker label must be 1...64 ASCII letters, digits, spaces, dots, underscores or hyphens")
        }
        label = text
      } else {
        label = nil
      }
      guard let live else {
        throw AgentExecutionControlFailure(
          "conflict", "Diagnostic Session has no live recording owner")
      }
      try live.mark(id: markerID, label: label)
    } else if method == "diagnostic.session.stop" {
      if let live {
        try live.stop()
      } else if !isTerminal {
        throw AgentExecutionControlFailure(
          "conflict", "Diagnostic Session has no live recording owner")
      }
    }

    let persisted: RuntimeDiagnosticSessionDocument?
    if live == nil {
      persisted = try loadPersisted(record: record, jobDirectory: jobDirectory)
    } else {
      persisted = nil
    }
    let hadPersistedOwner = persisted != nil
    let document: RuntimeDiagnosticSessionDocument
    if let live {
      document = try live.statusDocument()
    } else if let persisted {
      document = persisted
    } else {
      document = try RuntimeDiagnosticSessionDocument.initial(for: record)
    }

    let state: String
    if record.outcomeUnknown || record.state == JobState.waitingForRecovery.rawValue {
      state = "interrupted"
    } else if isTerminal {
      state = "closed"
    } else if live == nil
      && (document.phase == "recording" || (hadPersistedOwner && document.phase == "preparing"))
    {
      state = "interrupted"
    } else {
      state = document.phase
    }

    guard case .object(var fields) = try document.jsonValue() else {
      throw RuntimeDiagnosticSessionDocument.unavailable()
    }
    fields.removeValue(forKey: "phase")
    fields.removeValue(forKey: "clockObservation")
    fields["state"] = .string(state)
    fields["jobState"] = .string(record.state)
    fields["outcomeUnknown"] = .bool(record.outcomeUnknown)
    fields["controlAvailable"] = .bool(live != nil)
    return .object(fields)
  }
}
