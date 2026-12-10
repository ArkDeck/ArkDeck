import ArkDeckCore
import ArkDeckStorage
import Darwin
import Foundation

/// Immutable, private snapshots for bounded resource discovery. Cursors name
/// an unpredictable stored page, never a filesystem offset or a live query.
/// The latest 32 snapshots (up to 64 MiB) survive Runtime restart; a reclaimed
/// snapshot is invalidCursor, never an invitation to restart the query silently.
package final class RuntimeSnapshotPager: @unchecked Sendable {
  private struct Snapshot: Codable {
    let schemaVersion: String
    let revision: String
    let queryDigest: String
    let order: String
    let tokens: [String]
    let pages: [[JSONValue]]
  }

  private struct DirectoryRingState {
    var records: [(name: String, size: Int64)] = []
    var totalBytes: Int64 = 0
    var dirMtimeSec: Int = 0
    var dirMtimeNsec: Int = 0
    var initialized = false
  }

  private let directory: URL
  private static let directoryLocksGuard = NSLock()
  private nonisolated(unsafe) static var directoryLocks: [String: NSLock] = [:]
  private nonisolated(unsafe) static var directoryRings: [String: DirectoryRingState] = [:]
  private static let maximumSnapshotBytes = 16 * 1024 * 1024
  private static let maximumPageBytes = 1024 * 1024

  private static func lock(for directory: URL) -> NSLock {
    let key = directory.standardizedFileURL.path
    directoryLocksGuard.lock()
    defer { directoryLocksGuard.unlock() }
    if let existing = directoryLocks[key] { return existing }
    let created = NSLock()
    directoryLocks[key] = created
    return created
  }

  package init(directory: URL) throws {
    try DurableFilePrimitives.requireAbsoluteFileURL(directory)
    try DurableFilePrimitives.rejectSymbolicLink(directory)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    self.directory = directory
    try validateDirectory()
  }

  @discardableResult
  private func validateDirectory() throws -> stat {
    var status = stat()
    guard lstat(directory.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0
    else {
      throw AgentExecutionControlFailure(
        "recordUnreadable", "snapshot store is not a private Runtime directory")
    }
    return status
  }

  private func file(_ revision: String) -> URL { directory.appending(path: "snapshot-\(revision).json") }

  package func page(
    method: String, filters: [String: JSONValue], order: String, pageSize: Int,
    cursor: String?, items: () throws -> [JSONValue]
  ) throws -> JSONValue {
    let directoryLock = Self.lock(for: directory)
    directoryLock.lock()
    defer { directoryLock.unlock() }
    guard (1...1000).contains(pageSize) else {
      throw AgentExecutionControlFailure("invalidInput", "pageSize must be between 1 and 1000")
    }
    let dirStat = try validateDirectory()
    let query = try PortableCanonicalJSON.canonicalBytes(.object([
      "method": .string(method), "filters": .object(filters), "order": .string(order),
      "pageSize": .integer(Int64(pageSize)),
    ]))
    let digest = RuntimeAgentExecutionStore.fingerprint(query)
    if let cursor {
      let parts = cursor.split(separator: ".", omittingEmptySubsequences: false)
      guard parts.count == 2, let id = UUID(uuidString: String(parts[0])),
        id.uuidString.lowercased() == parts[0], UUID(uuidString: String(parts[1])) != nil
      else {
        throw invalidCursor()
      }
      let snapshot = try read(String(parts[0]))
      guard snapshot.queryDigest == digest, snapshot.order == order,
        let index = snapshot.tokens.firstIndex(of: cursor)
      else { throw invalidCursor() }
      return projection(snapshot, index: index)
    }
    let rows = try items()
    let revision = UUID().uuidString.lowercased()
    var pages: [[JSONValue]] = []
    var current: [JSONValue] = []
    var bytes = 2
    var total = 0
    for row in rows {
      // Exact canonical UTF-8 byte count without allocating a fresh JSONEncoder + Data per row.
      let size = (try PortableCanonicalJSON.canonicalByteCount(row)) + 1
      guard size <= Self.maximumPageBytes else {
        throw AgentExecutionControlFailure(
          "inputTooLarge", "resource projection exceeds its page bound")
      }
      if current.count == pageSize || bytes + size > Self.maximumPageBytes {
        pages.append(current)
        current = []
        bytes = 2
      }
      total += size
      guard total <= Self.maximumSnapshotBytes else {
        throw AgentExecutionControlFailure(
          "operationUnavailable", "snapshot exceeds its storage bound")
      }
      current.append(row)
      bytes += size
    }
    if !current.isEmpty || pages.isEmpty { pages.append(current) }
    let snapshot = Snapshot(
      schemaVersion: "arkdeck.runtime-snapshot/1", revision: revision, queryDigest: digest,
      order: order, tokens: pages.map { _ in "\(revision).\(UUID().uuidString.lowercased())" },
      pages: pages)
    let snapshotJSON = JSONValue.object([
      "schemaVersion": .string(snapshot.schemaVersion),
      "revision": .string(snapshot.revision),
      "queryDigest": .string(snapshot.queryDigest),
      "order": .string(snapshot.order),
      "tokens": .array(snapshot.tokens.map(JSONValue.string)),
      "pages": .array(snapshot.pages.map(JSONValue.array)),
    ])
    let data = try PortableCanonicalJSON.canonicalBytes(snapshotJSON)
    guard data.count <= Self.maximumSnapshotBytes else {
      throw AgentExecutionControlFailure(
        "operationUnavailable", "snapshot exceeds its encoded storage bound")
    }
    let destination = file(revision)
    let key = directory.standardizedFileURL.path
    try retainSpace(for: data.count, dirKey: key, dirStat: dirStat)
    try writeSnapshotAtomically(destination: destination, data: data)
    recordSnapshotWritten(name: destination.lastPathComponent, size: Int64(data.count), dirKey: key)
    return projection(snapshot, index: 0)
  }

  /// Ephemeral presentation snapshots are written atomically with `0o600` and
  /// `O_NOFOLLOW | O_EXCL` + `rename` without forcing double `F_FULLFSYNC`
  /// platter barriers on read-only discovery calls (WAL/intent durability in
  /// `DurableFileWriter` is untouched).
  private func writeSnapshotAtomically(destination: URL, data: Data) throws {
    let tempURL = directory.appending(path: ".tmp-snap-\(UUID().uuidString.lowercased())")
    let fd = open(tempURL.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else {
      throw AgentExecutionControlFailure("recordUnreadable", "cannot create temporary snapshot")
    }
    var closed = false
    defer {
      if !closed { close(fd) }
    }
    do {
      try data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var written = 0
        while written < raw.count {
          let n = Darwin.write(fd, base.advanced(by: written), raw.count - written)
          if n < 0, errno == EINTR { continue }
          guard n > 0 else {
            throw AgentExecutionControlFailure("recordUnreadable", "cannot write snapshot bytes")
          }
          written += n
        }
      }
      _ = fchmod(fd, 0o600)
      close(fd)
      closed = true
      guard Darwin.rename(tempURL.path, destination.path) == 0 else {
        _ = Darwin.unlink(tempURL.path)
        throw AgentExecutionControlFailure("recordUnreadable", "cannot publish snapshot file")
      }
    } catch {
      if !closed {
        close(fd)
        closed = true
      }
      _ = Darwin.unlink(tempURL.path)
      throw error
    }
  }

  private func projection(_ snapshot: Snapshot, index: Int) -> JSONValue {
    let more = index + 1 < snapshot.pages.count
    return .object([
      "schemaVersion": .string("arkdeck.cli.page/1"), "pageKind": .string("snapshot"),
      "items": .array(snapshot.pages[index]), "order": .string(snapshot.order),
      "snapshotRevision": .string(snapshot.revision), "hasMore": .bool(more),
      "nextCursor": more ? .string(snapshot.tokens[index + 1]) : .null,
    ])
  }

  private func invalidCursor() -> AgentExecutionControlFailure {
    AgentExecutionControlFailure(
      "invalidCursor",
      "cursor is invalid, belongs to another query or its snapshot was reclaimed")
  }

  private func read(_ revision: String) throws -> Snapshot {
    let fd = open(file(revision).path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0, errno == ENOENT { throw invalidCursor() }
    guard fd >= 0 else {
      throw AgentExecutionControlFailure("recordUnreadable", "snapshot cannot be opened")
    }
    defer { close(fd) }
    var status = stat()
    guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
      status.st_uid == geteuid(), status.st_mode & 0o077 == 0, status.st_nlink == 1,
      status.st_size > 0, status.st_size <= Self.maximumSnapshotBytes
    else {
      throw AgentExecutionControlFailure(
        "recordUnreadable", "snapshot failed file identity or size validation")
    }
    var data = Data()
    data.reserveCapacity(Int(status.st_size))
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = Darwin.read(fd, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else {
        throw AgentExecutionControlFailure("recordUnreadable", "snapshot read failed")
      }
      if count == 0 { break }
      data.append(contentsOf: buffer.prefix(count))
      guard data.count <= Self.maximumSnapshotBytes else {
        throw AgentExecutionControlFailure("recordUnreadable", "snapshot grew beyond its bound")
      }
    }
    do {
      let object = try ControlFrameJSON.decodeObject(data, maximumBytes: Self.maximumSnapshotBytes)
      guard Set(object.keys) == ["schemaVersion", "revision", "queryDigest", "order", "tokens", "pages"],
        case .string(let schemaVersion)? = object["schemaVersion"],
        case .string(let storedRevision)? = object["revision"],
        case .string(let queryDigest)? = object["queryDigest"],
        case .string(let order)? = object["order"],
        case .array(let rawTokens)? = object["tokens"],
        case .array(let rawPages)? = object["pages"]
      else { throw invalidCursor() }
      var tokens: [String] = []
      tokens.reserveCapacity(rawTokens.count)
      for t in rawTokens {
        guard case .string(let s) = t else { throw invalidCursor() }
        tokens.append(s)
      }
      var pages: [[JSONValue]] = []
      pages.reserveCapacity(rawPages.count)
      for p in rawPages {
        guard case .array(let arr) = p else { throw invalidCursor() }
        pages.append(arr)
      }
      let snapshot = Snapshot(
        schemaVersion: schemaVersion, revision: storedRevision, queryDigest: queryDigest,
        order: order, tokens: tokens, pages: pages)
      guard snapshot.schemaVersion == "arkdeck.runtime-snapshot/1", snapshot.revision == revision,
        !snapshot.pages.isEmpty, snapshot.pages.count == snapshot.tokens.count,
        Set(snapshot.tokens).count == snapshot.tokens.count,
        snapshot.tokens.allSatisfy({ $0.hasPrefix("\(revision).") })
      else { throw invalidCursor() }
      return snapshot
    } catch {
      throw AgentExecutionControlFailure("recordUnreadable", "stored snapshot failed validation")
    }
  }

  private func retainSpace(for bytes: Int, dirKey: String, dirStat: stat) throws {
    let cached = Self.directoryLocksGuard.withLock { Self.directoryRings[dirKey] }
    if var ring = cached, ring.initialized,
      ring.dirMtimeSec == dirStat.st_mtimespec.tv_sec,
      ring.dirMtimeNsec == dirStat.st_mtimespec.tv_nsec
    {
      // Fast path: directory untouched externally since our last write.
      var total = ring.totalBytes + Int64(bytes)
      while ring.records.count >= 32 || total > 64 * 1024 * 1024 {
        let first = ring.records.removeFirst()
        _ = Darwin.unlink(directory.appending(path: first.name).path)
        ring.totalBytes -= first.size
        total -= first.size
      }
      Self.directoryLocksGuard.withLock { Self.directoryRings[dirKey] = ring }
      return
    }

    let values = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
    )
    .filter { $0.lastPathComponent.hasPrefix("snapshot-") && $0.pathExtension == "json" }
    guard values.count <= 32 else {
      throw AgentExecutionControlFailure(
        "recordUnreadable", "snapshot store exceeds its resource bound")
    }
    var records: [(url: URL, size: Int64, modified: Date)] = []
    var total = Int64(bytes)
    var existingTotal: Int64 = 0
    for url in values {
      var status = stat()
      guard lstat(url.path, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
        status.st_uid == geteuid(), status.st_nlink == 1, status.st_mode & 0o077 == 0,
        status.st_size > 0, status.st_size <= Self.maximumSnapshotBytes
      else {
        throw AgentExecutionControlFailure(
          "recordUnreadable", "snapshot retention found an unsafe file")
      }
      let date =
        try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        ?? .distantPast
      records.append((url, status.st_size, date))
      total += status.st_size
      existingTotal += status.st_size
    }
    records.sort {
      $0.modified == $1.modified
        ? $0.url.lastPathComponent < $1.url.lastPathComponent : $0.modified < $1.modified
    }
    while records.count >= 32 || total > 64 * 1024 * 1024 {
      let first = records.removeFirst()
      try FileManager.default.removeItem(at: first.url)
      total -= first.size
      existingTotal -= first.size
    }
    let updatedRing = DirectoryRingState(
      records: records.map { ($0.url.lastPathComponent, $0.size) },
      totalBytes: existingTotal,
      dirMtimeSec: dirStat.st_mtimespec.tv_sec,
      dirMtimeNsec: dirStat.st_mtimespec.tv_nsec,
      initialized: true)
    Self.directoryLocksGuard.withLock { Self.directoryRings[dirKey] = updatedRing }
  }

  private func recordSnapshotWritten(name: String, size: Int64, dirKey: String) {
    var postStat = stat()
    let hasStat = lstat(directory.path, &postStat) == 0
    Self.directoryLocksGuard.withLock {
      var ring = Self.directoryRings[dirKey] ?? DirectoryRingState()
      ring.records.append((name, size))
      ring.totalBytes += size
      if hasStat {
        ring.dirMtimeSec = postStat.st_mtimespec.tv_sec
        ring.dirMtimeNsec = postStat.st_mtimespec.tv_nsec
        ring.initialized = true
      } else {
        ring.initialized = false
      }
      Self.directoryRings[dirKey] = ring
    }
  }
}
