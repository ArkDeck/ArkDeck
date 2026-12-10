@testable import ArkDeckClientKit
import CryptoKit
import Darwin
import XCTest

@testable import ArkDeckAgentClient
@testable import ArkDeckAgentDaemon
@testable import ArkDeckBootstrap
@testable import ArkDeckCore
@testable import ArkDeckOpenHarmony
@testable import ArkDeckProcess
@testable import ArkDeckRuntime
@testable import ArkDeckStorage
@testable import ArkDeckWorkflows

extension AgentDaemonContractTests {
  // MARK: - Line framing (AIN-FRAMING-001)

  /// Connects, writes `payload` in `pieceBytes` slices, then reads until
  /// `expectedResponses` newline-terminated frames have arrived. Driving the
  /// socket by hand is the point: it pins the daemon's reassembly behaviour for
  /// frames that span many reads, which `AgentClient` alone cannot express.
  func exchangeRawFrames(
    socketPath: String, payload: Data, pieceBytes: Int, expectedResponses: Int
  ) throws -> [String] {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw AgentDaemonError.io("cannot create socket") }
    defer { close(fd) }
    // The daemon closes the connection on an oversize frame, so writing into a
    // closed peer must surface as EPIPE rather than killing the test process.
    var noSignal: Int32 = 1
    guard
      setsockopt(
        fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
        socklen_t(MemoryLayout<Int32>.size)) == 0
    else { throw AgentDaemonError.io("cannot suppress SIGPIPE") }
    // A frame the daemon never answers must fail the test rather than hang it.
    var receiveTimeout = timeval(tv_sec: 20, tv_usec: 0)
    guard
      setsockopt(
        fd, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout,
        socklen_t(MemoryLayout<timeval>.size)) == 0
    else { throw AgentDaemonError.io("cannot bound the receive timeout") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      socketPath.utf8CString.withUnsafeBytes { source in
        buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source.prefix(buffer.count)))
      }
    }
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else { throw AgentDaemonError.io("connect errno \(errno)") }

    try payload.withUnsafeBytes { raw in
      guard let base = raw.baseAddress else { return }
      var sent = 0
      while sent < raw.count {
        let piece = min(pieceBytes, raw.count - sent)
        var written = 0
        while written < piece {
          let result = write(fd, base + sent + written, piece - written)
          guard result > 0 else { throw AgentDaemonError.io("short write") }
          written += result
        }
        sent += piece
      }
    }

    guard expectedResponses > 0 else { return [] }
    var received = Data()
    var chunk = [UInt8](repeating: 0, count: 64 * 1024)
    while received.filter({ $0 == 0x0A }).count < expectedResponses {
      let count = read(fd, &chunk, chunk.count)
      guard count > 0 else { throw AgentDaemonError.io("closed before response") }
      received.append(contentsOf: chunk[0..<count])
    }
    return String(decoding: received, as: UTF8.self)
      .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
  }

  /// A production-shaped flash-bundle chunk is a full 2 MiB, which encodes to a
  /// ~2.8 MB frame and reaches the daemon in ~8 KiB socket reads — the frame
  /// that made reassembly quadratic. Driving a real begin/append/commit round
  /// trip proves byte-exactness rather than mere parseability: the staged file
  /// must hash to the digest pinned before the upload started, so a single
  /// dropped, duplicated or reordered byte fails the commit.
  func testLargeFrameSurvivesManySmallSocketReads() async throws {
    let targetStore = try RuntimeTargetStore(
      directoryURL: stateDirectory.appending(
        path:
          "targets-framing", directoryHint: .isDirectory))
    let target = try targetStore.adopt(
      stableIdentitySHA256: String(repeating: "a", count: 64),
      connectKey: "150100424a544e4600",
      toolVersion: "3.2.0f",
      nowUTC: "2026-07-30T00:00:00Z"
    ).record
    let artifactStore = try RuntimeArtifactStore(
      rootURL: stateDirectory.appending(
        path:
          "artifacts-framing", directoryHint: .isDirectory),
      nowUTC: { "2026-07-30T00:00:00Z" })

    var scratch = [UInt8](repeating: 0, count: 512 * 1024)
    var seed: UInt64 = 0x2545_F491_4F6C_DD1D
    for index in scratch.indices {
      seed ^= seed << 13
      seed ^= seed >> 7
      seed ^= seed << 17
      scratch[index] = UInt8(truncatingIfNeeded: seed)
    }
    let bytes = Data(scratch)
    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    let policy = FlashBundleImportPolicy(
      expectedByteCount: bytes.count, expectedSHA256: digest
    ) { url in
      guard try Data(contentsOf: url) == bytes else {
        throw FlashBundleArtifactImportError.invalidBundle("framing fixture bytes")
      }
      return FlashBundleImportValidation(byteCount: bytes.count, sha256: digest)
    }
    let (handler, _) = try makeStack(
      targetStore: targetStore, artifactStore: artifactStore,
      flashBundleImportPolicy: policy)
    let server = try startServer(handler)
    let client = AgentClient(socketPath: server.socketURL.path)

    let begin = try client.request(
      method: "artifact.import.begin",
      params: [
        "schemaVersion": .string(ArtifactImportIntent.schemaVersion),
        "importRequestId": .string("framing-import"), "kind": .string("flash-bundle"),
        "bindingRevision": .string(String(target.bindingRevision)), "deviceProfile": .string("dayu200"),
        "targetId": .string(target.targetID),
        "name": .string("images.tar.gz"),
        "byteCount": .string(String(bytes.count)),
        "sha256": .string(digest),
      ])
    guard case .object(let beginFields) = begin,
      case .string(let uploadID)? = beginFields["importId"]
    else {
      return XCTFail("flash begin must return a bounded upload identity")
    }

    let identifier = UUID().uuidString
    var payload = try JSONEncoder().encode(
      AgentWireProtocol.Request(
        id: identifier, method: "artifact.import.append",
        params: importAppendParams(id: uploadID, offset: 0, bytes: bytes)))
    XCTAssertGreaterThan(payload.count, 690_000)
    payload.append(0x0A)

    let responses = try exchangeRawFrames(
      socketPath: server.socketURL.path, payload: payload,
      pieceBytes: 8 * 1024, expectedResponses: 1)
    XCTAssertEqual(responses.count, 1)
    let appended = try JSONDecoder().decode(
      AgentWireProtocol.Response.self, from: Data(responses[0].utf8))
    XCTAssertEqual(appended.id, identifier)
    XCTAssertTrue(appended.ok, appended.error?.message ?? "-")
    XCTAssertEqual(try ArtifactImportProjection(XCTUnwrap(appended.result)).nextOffset, bytes.count)

    let commit = try client.request(
      method: "artifact.import.commit",
      params: ["importId": .string(uploadID), "generation": .string("1")])
    guard case .object(let projection) = commit, case .object(let fields)? = projection["receipt"] else {
      return XCTFail("flash commit must return the published artifact facts")
    }
    XCTAssertEqual(fields["artifactDigest"], .string(digest))
    XCTAssertEqual(fields["byteCount"], .string(String(bytes.count)))
  }

  /// Frame boundaries, not read boundaries, delimit requests: several frames in
  /// one write are answered in order, and bare terminators are skipped rather
  /// than answered or treated as corruption.
  func testPipelinedAndEmptyFramesKeepFrameSemantics() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)

    let firstID = UUID().uuidString
    let secondID = UUID().uuidString
    var payload = Data("\n".utf8)
    for identifier in [firstID, secondID] {
      payload.append(
        try JSONEncoder().encode(
          AgentWireProtocol.Request(id: identifier, method: "health", params: nil)))
      payload.append(contentsOf: [0x0A, 0x0A])
    }

    let responses = try exchangeRawFrames(
      socketPath: server.socketURL.path, payload: payload,
      pieceBytes: payload.count, expectedResponses: 2)
    XCTAssertEqual(responses.count, 2)
    let decoded = try responses.map {
      try JSONDecoder().decode(AgentWireProtocol.Response.self, from: Data($0.utf8))
    }
    XCTAssertEqual(decoded.map(\.id), [firstID, secondID])
    XCTAssertTrue(decoded.allSatisfy(\.ok))
  }

  /// The bytes already searched belong to the frame just consumed, so the next
  /// frame must be searched from the start of what is left. This is the case
  /// that catches a stale search offset: a long frame is followed by a much
  /// shorter one, so after the long frame is consumed the remaining frame ends
  /// well before the offset reached while accumulating its predecessor. A
  /// scanner that resumed from that offset would leave the short frame
  /// unanswered forever.
  func testShortFrameTrailingALongOneIsNotSkipped() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)

    let longID = UUID().uuidString
    let shortID = UUID().uuidString
    var payload = try JSONEncoder().encode(
      AgentWireProtocol.Request(
        id: longID, method: "health",
        params: ["padding": .string(String(repeating: "p", count: 512 * 1024))]))
    payload.append(0x0A)
    payload.append(
      try JSONEncoder().encode(
        AgentWireProtocol.Request(id: shortID, method: "health", params: nil)))
    payload.append(0x0A)

    let responses = try exchangeRawFrames(
      socketPath: server.socketURL.path, payload: payload,
      pieceBytes: 8 * 1024, expectedResponses: 2)
    XCTAssertEqual(responses.count, 2)
    let decoded = try responses.map {
      try JSONDecoder().decode(AgentWireProtocol.Response.self, from: Data($0.utf8))
    }
    XCTAssertEqual(decoded.map(\.id), [longID, shortID])
    XCTAssertEqual(decoded[0].error?.code, "invalidParams")
    XCTAssertTrue(decoded[1].ok)
  }

  /// The frame-bomb guard still ends the connection before an unterminated
  /// frame can grow without bound.
  func testUnterminatedOversizeFrameStillDisconnects() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let payload = Data(repeating: 0x41, count: 5 * 1024 * 1024)  // no terminator
    XCTAssertThrowsError(
      try exchangeRawFrames(
        socketPath: server.socketURL.path, payload: payload,
        pieceBytes: 64 * 1024, expectedResponses: 1))
  }

  /// Sends one framed request and hangs up hard without reading the response.
  /// `SO_LINGER 0` forces a reset rather than a graceful close, so the daemon's
  /// write finds a peer that is already gone.
  func sendFrameAndHangUp(socketPath: String, identifier: String) throws {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw AgentDaemonError.io("cannot create socket") }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      socketPath.utf8CString.withUnsafeBytes { source in
        buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source.prefix(buffer.count)))
      }
    }
    let connected = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      close(fd)
      throw AgentDaemonError.io("connect errno \(errno)")
    }
    var frame = try JSONEncoder().encode(
      AgentWireProtocol.Request(id: identifier, method: "health", params: nil))
    frame.append(0x0A)
    _ = frame.withUnsafeBytes { raw -> Int in
      write(fd, raw.baseAddress!, raw.count)
    }
    var reset = linger(l_onoff: 1, l_linger: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_LINGER, &reset, socklen_t(MemoryLayout<linger>.size))
    close(fd)
  }

  /// A client that hangs up before reading its response must cost the daemon
  /// that one connection and nothing else. The daemon is long-lived and shared
  /// - it holds every job, session, capability and in-flight upload - so an
  /// interrupted CLI must not be able to take it down. Without suppression the
  /// response write raises SIGPIPE and kills this test process outright, which
  /// is exactly the failure being pinned.
  func testAClientHangingUpCostsOnlyItsOwnConnection() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)

    for round in 1...5 {
      try sendFrameAndHangUp(
        socketPath: server.socketURL.path, identifier: "hangup-\(round)")
      Thread.sleep(forTimeInterval: 0.1)
    }

    let client = AgentClient(socketPath: server.socketURL.path)
    let health = try client.request(method: "health")
    guard case .object(let fields) = health,
      case .string(let status)? = fields["status"]
    else {
      return XCTFail("daemon must still answer after clients hang up")
    }
    XCTAssertEqual(status, "ok")
  }

  // MARK: - Client transport

  /// The daemon drops the connection on an oversize frame, so a request larger
  /// than the frame bomb guard finds the peer gone mid-write. That must reach
  /// the caller as a transport error: under the default SIGPIPE disposition the
  /// write instead kills the whole process, taking down a CLI invocation or a
  /// campaign attempt in a way no `catch` can observe.
  func testWriteIntoAClosedPeerFailsAsTransportNotSignal() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let client = AgentClient(socketPath: server.socketURL.path)

    // Comfortably past the daemon's 4 MiB guard, so it closes before the last
    // byte is written.
    let oversize = String(repeating: "p", count: 6 * 1024 * 1024)
    XCTAssertThrowsError(
      try client.request(method: "health", params: ["padding": .string(oversize)])
    ) { error in
      guard case AgentClientError.transport = error else {
        return XCTFail("expected a transport error, got \(error)")
      }
    }
    // The connection is per-request, so the client must still work afterwards.
    XCTAssertNoThrow(try client.request(method: "health"))
  }

  /// A response larger than one socket read must be reassembled from its own
  /// frame terminator, not from read boundaries. The stand-in server writes in
  /// small pieces so the client is forced through many partial reads.
  func testLargeResponseIsReassembledAcrossManyReads() throws {
    let socketURL = stateDirectory.appending(path: "stub.sock")
    try FileManager.default.createDirectory(
      at: stateDirectory, withIntermediateDirectories: true)
    let payloadBytes = 4 * 1024 * 1024
    let identifier = "stub-response-id"
    var encodedResponse = try JSONEncoder().encode(
      StubResponse(
        id: identifier, ok: true,
        result: .object(["padding": .string(String(repeating: "q", count: payloadBytes))]),
        error: nil))
    encodedResponse.append(0x0A)
    let response = encodedResponse

    let listenerFD = socket(AF_UNIX, SOCK_STREAM, 0)
    XCTAssertGreaterThanOrEqual(listenerFD, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      socketURL.path.utf8CString.withUnsafeBytes { source in
        buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: source.prefix(buffer.count)))
      }
    }
    let bound = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(listenerFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    XCTAssertEqual(bound, 0)
    XCTAssertEqual(listen(listenerFD, 4), 0)

    let served = expectation(description: "stub server answered")
    DispatchQueue.global().async {
      defer { close(listenerFD) }
      let connectionFD = accept(listenerFD, nil, nil)
      guard connectionFD >= 0 else { return served.fulfill() }
      defer { close(connectionFD) }
      var suppressSignal: Int32 = 1
      _ = setsockopt(
        connectionFD, SOL_SOCKET, SO_NOSIGPIPE, &suppressSignal,
        socklen_t(MemoryLayout<Int32>.size))
      func readFrame() -> Data {
        var result = Data(); var byte: UInt8 = 0
        while read(connectionFD, &byte, 1) == 1 { if byte == 0x0A { break }; result.append(byte) }
        return result
      }
      guard let health = try? ControlProtocolContract.requestFields(readFrame()),
        health["method"] == .string("health"), let id = health["id"],
        let answer = try? currentHealthResponse(id: id) else { return served.fulfill() }
      _ = answer.withUnsafeBytes { write(connectionFD, $0.baseAddress!, $0.count) }
      guard let business = try? ControlProtocolContract.requestFields(readFrame()),
        business["method"] == .string("job.status") else { return served.fulfill() }
      response.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var sent = 0
        while sent < raw.count {
          let piece = min(8 * 1024, raw.count - sent)
          var written = 0
          while written < piece {
            let result = write(connectionFD, base + sent + written, piece - written)
            if result <= 0 { return served.fulfill() }
            written += result
          }
          sent += piece
        }
      }
      served.fulfill()
    }

    let client = AgentClient(socketPath: socketURL.path)
    defer { wait(for: [served], timeout: 30) }
    let result = try client.request(method: "job.status", id: identifier)
    guard case .object(let fields) = result,
      case .string(let padding)? = fields["padding"]
    else {
      return XCTFail("stub result must survive reassembly")
    }
    XCTAssertEqual(padding.utf8.count, payloadBytes)
    XCTAssertTrue(padding.allSatisfy { $0 == "q" })
  }

  struct StubResponse: Codable {
    let id: String
    let ok: Bool
    let result: JSONValue?
    let error: AgentWireProtocol.WireError?
  }

  final class LockedAgentResponses: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [JSONValue?] = [nil, nil]

    func store(_ value: JSONValue?, at index: Int) {
      lock.withLock { storage[index] = value }
    }

    var values: [JSONValue?] {
      lock.withLock { storage }
    }
  }

  // MARK: - UDS integration

  func testTwoConcurrentClientsShareOneDaemon() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    let clientA = AgentClient(socketPath: server.socketURL.path)
    let clientB = AgentClient(socketPath: server.socketURL.path)

    let group = DispatchGroup()
    let results = LockedAgentResponses()
    for (index, client) in [clientA, clientB].enumerated() {
      group.enter()
      DispatchQueue.global().async {
        let value = try? client.request(method: "health")
        results.store(value, at: index)
        group.leave()
      }
    }
    XCTAssertEqual(group.wait(timeout: .now() + 15), .success)
    for value in results.values {
      guard case .object(let fields)? = value else {
        return XCTFail("both clients must get a health object")
      }
      XCTAssertEqual(fields["status"], .string("ok"))
      XCTAssertEqual(
        fields["catalogDigest"], .string(RuntimeOperationCatalog.catalogDigest))
    }
  }

  func testSocketIsUserPrivateAndZeroNetwork() throws {
    let (handler, _) = try makeStack()
    let server = try startServer(handler)
    var directoryStat = stat()
    XCTAssertEqual(stat(stateDirectory.path, &directoryStat), 0)
    XCTAssertEqual(directoryStat.st_mode & 0o777, 0o700, "state directory must be 0700")
    var socketStat = stat()
    XCTAssertEqual(stat(server.socketURL.path, &socketStat), 0)
    XCTAssertEqual(socketStat.st_mode & 0o777, 0o600, "socket must be 0600")
    XCTAssertEqual(socketStat.st_mode & S_IFMT, S_IFSOCK)
  }

  /// Found by self-testing the device-window plan: a deep state directory
  /// pushed the socket past Darwin's 104-byte sun_path limit and the error
  /// said only "too long". The limit is a platform fact; the actionable
  /// message is the contract.
  func testOverlongSocketPathFailsWithAnActionableMessage() throws {
    let (handler, _) = try makeStack()
    let deep = stateDirectory.appending(
      path:
        String(repeating: "d", count: 120), directoryHint: .isDirectory)
    let server = AgentDaemonServer(
      stateDirectory: deep, handler: handler, nowUTC: { "2026-07-29T00:00:00Z" })
    do {
      _ = try server.start()
      XCTFail("an overlong socket path must fail closed")
    } catch let error as AgentDaemonError {
      guard case .io(let message) = error else { return XCTFail("unexpected \(error)") }
      XCTAssertTrue(message.contains("platform limit"), message)
      XCTAssertTrue(message.contains("--state-dir"), "the fix must be named: \(message)")
    }
    let client = AgentClient(socketPath: deep.appending(path: "agentd.sock").path)
    do {
      _ = try client.request(method: "health")
      XCTFail("client must refuse an overlong socket path too")
    } catch let error as AgentClientError {
      guard case .connectFailed(let message) = error else {
        return XCTFail("unexpected \(error)")
      }
      XCTAssertTrue(message.contains("platform limit"), message)
    }
  }

  func testSecondInstanceReturnsExistingInfo() throws {
    let (handler, _) = try makeStack()
    let first = try startServer(handler)
    let second = AgentDaemonServer(
      stateDirectory: stateDirectory, handler: handler, nowUTC: { "2026-07-29T00:01:00Z" })
    let result = try second.start()
    guard case .alreadyRunning(let instance) = result else {
      return XCTFail("second start must report the existing instance, got \(result)")
    }
    XCTAssertEqual(instance.pid, getpid())
    XCTAssertEqual(instance.socketPath, first.socketURL.path)
    XCTAssertEqual(instance.protocolVersion, AgentWireProtocol.version)
  }

  /// Process-level: the in-process server tests all passed while the real
  /// arkdeck-agentd binary died the instant it printed "listening" -
  /// `dispatchMain()` pthread_exits the main thread out from under an
  /// async top level. Only running the actual binary catches that class of
  /// defect, so this test spawns it and talks to it over the socket.
  ///
  /// The daemon runs here with no ARKDECK_* configuration at all - see
  /// `launchProductionDaemon`, which declares that instead of inheriting it -
  /// so the operation availability asserted below is the unconfigured
  /// composition's.
  /// `testConfiguredHDCDoesNotPublishFlashWhenTheArkForgeLaneIsAbsent` covers
  /// the HDC-configured but lane-absent one.
  func testDaemonBinaryStaysAliveAndServesRequests() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    // Short path: sun_path is 104 bytes, and the default temp directory
    // plus a UUID already crowds it.
    let shortState = URL(filePath: NSHomeDirectory())
      .appending(
        path: ".arkdeck-test-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: shortState) }

    let process = try launchProductionDaemon(binary: binary, stateDirectory: shortState)
    defer {
      if process.isRunning { process.terminate() }
    }

    let socketURL = shortState.appending(path: "agentd.sock")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: socketURL.path), "daemon never created its socket")

    // The defect signature: alive at socket creation, dead a moment later.
    usleep(500_000)
    XCTAssertTrue(process.isRunning, "daemon exited right after announcing itself")

    let client = AgentClient(socketPath: socketURL.path)
    guard case .object(let health) = try client.request(method: "health") else {
      return XCTFail("health must answer from the real binary")
    }
    XCTAssertEqual(health["status"], .string("ok"))
    let operations = try listOperations(socketPath: socketURL.path)
    for reference in ["flash.full-restore@1", "flash.dayu200"] {
      guard let flash = operations[reference] else {
        return XCTFail("production daemon must publish \(reference) availability")
      }
      XCTAssertEqual(flash.availability, "unavailable", reference)
      XCTAssertTrue(
        flash.reasons.contains { $0.contains("ARKDECK_ARKFORGE_BUNDLE_PATH is unset") },
        "the provider must publish its absent lane: \(flash.reasons)")
      XCTAssertTrue(
        flash.reasons.contains { text in
          Self.unconfiguredRockchipBlockers.contains { text.contains($0) }
        },
        "the Rockchip route must also refuse through its own composition: \(flash.reasons)")
      // A composition that forgot to register the provider reports a generic
      // blocker and still looks unavailable for the right-looking reason.
      XCTAssertFalse(
        flash.reasons.contains { $0.contains("is not registered") },
        "the production daemon must register the ArkForge provider: \(flash.reasons)")
    }
    let expectedAliasFlash = try XCTUnwrap(operations["flash.dayu200"])

    // Every operation the production registry can answer for carries a
    // machine-readable code beside its prose (PRODUCT-LOOP §8).
    //
    // The prose alone had four naming conventions at once — English sentences,
    // dotted camelCase and snake_case in a single array — so the only way to
    // branch on it was to substring-match English, and rewording a sentence
    // silently changed what a caller did. The assertion just above is the
    // living example: it has to match the engine's own wording because the
    // `provider_not_registered` spelling it wanted never existed on this path.
    //
    // Stated over the whole registry rather than one reference, so a provider
    // or dispatcher that starts contributing a reason without a code fails
    // here rather than reaching an agent as an uncategorised string.
    let vocabulary = Set(RuntimeAvailabilityReasonCode.allCases.map(\.rawValue))
    for (reference, operation) in try listOperations(socketPath: socketURL.path) {
      XCTAssertEqual(
        operation.reasonCodes.count, operation.reasons.count,
        "\(reference) answers with \(operation.reasons.count) reasons and "
          + "\(operation.reasonCodes.count) codes; they are positionally paired")
      XCTAssertTrue(
        operation.reasonCodes.allSatisfy(vocabulary.contains),
        "\(reference) answered outside the closed vocabulary: \(operation.reasonCodes)")
      // The origin travels with every code, over the wire, positionally
      // paired the same way. An operator branches on this before the code.
      XCTAssertEqual(
        operation.reasonOrigins.count, operation.reasonCodes.count,
        "\(reference) pairs \(operation.reasonCodes.count) codes with "
          + "\(operation.reasonOrigins.count) origins")
      XCTAssertEqual(
        operation.reasonOrigins,
        operation.reasonCodes.compactMap {
          RuntimeAvailabilityReasonCode(rawValue: $0)?.origin.rawValue
        },
        "\(reference) origins must be the ones its own codes classify to")
      if operation.availability == "unavailable" {
        XCTAssertFalse(
          operation.reasonCodes.isEmpty,
          "\(reference) is unavailable and says nothing a caller can branch on")
      } else {
        XCTAssertTrue(
          operation.reasonCodes.isEmpty,
          "\(reference) is available and still carries \(operation.reasonCodes)")
      }
    }

    let cliURL = productsDirectory.appending(path: "arkdeck")
    XCTAssertTrue(
      FileManager.default.isExecutableFile(atPath: cliURL.path),
      "the production CLI must be built beside the daemon")
    let cli = Process()
    cli.executableURL = cliURL
    cli.arguments = [
      "operation", "list", "--socket", socketURL.path, "--json",
    ]
    let cliOutput = Pipe()
    let cliError = Pipe()
    cli.standardOutput = cliOutput
    cli.standardError = cliError
    try cli.run()
    cli.waitUntilExit()
    let cliOutputData = cliOutput.fileHandleForReading.readDataToEndOfFile()
    let cliErrorData = cliError.fileHandleForReading.readDataToEndOfFile()
    XCTAssertEqual(
      cli.terminationStatus, 0,
      String(decoding: cliErrorData, as: UTF8.self))
    guard
      case .array(let listedOperations) = try JSONDecoder().decode(
        JSONValue.self, from: cliOutputData),
      case .object(let listedFlash)? = listedOperations.first(where: { item in
        guard case .object(let fields) = item else { return false }
        return fields["reference"] == .string("flash.dayu200")
      })
    else {
      return XCTFail("arkdeck operation list must expose daemon availability")
    }
    XCTAssertEqual(
      listedOperations.count, RuntimeOperationCatalog.operations.count,
      "the production CLI must expose exactly the executable catalog roster")
    XCTAssertEqual(listedFlash["availability"], .string("unavailable"))
    XCTAssertEqual(
      listedFlash["reasons"], .array(expectedAliasFlash.reasons.map(JSONValue.string)))

    process.terminate()
    let stopDeadline = Date().addingTimeInterval(10)
    while process.isRunning && Date() < stopDeadline { usleep(50_000) }
    XCTAssertFalse(process.isRunning, "SIGTERM must stop the daemon")
    // "It stopped" was too weak an assertion: the first device window
    // showed the daemon dying on SIGTRAP (exit 133) because a signal
    // arriving while the async main task was suspended trapped the
    // concurrency runtime before any handler ran. Shutdown must be a
    // clean exit(0), not a crash.
    XCTAssertEqual(
      process.terminationReason, .exit,
      "SIGTERM must be a clean shutdown, not a signal death")
    XCTAssertEqual(process.terminationStatus, 0, "clean shutdown exits zero")
  }

  func testProductionDaemonComposesEveryRegisteredWorkspaceProject() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortState = URL(filePath: NSHomeDirectory()).appending(
      path: ".arkdeck-workspace-project-test-\(UInt32.random(in: 0..<100_000))",
      directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: shortState) }
    try makePrivateDaemonStateDirectory(shortState)
    let firstRoot = shortState.appending(path: "project-a", directoryHint: .isDirectory)
    let secondRoot = shortState.appending(path: "project-b", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: firstRoot.appending(path: "apple/Packages/ArkDeckKit", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    try Data("// fixture".utf8).write(
      to: firstRoot.appending(path: "apple/Packages/ArkDeckKit/Package.swift"))
    try FileManager.default.createDirectory(
      at: secondRoot.appending(path: "entry/src/main", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: secondRoot.appending(path: "build-profile.json5"))
    try Data("{}".utf8).write(
      to: secondRoot.appending(path: "entry/src/main/module.json5"))
    let hvigor = secondRoot.appending(path: "hvigorw.js")
    try Data("// fixture".utf8).write(to: hvigor)
    let sdk = shortState.appending(path: "sdk", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: sdk.appending(path: "default/openharmony", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    let store = try RuntimeWorkspaceProjectStore(rootURL: shortState)
    let first = try store.register(
      requestID: "production-project-a", kind: "arkdeck", rootPath: firstRoot.path,
      projectRef: "a-arkdeck")
    let second = try store.register(
      requestID: "production-project-b", kind: "openharmony", rootPath: secondRoot.path,
      projectRef: "b-openharmony")

    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState,
      extraEnvironment: [
        "ARKDECK_DEVECO_NODE_PATH": "/usr/bin/true",
        "ARKDECK_DEVECO_HVIGOR_PATH": hvigor.path,
        "ARKDECK_DEVECO_SDK_HOME": sdk.path,
      ])
    defer { stopProductionDaemon(process) }
    let socketURL = shortState.appending(path: "agentd.sock")
    let client = try AgentClient(socketPath: socketURL.path)

    let response = try client.request(method: "workspace.project.list")
    guard case .object(let collection) = response,
      case .array(let rows)? = collection["projects"]
    else { return XCTFail("production project list must be a versioned collection") }
    XCTAssertEqual(collection["schemaVersion"], .string("arkdeck.workspace-project-list/1"))
    XCTAssertEqual(
      Set(rows.compactMap { row -> String? in
        guard case .object(let fields) = row, case .string(let ref)? = fields["projectRef"]
        else { return nil }
        XCTAssertEqual(fields["configurationStatus"], .string("active"))
        XCTAssertEqual(fields["availability"], .string("available"))
        XCTAssertNotEqual(fields["reasonCode"], .string("workspace_runtime_restart_required"))
        return ref
      }),
      [first.projectRef, second.projectRef])
    let rendered = String(decoding: try JSONEncoder().encode(response), as: UTF8.self)
    XCTAssertFalse(rendered.contains(firstRoot.path))
    XCTAssertFalse(rendered.contains(secondRoot.path))
    let operations = try listOperations(socketPath: socketURL.path)
    XCTAssertEqual(
      operations["workspace.read-source-range@1"]?.availability, "available",
      "a later OpenHarmony profile must not be blocked by the first ArkDeck profile")
  }

  func testProductionDaemonKeepsADriftedWorkspaceProjectRepairable() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortState = URL(filePath: NSHomeDirectory()).appending(
      path: ".arkdeck-workspace-drift-test-\(UInt32.random(in: 0..<100_000))",
      directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: shortState) }
    try makePrivateDaemonStateDirectory(shortState)
    let root = shortState.appending(path: "project", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: root.appending(path: "apple/Packages/ArkDeckKit", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    try Data("// fixture".utf8).write(
      to: root.appending(path: "apple/Packages/ArkDeckKit/Package.swift"))
    let store = try RuntimeWorkspaceProjectStore(rootURL: shortState)
    let registered = try store.register(
      requestID: "production-project-drift", kind: "arkdeck", rootPath: root.path,
      projectRef: "drifted-arkdeck")
    let original = shortState.appending(path: "original-project", directoryHint: .isDirectory)
    try FileManager.default.moveItem(at: root, to: original)
    try FileManager.default.createDirectory(
      at: root.appending(path: "apple/Packages/ArkDeckKit", directoryHint: .isDirectory),
      withIntermediateDirectories: true)
    try Data("// replacement".utf8).write(
      to: root.appending(path: "apple/Packages/ArkDeckKit/Package.swift"))

    let process = try launchProductionDaemon(binary: binary, stateDirectory: shortState)
    defer { stopProductionDaemon(process) }
    let client = try AgentClient(socketPath: shortState.appending(path: "agentd.sock").path)

    guard case .object(let shown) = try client.request(
      method: "workspace.project.show",
      params: ["projectRef": .string(registered.projectRef)])
    else { return XCTFail("drifted project must remain discoverable") }
    XCTAssertEqual(shown["configurationStatus"], .string("active"))
    XCTAssertEqual(shown["availability"], .string("unavailable"))
    guard case .string(let reason)? = shown["reason"] else {
      return XCTFail("root drift must publish its path-free reason")
    }
    XCTAssertTrue(
      reason.contains("root identity changed"),
      "root drift must remain a path-free, actionable availability reason")

    guard case .object(let updated) = try client.request(
      method: "workspace.project.update",
      params: [
        "projectRef": .string(registered.projectRef),
        "expectedGeneration": .string("1"),
        "kind": .string("arkdeck"),
        "root": .string(root.path),
      ])
    else { return XCTFail("the live owner must let the operator repair the grant") }
    XCTAssertEqual(updated["generation"], .string("2"))
    XCTAssertEqual(updated["configurationStatus"], .string("runtimeRestartRequired"))
    XCTAssertTrue(process.isRunning)
    XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
  }

  func testProductionDaemonAdvancesRuntimeTargetFromOwnerOnlyRockchipLineage() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortRoot = URL(filePath: NSHomeDirectory())
      .appending(
        path:
          ".arkdeck-lineage-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    let rockchipRoot = shortRoot.appending(path: "ArkDeck", directoryHint: .isDirectory)
    let daemonState = rockchipRoot.appending(path: "Agentd", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: shortRoot) }

    let previousIdentity = String(repeating: "a", count: 64)
    let serial = "loader-mode-serial"
    let currentIdentity = SHA256.hash(data: Data(serial.utf8)).map {
      String(format: "%02x", $0)
    }.joined()
    let targets = try RuntimeTargetStore(
      directoryURL: daemonState.appending(path: "targets", directoryHint: .isDirectory))
    let adopted = try targets.adopt(
      stableIdentitySHA256: previousIdentity,
      connectKey: "normal-mode-connect-key",
      toolVersion: "3.2.0f",
      nowUTC: "2026-08-03T00:00:00Z"
    ).record
    _ = try RockchipProductBindingStore(rootURL: rockchipRoot).install(
      RockchipProductBindingSnapshot(
        revision: 2,
        serial: serial,
        usbTopology: "17956864",
        evidence: [
          "identity:serial-sha256=\(currentIdentity)",
          "rebind:user-selection-sha256=\(String(repeating: "b", count: 64))",
          "identity:previous-serial-sha256=\(previousIdentity)",
          "binding:previous-revision=1",
          "binding:previous-usb-topology=18874368",
        ]))

    let process = try launchProductionDaemon(binary: binary, stateDirectory: daemonState)
    defer {
      if process.isRunning { process.terminate() }
    }
    let socketURL = daemonState.appending(path: "agentd.sock")
    let client = AgentClient(socketPath: socketURL.path)
    guard case .object(let health) = try client.request(method: "health") else {
      return XCTFail("the reconciled production daemon must answer health")
    }
    XCTAssertEqual(health["status"], .string("ok"))

    let reconciled = try XCTUnwrap(
      RuntimeTargetStore(
        directoryURL: daemonState.appending(path: "targets", directoryHint: .isDirectory)
      ).find(targetID: adopted.targetID))
    XCTAssertEqual(reconciled.targetID, adopted.targetID)
    XCTAssertEqual(reconciled.connectKey, adopted.connectKey)
    XCTAssertEqual(reconciled.stablePhysicalIdentitySHA256, currentIdentity)
    XCTAssertEqual(reconciled.bindingRevision, 2)
  }

  /// Production startup must not promote the executable fixture into a live
  /// HDC identity. Fixture hosting has an explicit test-only composition; the
  /// real daemon requires a registered semantic profile plus an identity-bound
  /// retained spawn before it opens its control socket.
  func testProductionDaemonRejectsUnregisteredConfiguredHDCBeforeOpeningUDS() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortState = URL(filePath: NSHomeDirectory())
      .appending(
        path: ".arkdeck-test-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: shortState) }
    let hdcFixture = productsDirectory.appending(path: "ArkDeckFakeHDCFixture")
    guard FileManager.default.isExecutableFile(atPath: hdcFixture.path) else {
      throw XCTSkip("ArkDeckFakeHDCFixture binary not built")
    }

    let hdcPort = try availableDaemonLoopbackPort()
    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState, hdcPath: hdcFixture.path,
      extraEnvironment: ["OHOS_HDC_SERVER_PORT": String(hdcPort)])
    defer {
      if process.isRunning { process.terminate() }
    }
    let socketURL = shortState.appending(path: "agentd.sock")
    XCTAssertFalse(
      FileManager.default.fileExists(atPath: socketURL.path),
      "an unregistered HDC fixture must not become a production Runtime")
    let stopDeadline = Date().addingTimeInterval(10)
    while process.isRunning && Date() < stopDeadline { usleep(50_000) }
    XCTAssertFalse(process.isRunning, "identity refusal must close startup")
    process.waitUntilExit()
    XCTAssertNotEqual(process.terminationStatus, 0)
  }

  func testWaterFlowProductionProfilePublishesTheClosedWorkspaceOperations() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortState = URL(filePath: NSHomeDirectory())
      .appending(
        path: ".arkdeck-test-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    let project = URL(filePath: NSHomeDirectory())
      .appending(
        path: ".arkdeck-waterflow-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    let module = project.appending(path: "entry/src/main", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: project.appending(path: "build-profile.json5"))
    try Data("{}".utf8).write(to: module.appending(path: "module.json5"))
    let hvigor = project.appending(path: "hvigorw.js")
    try Data("// fixture".utf8).write(to: hvigor)
    let sdk = project.appending(path: "sdk/default/openharmony", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sdk, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: shortState)
      try? FileManager.default.removeItem(at: project)
    }

    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState,
      extraEnvironment: [
        "ARKDECK_WORKSPACE_PROJECTS": "demo-app=\(project.path)",
        "ARKDECK_WORKSPACE_ACTIVE_PROJECT": "demo-app",
        "ARKDECK_DEVECO_NODE_PATH": "/usr/bin/true",
        "ARKDECK_DEVECO_HVIGOR_PATH": hvigor.path,
        "ARKDECK_DEVECO_SDK_HOME": project.appending(path: "sdk").path,
      ])
    defer { if process.isRunning { process.terminate() } }
    let socketURL = shortState.appending(path: "agentd.sock")
    XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))
    let operations = try listOperations(socketPath: socketURL.path)
    for reference in [
      "workspace.apply-patch@1", "workspace.build-openharmony@1",
      "workspace.run-tests@1", "workspace.revert-patch@1",
      "workspace.read-source-range@1",
    ] {
      XCTAssertEqual(
        operations[reference]?.availability, "available",
        "\(reference): \(operations[reference]?.reasons ?? [])")
    }
  }

  func testWaterFlowProductionProfileFailsClosedWhenItsSDKIsAbsent() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    guard FileManager.default.fileExists(atPath: binary.path) else {
      throw XCTSkip("arkdeck-agentd binary not built")
    }
    let shortState = URL(filePath: NSHomeDirectory())
      .appending(
        path: ".arkdeck-test-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    let project = URL(filePath: NSHomeDirectory())
      .appending(
        path:
          ".arkdeck-waterflow-\(UInt32.random(in: 0..<100_000))", directoryHint: .isDirectory)
    let module = project.appending(path: "entry/src/main", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: module, withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: project.appending(path: "build-profile.json5"))
    try Data("{}".utf8).write(to: module.appending(path: "module.json5"))
    let hvigor = project.appending(path: "hvigorw.js")
    try Data("// fixture".utf8).write(to: hvigor)
    defer {
      try? FileManager.default.removeItem(at: shortState)
      try? FileManager.default.removeItem(at: project)
    }

    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState,
      extraEnvironment: [
        "ARKDECK_WORKSPACE_PROJECTS": "demo-app=\(project.path)",
        "ARKDECK_WORKSPACE_ACTIVE_PROJECT": "demo-app",
        "ARKDECK_DEVECO_NODE_PATH": "/usr/bin/true",
        "ARKDECK_DEVECO_HVIGOR_PATH": hvigor.path,
        "ARKDECK_DEVECO_SDK_HOME": project.appending(path: "missing-sdk").path,
      ])
    defer { if process.isRunning { process.terminate() } }
    let operations = try listOperations(
      socketPath: shortState.appending(path: "agentd.sock").path)
    let build = try XCTUnwrap(operations["workspace.build-openharmony@1"])

    XCTAssertEqual(build.availability, "unavailable")
    XCTAssertTrue(
      build.reasons.contains { $0.contains("DevEco OpenHarmony SDK is absent") },
      "missing SDK must be a startup availability blocker: \(build.reasons)")
  }

  /// One real daemon, three sequential host-only jobs. The source is a test
  /// fixture, not hardware evidence; the analyzer subprocess and publication
  /// path are the production ones. No device transport is configured.
  func testHilogAnalyzerRunsMultipleJobsInOneDaemonSession() async throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path))
    let shortState = URL(filePath: "/private/tmp/arkdeck-hilog-\(UUID().uuidString.prefix(12))")
    defer { try? FileManager.default.removeItem(at: shortState) }
    let artifactStore = try RuntimeArtifactStore(
      rootURL: shortState.appending(path: "artifacts", directoryHint: .isDirectory),
      nowUTC: { ISO8601Timestamps.string(from: Date()) })
    let raw = Data(
      "08-29 01:02:03.004 123 124 I C01234/Test: private-fixture\n08-29 01:02:03.005 123 124 E C01234/Test: private-fixture\n"
        .utf8)
    let source = try await artifactStore.publish(
      RuntimeArtifactPublicationRequest(
        jobID: "JOB-HILOG-FIXTURE", sessionID: "session-hilog-fixture",
        stepID: "capture-hilog", name: "hilog.txt", mediaType: "text/plain",
        privacy: .sensitive, retentionClass: .pinnedUntilVerified,
        sourceOperation: "capture.diagnostics@1", providerID: "hdc",
        bindingSnapshot: ArtifactBindingSnapshot(
          targetID: "TGT-HILOG-FIXTURE", bindingRevision: 7,
          stableIdentitySHA256: String(repeating: "c", count: 64)), contents: raw))
    let lease = try await artifactStore.leaseReference(
      jobID: source.jobID, artifactID: source.artifactID)
    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState,
      extraEnvironment: ["ARKDECK_ANALYZER_PATH": binary.path])
    defer { if process.isRunning { process.terminate() } }
    let pid = process.processIdentifier
    let socket = shortState.appending(path: "agentd.sock").path
    let client = AgentClient(socketPath: socket)
    let operations = try listOperations(socketPath: socket)
    let availability = try XCTUnwrap(operations[AnalyzerProvider.hilogSummary])
    XCTAssertEqual(availability.availability, "available", "\(availability.reasons)")

    var firstResult: Data?
    var jobIDs = Set<String>()
    for round in 1...3 {
      let request = try RuntimeOperationRequest(
        requestID: "req-hilog-round-\(round)", idempotencyKey: "idem-hilog-round-\(round)",
        target: DurableTargetReference(targetID: "TGT-HILOG-FIXTURE", expectedBindingRevision: nil),
        operation: RuntimeOperationReference(id: "analyzer.summarize-hilog", version: 1),
        inputs: ["sourceArtifactRef": .string(lease)])
      let requestJSON = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
      guard
        case .object(let accepted) = try client.request(
          method: "job.submit", params: ["requestJson": .string(requestJSON)]),
        case .string(let jobID)? = accepted["jobId"]
      else { return XCTFail("round \(round) did not submit") }
      XCTAssertTrue(jobIDs.insert(jobID).inserted)
      guard
        case .object(let finished) = try client.request(
          method: "job.run", params: ["jobId": .string(jobID)])
      else { return XCTFail("round \(round) did not return status") }
      XCTAssertEqual(finished["state"], .string("succeeded"), "\(finished)")
      XCTAssertEqual(finished["actualEffect"], .string("hostOnly"))
      guard case .object(let page) = try client.request(
        method: "artifact.list", params: ["owner": .object(["kind": .string("job"), "id": .string(jobID)])]),
        case .array(let listed)? = page["items"]
      else { return XCTFail("artifact.list must return its wire array") }
      let entries = listed.compactMap { entry -> [String: JSONValue]? in
        guard case .object(let fields) = entry else { return nil }
        return fields
      }
      let derived = try XCTUnwrap(entries.first { $0["name"] == .string("hilog-summary.json") })
      guard case .string(let artifactID)? = derived["artifactId"] else {
        return XCTFail("published wire Artifact must expose artifactId")
      }
      XCTAssertEqual(derived["privacy"], .string("standard"))
      guard case .object(let binding)? = derived["binding"] else { return XCTFail("missing binding") }
      XCTAssertEqual(binding["bindingRevision"], .null)
      guard case .object(let read) = try client.request(
        method: "artifact.read", params: ["owner": .object(["kind": .string("job"), "id": .string(jobID)]), "artifactId": .string(artifactID)]),
        case .string(let base64)? = read["base64"], let output = Data(base64Encoded: base64)
      else { return XCTFail("published summary must be readable without sensitive opt-in") }
      XCTAssertEqual(read["eof"], .bool(true))
      XCTAssertEqual(derived["artifactDigest"], .string(AnalyzerProvider.sha256(output)))
      let result = try JSONDecoder().decode(HilogSummaryDerivedArtifact.self, from: output)
      XCTAssertEqual(result.sourceArtifactID, source.artifactID)
      XCTAssertEqual(result.result.sourceSHA256, source.sha256)
      XCTAssertEqual(result.result.sourceByteCount, raw.count)
      XCTAssertEqual(result.result.levelCounts["I"], 1)
      XCTAssertEqual(result.result.levelCounts["E"], 1)
      XCTAssertEqual(result.result.headerCoverage, .complete)
      XCTAssertEqual(
        result.analyzerOutputSHA256, AnalyzerProvider.sha256(try result.result.canonicalData()))
      XCTAssertFalse(String(decoding: output, as: UTF8.self).contains("private-fixture"))
      if let firstResult { XCTAssertEqual(output, firstResult) } else { firstResult = output }
      XCTAssertTrue(process.isRunning)
      XCTAssertEqual(process.processIdentifier, pid)
      guard case .object(let health) = try client.request(method: "health") else {
        return XCTFail("daemon must remain responsive between rounds")
      }
      XCTAssertEqual(health["status"], .string("ok"))
      print("HILOG_CONTINUITY round=\(round) daemonPID=\(pid) launchedDaemons=1")
    }
    let unchanged = try await artifactStore.read(
      jobID: source.jobID, artifactID: source.artifactID, allowSensitive: true)
    XCTAssertEqual(unchanged, raw)
  }

  func testHilogAnalyzerDoesNotAdvertiseAnArbitraryConfiguredExecutable() throws {
    let binary = productsDirectory.appending(path: "arkdeck-agentd")
    XCTAssertTrue(FileManager.default.isExecutableFile(atPath: binary.path))
    let shortState = URL(filePath: "/private/tmp/arkdeck-hilog-pin-\(UUID().uuidString.prefix(12))")
    defer { try? FileManager.default.removeItem(at: shortState) }
    let process = try launchProductionDaemon(
      binary: binary, stateDirectory: shortState,
      extraEnvironment: ["ARKDECK_ANALYZER_PATH": "/bin/cat"])
    defer { if process.isRunning { process.terminate() } }
    let operations = try listOperations(socketPath: shortState.appending(path: "agentd.sock").path)
    let availability = try XCTUnwrap(operations[AnalyzerProvider.hilogSummary])
    XCTAssertEqual(availability.availability, "unavailable")
    XCTAssertTrue(
      availability.reasons.contains(HilogSummaryDerivedAnalyzer.incompatibleExecutableReason))
    XCTAssertTrue(
      availability.reasonCodes.contains(
        RuntimeAvailabilityReasonCode.providerToolUnavailable.rawValue))
  }
}
