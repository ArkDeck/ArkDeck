import ArkDeckCore
import CryptoKit
import Darwin
import Foundation

/// `PORT-PROCESS-001` macOS implementation.
///
/// The request intentionally has an executable URL and an argument array rather
/// than a command string. This module never invokes a host shell.
package enum ArkDeckProcessModule {
  public static let identifier = "ArkDeckProcess"
}

public enum ProcessStream: String, Sendable, Equatable, Hashable {
  case stdout
  case stderr
}

public struct ProcessOutputChunk: Sendable, Equatable {
  public let stream: ProcessStream
  public let bytes: Data

  public init(stream: ProcessStream, bytes: Data) {
    self.stream = stream
    self.bytes = bytes
  }
}

/// The in-memory portion of one stream. `totalByteCount` always includes data
/// forwarded to `onOutput`, even when `data` is intentionally truncated.
///
/// `wasTruncated == false` is the only claim that this capture is the whole
/// output the child produced, so it is set whenever any byte may be missing:
/// output dropped at the capture limit, a drain that ended without reaching
/// end-of-stream, or a child the executor cut short. Callers rely on the
/// negative form as completeness evidence (POL-SAFETY-001), so an abandoned
/// stream must never report as untruncated.
public struct ProcessStreamCapture: Sendable, Equatable {
  public let data: Data
  public let totalByteCount: Int64
  public let wasTruncated: Bool

  public init(data: Data, totalByteCount: Int64, wasTruncated: Bool) {
    self.data = data
    self.totalByteCount = totalByteCount
    self.wasTruncated = wasTruncated
  }
}

public enum ProcessTermination: Sendable, Equatable {
  case exited(Int32)
  case signalled(Int32)
  case timedOut
  case cancelled
  case waitFailed(Int32)
  case unrecognizedWaitStatus(Int32)
}

/// The result of the executor's bounded attempt to terminate the dedicated
/// process group after timeout or cancellation.
///
/// An unconfirmed result is deliberately distinct from success: callers must
/// not infer descendant cleanup merely because the process-group leader exited.
public enum ProcessGroupTerminationResult: Sendable, Equatable {
  case notRequested
  case noSurvivingMembers(forcedKill: Bool)
  case unconfirmed(forcedKill: Bool)
}

public struct ProcessExecutionResult: Sendable, Equatable {
  public let termination: ProcessTermination
  public let processGroupTermination: ProcessGroupTerminationResult
  public let stdout: ProcessStreamCapture
  public let stderr: ProcessStreamCapture

  public init(
    termination: ProcessTermination,
    processGroupTermination: ProcessGroupTerminationResult = .notRequested,
    stdout: ProcessStreamCapture,
    stderr: ProcessStreamCapture
  ) {
    self.termination = termination
    self.processGroupTermination = processGroupTermination
    self.stdout = stdout
    self.stderr = stderr
  }
}

/// A common result vocabulary for Adapter-owned semantic evaluators. Process
/// exit status is intentionally not sufficient to construct one of these
/// values; the Adapter decides after consuming the raw byte streams.
package enum ProcessSemanticResult<Failure: Sendable & Equatable>: Sendable, Equatable {
  case success
  case failure(Failure)
  case unknownOutput
}

/// Streaming semantic classification supplied by a tool Adapter. Evaluators
/// receive every stdout/stderr byte before retained capture is truncated.
public protocol ProcessSemanticEvaluating: Sendable {
  associatedtype SemanticResult: Sendable

  mutating func consume(_ chunk: ProcessOutputChunk)
  mutating func finish(execution: ProcessExecutionResult) -> SemanticResult
}

public struct SemanticallyEvaluatedProcessResult<SemanticResult: Sendable>: Sendable {
  public let execution: ProcessExecutionResult
  package let semantic: SemanticResult

  public init(execution: ProcessExecutionResult, semantic: SemanticResult) {
    self.execution = execution
    self.semantic = semantic
  }
}

extension SemanticallyEvaluatedProcessResult: Equatable where SemanticResult: Equatable {}

package enum ProcessExecutableLaunchMode: Sendable, Equatable {
  /// Launch the already-open executable through its stable device/inode path.
  /// This is the narrowest default for ordinary standalone tools.
  case stableInodePath
  /// Launch through the authorized canonical path while initially suspended,
  /// prove that the child's first executable mapping is the verified
  /// device/inode, and only then allow it to execute. Signed bundle tools need
  /// their bundle-relative path preserved for platform runtime semantics.
  case verifiedCanonicalPath
}

public struct ProcessRequest: Sendable, Equatable {
  public let executable: URL
  /// Optional semantic `argv[0]` for a descriptor-bound multi-call binary.
  /// It never selects the executable: `executable` remains the identity-bound
  /// file handed to `posix_spawn`.
  public let argumentZero: String?
  public let arguments: [String]
  public let environment: [String: String]
  /// Child-only working directory applied by `posix_spawn` file actions.
  /// The parent process never changes its global current directory.
  public let workingDirectory: URL?
  public let timeout: TimeInterval?
  package let executableLaunchMode: ProcessExecutableLaunchMode

  /// `environment` is overlaid on the fail-closed base environment
  /// (`FoundationProcessExecutor.baseChildEnvironmentKeys` filtered from the
  /// parent). Everything else in the parent environment — including any
  /// credential the daemon itself was configured with — is never visible to
  /// the child; a caller that needs another variable passes it here
  /// explicitly. It never writes a user or system-wide environment value.
  public init(
    executable: URL,
    argumentZero: String? = nil,
    arguments: [String] = [],
    environment: [String: String] = [:],
    workingDirectory: URL? = nil,
    timeout: TimeInterval? = nil
  ) {
    self.executable = executable
    self.argumentZero = argumentZero
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.timeout = timeout
    executableLaunchMode = .stableInodePath
  }

  package init(
    executable: URL,
    argumentZero: String? = nil,
    arguments: [String] = [],
    environment: [String: String] = [:],
    workingDirectory: URL? = nil,
    timeout: TimeInterval? = nil,
    executableLaunchMode: ProcessExecutableLaunchMode
  ) {
    self.executable = executable
    self.argumentZero = argumentZero
    self.arguments = arguments
    self.environment = environment
    self.workingDirectory = workingDirectory
    self.timeout = timeout
    self.executableLaunchMode = executableLaunchMode
  }
}

/// Expected immutable executable identity supplied by a durable Job intent.
/// The Process port reopens and hashes the file itself; this value is not an
/// authorization merely because a caller constructed it.
public struct ProcessIdentityBoundRequest: Sendable, Equatable {
  public let process: ProcessRequest
  public let expectedSHA256: String

  public init(process: ProcessRequest, expectedSHA256: String) {
    self.process = process
    self.expectedSHA256 = expectedSHA256
  }
}

/// Identity of the descriptor that was actually handed to `posix_spawn`.
/// `authorizedPath` is diagnostic provenance; device/inode/hash identify the
/// opened executable object and never come from a caller-provided snapshot.
public struct ProcessExecutableIdentityReceipt: Sendable, Equatable, Codable {
  public let authorizedPath: String
  public let inodeLaunchPath: String
  public let device: UInt64
  public let inode: UInt64
  public let fileSize: Int64
  public let mode: UInt32
  public let sha256: String

  public init(
    authorizedPath: String,
    inodeLaunchPath: String,
    device: UInt64,
    inode: UInt64,
    fileSize: Int64,
    mode: UInt32,
    sha256: String
  ) {
    self.authorizedPath = authorizedPath
    self.inodeLaunchPath = inodeLaunchPath
    self.device = device
    self.inode = inode
    self.fileSize = fileSize
    self.mode = mode
    self.sha256 = sha256
  }
}

public struct ProcessIdentityBoundExecutionResult: Sendable, Equatable {
  public let execution: ProcessExecutionResult
  public let executableIdentity: ProcessExecutableIdentityReceipt

  public init(
    execution: ProcessExecutionResult,
    executableIdentity: ProcessExecutableIdentityReceipt
  ) {
    self.execution = execution
    self.executableIdentity = executableIdentity
  }
}

public struct SemanticallyEvaluatedIdentityBoundProcessResult<SemanticResult: Sendable>: Sendable {
  public let execution: ProcessExecutionResult
  package let semantic: SemanticResult
  public let executableIdentity: ProcessExecutableIdentityReceipt

  public init(
    execution: ProcessExecutionResult,
    semantic: SemanticResult,
    executableIdentity: ProcessExecutableIdentityReceipt
  ) {
    self.execution = execution
    self.semantic = semantic
    self.executableIdentity = executableIdentity
  }
}

extension SemanticallyEvaluatedIdentityBoundProcessResult: Equatable
where SemanticResult: Equatable {}

/// One-shot state gate shared with the package-owned Supervisor. Invalidation
/// and the `posix_spawn` syscall use the same lock, so a state change cannot
/// land between final gate validation and the kernel launch attempt.
public final class ProcessAtomicLaunchGate: @unchecked Sendable {
  private let lock = NSLock()
  private var invalidated = false
  private var consumed = false

  package init() {}

  package func invalidate() {
    lock.withLock { invalidated = true }
  }

  fileprivate func consume<T>(_ launch: () throws -> T) throws -> T {
    try lock.withLock {
      guard !invalidated, !consumed else {
        throw ProcessExecutionError.launchAuthorizationInvalidated
      }
      consumed = true
      return try launch()
    }
  }
}

/// Package-owned, one-shot authorization retaining the exact verified
/// executable descriptors between durable receipt persistence and spawn.
/// Callers can inspect the receipt but cannot construct or reuse the token.
public final class ProcessPreparedIdentityBoundLaunch: @unchecked Sendable {
  package let request: ProcessIdentityBoundRequest
  package let executableIdentity: ProcessExecutableIdentityReceipt
  package let executable: VerifiedExecutableDescriptor
  private let lock = NSLock()
  private var consumed = false

  fileprivate init(
    request: ProcessIdentityBoundRequest,
    executable: VerifiedExecutableDescriptor
  ) {
    self.request = request
    self.executableIdentity = executable.receipt
    self.executable = executable
  }

  package func consume() throws {
    try lock.withLock {
      guard !consumed else {
        throw ProcessExecutionError.launchAuthorizationInvalidated
      }
      consumed = true
    }
  }

  package func close() {
    executable.close()
  }

  deinit { executable.close() }
}

public enum ProcessIdentityBoundLaunchFault: Sendable {
  case none
  case closeDescriptorBeforeSpawn
}

public enum ProcessExecutionError: Error, Equatable, LocalizedError {
  case executableMustBeAbsolute(String)
  case invalidExecutableContainsNUL
  case invalidArgumentContainsNUL
  case invalidEnvironmentKey(String)
  case invalidEnvironmentValue(String)
  case workingDirectoryUnavailable(String)
  case invalidTimeout(TimeInterval)
  case invalidExpectedSHA256
  case executableOpenFailed(String, Int32)
  case executableMustNotBeSymlink
  case executableMustBeRegularFile
  case executableMustBeExecutable
  case executableIdentityChanged
  case executableInodePathUnavailable
  case executableHashMismatch(expected: String, actual: String)
  case executableDescriptorInvalid
  case executableMappedIdentityMismatch
  case executableIsToolShim
  case launchAuthorizationInvalidated
  case launchFailed(String)

  public var errorDescription: String? {
    switch self {
    case .executableMustBeAbsolute(let path):
      "Process executable must be an absolute file URL: \(path)"
    case .invalidExecutableContainsNUL:
      "Process executable must not contain NUL bytes"
    case .invalidArgumentContainsNUL:
      "Process arguments must not contain NUL bytes"
    case .invalidEnvironmentKey(let key):
      "Process environment key is invalid: \(key)"
    case .invalidEnvironmentValue(let key):
      "Process environment value contains a NUL byte for key: \(key)"
    case .workingDirectoryUnavailable(let path):
      "Process working directory must be an existing canonical absolute directory: \(path)"
    case .invalidTimeout(let timeout):
      "Process timeout must be finite and positive: \(timeout)"
    case .invalidExpectedSHA256:
      "Expected executable SHA-256 must be 64 lowercase hexadecimal characters"
    case .executableOpenFailed(let path, let code):
      "Process executable could not be opened without following links: \(path) (errno \(code))"
    case .executableMustNotBeSymlink:
      "Process executable must not be a symbolic link"
    case .executableMustBeRegularFile:
      "Process executable descriptor must identify a regular file"
    case .executableMustBeExecutable:
      "Process executable does not have an executable mode"
    case .executableIdentityChanged:
      "Process executable path or descriptor identity changed before spawn"
    case .executableInodePathUnavailable:
      "Process executable cannot be addressed by a stable device/inode path on this volume"
    case .executableHashMismatch(let expected, let actual):
      "Process executable hash mismatch: expected \(expected), observed \(actual)"
    case .executableDescriptorInvalid:
      "Process executable descriptor became invalid before spawn"
    case .executableMappedIdentityMismatch:
      "Suspended process executable mapping did not match the authorized descriptor identity"
    case .executableIsToolShim:
      "Process executable is an xcode-select tool shim; pin the tool xcrun resolves for it"
    case .launchAuthorizationInvalidated:
      "Process launch authorization was invalidated or already consumed"
    case .launchFailed(let message):
      "Process could not start: \(message)"
    }
  }
}

public typealias ProcessOutputHandler = @Sendable (ProcessOutputChunk) -> Void

/// A `posix_spawn` adapter with a dedicated process group, separate streamed
/// stdout/stderr, and bounded in-memory captures. `onOutput` receives every
/// chunk so a future Artifact writer can persist raw output without making
/// memory grow with the output size. Timeout and cancellation signal only the
/// spawned process group, which also prevents a descendant from surviving the
/// parent process.
public final class FoundationProcessExecutor: @unchecked Sendable {
  /// The only parent-environment keys a child process ever inherits. The
  /// parent (arkdeck-agentd) carries credentials such as its model API key;
  /// spawning must not republish them to every tool child. A caller that
  /// needs any variable beyond this base names it in
  /// `ProcessRequest.environment` explicitly.
  public static let baseChildEnvironmentKeys: Set<String> = [
    "PATH", "HOME", "TMPDIR", "LANG",
  ]

  static func baseChildEnvironment(
    parent: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    parent.filter { baseChildEnvironmentKeys.contains($0.key) }
  }

  private let identityBoundPreSpawnHook: @Sendable (ProcessExecutableIdentityReceipt) throws -> Void
  private let identityBoundFinalLaunchHook:
    @Sendable (ProcessExecutableIdentityReceipt) async throws -> Void
  private let launchObserver: @Sendable (pid_t) -> Void
  private let identityBoundLaunchFault: ProcessIdentityBoundLaunchFault
  /// The unique identity-bound successful-spawn observation point. It fires
  /// exactly once per successful identity-bound `posix_spawn`, after the
  /// kernel launch succeeded and before any output is collected. The public
  /// initializer installs a no-op: external callers cannot observe or supply
  /// this hook, and it carries no authorization of any kind.
  private let identityBoundSpawnObserver:
    @Sendable (ProcessExecutableIdentityReceipt, ProcessRequest, pid_t) -> Void

  public init() {
    identityBoundPreSpawnHook = { _ in }
    identityBoundFinalLaunchHook = { _ in }
    launchObserver = { _ in }
    identityBoundLaunchFault = .none
    identityBoundSpawnObserver = { _, _, _ in }
  }

  public init(
    identityBoundPreSpawnHook:
      @escaping @Sendable (ProcessExecutableIdentityReceipt) throws
      -> Void,
    identityBoundFinalLaunchHook:
      @escaping @Sendable (ProcessExecutableIdentityReceipt) async throws -> Void = { _ in },
    launchObserver: @escaping @Sendable (pid_t) -> Void,
    identityBoundLaunchFault: ProcessIdentityBoundLaunchFault = .none,
    identityBoundSpawnObserver:
      @escaping @Sendable (ProcessExecutableIdentityReceipt, ProcessRequest, pid_t) -> Void =
      { _, _, _ in }
  ) {
    self.identityBoundPreSpawnHook = identityBoundPreSpawnHook
    self.identityBoundFinalLaunchHook = identityBoundFinalLaunchHook
    self.launchObserver = launchObserver
    self.identityBoundLaunchFault = identityBoundLaunchFault
    self.identityBoundSpawnObserver = identityBoundSpawnObserver
  }

  /// In-public entry point for exercising the execution core (argv
  /// isolation, stream capture, process-group control) without identity
  /// binding. Production callers spawn exclusively through
  /// `executeIdentityBound`; this must never become public again.
  public func execute(
    _ request: ProcessRequest,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> ProcessExecutionResult {
    try validate(request)

    let control = ProcessControl()
    return try await withTaskCancellationHandler(
      operation: {
        guard !Task.isCancelled else { return .empty(termination: .cancelled) }
        return try await start(
          request,
          captureLimit: max(0, captureLimit),
          control: control,
          onOutput: onOutput
        )
      },
      onCancel: {
        control.stop(reason: .cancelled)
      })
  }

  /// Runs a process while allowing an Adapter to classify the complete raw
  /// byte stream. The semantic result remains independent from the process
  /// termination status, including the exit-zero case. In-public only, as
  /// with the non-evaluating overload above.
  public func execute<Evaluator: ProcessSemanticEvaluating>(
    _ request: ProcessRequest,
    evaluating evaluator: Evaluator,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> SemanticallyEvaluatedProcessResult<Evaluator.SemanticResult> {
    let evaluation = SemanticEvaluationBox(evaluator)
    let execution = try await execute(request, captureLimit: captureLimit) { chunk in
      evaluation.consume(chunk)
      onOutput(chunk)
    }
    return SemanticallyEvaluatedProcessResult(
      execution: execution,
      semantic: evaluation.finish(execution: execution)
    )
  }

  /// Opens without following symlinks, validates the descriptor identity and
  /// hash, rechecks the pathname, then executes Darwin's stable
  /// `/.vol/<device>/<inode>` name while retaining the same descriptor through
  /// the `posix_spawn` syscall.
  public func executeIdentityBound(
    _ request: ProcessIdentityBoundRequest,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> ProcessIdentityBoundExecutionResult {
    try await executeIdentityBoundImpl(
      request, gate: nil, captureLimit: captureLimit, onOutput: onOutput)
  }

  public func executeIdentityBound(
    _ request: ProcessIdentityBoundRequest,
    gate: ProcessAtomicLaunchGate,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> ProcessIdentityBoundExecutionResult {
    try await executeIdentityBoundImpl(
      request, gate: gate, captureLimit: captureLimit, onOutput: onOutput)
  }

  public func executeIdentityBound(
    _ request: ProcessIdentityBoundRequest,
    verifiedResources: [VerifiedRegularFileDescriptor],
    verifiedNamespace: VerifiedDirectoryDescriptor? = nil,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> ProcessIdentityBoundExecutionResult {
    let prepared = try prepareIdentityBoundLaunch(request)
    return try await executePreparedIdentityBoundLaunchImpl(
      prepared, gate: nil, captureLimit: captureLimit,
      verifiedResources: verifiedResources,
      verifiedNamespace: verifiedNamespace, onOutput: onOutput)
  }

  public func executeIdentityBound<Evaluator: ProcessSemanticEvaluating>(
    _ request: ProcessIdentityBoundRequest,
    evaluating evaluator: Evaluator,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> SemanticallyEvaluatedIdentityBoundProcessResult<Evaluator.SemanticResult> {
    let evaluation = SemanticEvaluationBox(evaluator)
    let result = try await executeIdentityBound(request, captureLimit: captureLimit) { chunk in
      evaluation.consume(chunk)
      onOutput(chunk)
    }
    return SemanticallyEvaluatedIdentityBoundProcessResult(
      execution: result.execution,
      semantic: evaluation.finish(execution: result.execution),
      executableIdentity: result.executableIdentity)
  }

  public func executeIdentityBound<Evaluator: ProcessSemanticEvaluating>(
    _ request: ProcessIdentityBoundRequest,
    gate: ProcessAtomicLaunchGate,
    evaluating evaluator: Evaluator,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> SemanticallyEvaluatedIdentityBoundProcessResult<Evaluator.SemanticResult> {
    let evaluation = SemanticEvaluationBox(evaluator)
    let result = try await executeIdentityBound(
      request, gate: gate, captureLimit: captureLimit
    ) { chunk in
      evaluation.consume(chunk)
      onOutput(chunk)
    }
    return SemanticallyEvaluatedIdentityBoundProcessResult(
      execution: result.execution,
      semantic: evaluation.finish(execution: result.execution),
      executableIdentity: result.executableIdentity)
  }

  public func prepareIdentityBoundLaunch(
    _ request: ProcessIdentityBoundRequest
  ) throws -> ProcessPreparedIdentityBoundLaunch {
    try validate(request.process)
    guard Self.isValidSHA256(request.expectedSHA256) else {
      throw ProcessExecutionError.invalidExpectedSHA256
    }
    let executable = try VerifiedExecutableDescriptor.open(
      path: request.process.executable, expectedSHA256: request.expectedSHA256)
    do {
      try identityBoundPreSpawnHook(executable.receipt)
      if identityBoundLaunchFault == .closeDescriptorBeforeSpawn {
        executable.close()
      }
      try executable.revalidate(path: request.process.executable)
      return ProcessPreparedIdentityBoundLaunch(request: request, executable: executable)
    } catch {
      executable.close()
      throw error
    }
  }

  public func executePreparedIdentityBoundLaunch<Evaluator: ProcessSemanticEvaluating>(
    _ prepared: ProcessPreparedIdentityBoundLaunch,
    evaluating evaluator: Evaluator,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> SemanticallyEvaluatedIdentityBoundProcessResult<Evaluator.SemanticResult> {
    let evaluation = SemanticEvaluationBox(evaluator)
    let result = try await executePreparedIdentityBoundLaunchImpl(
      prepared, gate: nil, captureLimit: captureLimit
    ) { chunk in
      evaluation.consume(chunk)
      onOutput(chunk)
    }
    return SemanticallyEvaluatedIdentityBoundProcessResult(
      execution: result.execution,
      semantic: evaluation.finish(execution: result.execution),
      executableIdentity: result.executableIdentity)
  }

  public func executePreparedIdentityBoundLaunch<Evaluator: ProcessSemanticEvaluating>(
    _ prepared: ProcessPreparedIdentityBoundLaunch,
    gate: ProcessAtomicLaunchGate,
    evaluating evaluator: Evaluator,
    captureLimit: Int = 64 * 1024,
    onOutput: @escaping ProcessOutputHandler = { _ in }
  ) async throws -> SemanticallyEvaluatedIdentityBoundProcessResult<Evaluator.SemanticResult> {
    let evaluation = SemanticEvaluationBox(evaluator)
    let result = try await executePreparedIdentityBoundLaunchImpl(
      prepared, gate: gate, captureLimit: captureLimit
    ) { chunk in
      evaluation.consume(chunk)
      onOutput(chunk)
    }
    return SemanticallyEvaluatedIdentityBoundProcessResult(
      execution: result.execution,
      semantic: evaluation.finish(execution: result.execution),
      executableIdentity: result.executableIdentity)
  }

  private func executeIdentityBoundImpl(
    _ request: ProcessIdentityBoundRequest,
    gate: ProcessAtomicLaunchGate?,
    captureLimit: Int,
    onOutput: @escaping ProcessOutputHandler
  ) async throws -> ProcessIdentityBoundExecutionResult {
    let prepared = try prepareIdentityBoundLaunch(request)
    return try await executePreparedIdentityBoundLaunchImpl(
      prepared, gate: gate, captureLimit: captureLimit, onOutput: onOutput)
  }

  private func executePreparedIdentityBoundLaunchImpl(
    _ prepared: ProcessPreparedIdentityBoundLaunch,
    gate: ProcessAtomicLaunchGate?,
    captureLimit: Int,
    verifiedResources: [VerifiedRegularFileDescriptor] = [],
    verifiedNamespace: VerifiedDirectoryDescriptor? = nil,
    onOutput: @escaping ProcessOutputHandler
  ) async throws -> ProcessIdentityBoundExecutionResult {
    let control = ProcessControl()
    return try await withTaskCancellationHandler(
      operation: {
        guard !Task.isCancelled else {
          throw ProcessExecutionError.launchAuthorizationInvalidated
        }
        return try await startPreparedIdentityBound(
          prepared,
          gate: gate,
          captureLimit: max(0, captureLimit),
          control: control,
          verifiedResources: verifiedResources,
          verifiedNamespace: verifiedNamespace,
          onOutput: onOutput)
      },
      onCancel: {
        control.stop(reason: .cancelled)
      })
  }

  private func validate(_ request: ProcessRequest) throws {
    guard request.executable.isFileURL, request.executable.path.hasPrefix("/") else {
      throw ProcessExecutionError.executableMustBeAbsolute(request.executable.path)
    }
    guard !request.executable.path.contains("\0"),
      !request.executable.absoluteString.localizedCaseInsensitiveContains("%00")
    else {
      throw ProcessExecutionError.invalidExecutableContainsNUL
    }
    guard request.timeout.map({ $0.isFinite && $0 > 0 }) ?? true else {
      throw ProcessExecutionError.invalidTimeout(request.timeout ?? 0)
    }
    guard request.argumentZero.map({ !$0.isEmpty && !$0.contains("\0") }) ?? true,
      !request.arguments.contains(where: { $0.contains("\0") })
    else {
      throw ProcessExecutionError.invalidArgumentContainsNUL
    }
    for (key, value) in request.environment {
      guard !key.isEmpty, !key.contains("="), !key.contains("\0") else {
        throw ProcessExecutionError.invalidEnvironmentKey(key)
      }
      guard !value.contains("\0") else {
        throw ProcessExecutionError.invalidEnvironmentValue(key)
      }
    }
    if let directory = request.workingDirectory {
      let path = directory.path
      var isDirectory: ObjCBool = false
      guard directory.isFileURL, path.hasPrefix("/"), !path.contains("\0"),
        directory.resolvingSymlinksInPath().standardizedFileURL.path == path,
        unsafe FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
        isDirectory.boolValue
      else {
        throw ProcessExecutionError.workingDirectoryUnavailable(path)
      }
    }
  }

  private static func isValidSHA256(_ value: String) -> Bool {
    value.count == 64
      && value.utf8.allSatisfy {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains($0)
          || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0)
      }
  }

  private func start(
    _ request: ProcessRequest,
    captureLimit: Int,
    control: ProcessControl,
    onOutput: @escaping ProcessOutputHandler
  ) async throws -> ProcessExecutionResult {
    guard !control.hasStopRequest else {
      return .empty(termination: control.termination ?? .cancelled)
    }

    let spawned = try spawn(request)
    return await collectExecution(
      of: spawned,
      request: request,
      captureLimit: captureLimit,
      control: control,
      onOutput: onOutput)
  }

  private func startPreparedIdentityBound(
    _ prepared: ProcessPreparedIdentityBoundLaunch,
    gate: ProcessAtomicLaunchGate?,
    captureLimit: Int,
    control: ProcessControl,
    verifiedResources: [VerifiedRegularFileDescriptor],
    verifiedNamespace: VerifiedDirectoryDescriptor?,
    onOutput: @escaping ProcessOutputHandler
  ) async throws -> ProcessIdentityBoundExecutionResult {
    guard !control.hasStopRequest else {
      throw ProcessExecutionError.launchAuthorizationInvalidated
    }
    try prepared.consume()
    defer { prepared.close() }
    let executable = prepared.executable
    try verifiedNamespace?.revalidate()
    try executable.revalidate(path: prepared.request.process.executable)
    try await identityBoundFinalLaunchHook(executable.receipt)
    guard !control.hasStopRequest else {
      throw ProcessExecutionError.launchAuthorizationInvalidated
    }

    let preservesCanonicalPath =
      prepared.request.process.executableLaunchMode == .verifiedCanonicalPath
    let launch = {
      try verifiedNamespace?.revalidate()
      try executable.revalidate(path: prepared.request.process.executable)
      for resource in verifiedResources { try resource.revalidate() }
      guard !control.hasStopRequest else {
        throw ProcessExecutionError.launchAuthorizationInvalidated
      }
      return try self.spawn(
        prepared.request.process,
        executablePath:
          preservesCanonicalPath
          ? prepared.request.process.executable.path : executable.inodeLaunchPath,
        startSuspended: preservesCanonicalPath)
    }
    let spawned = try gate.map { try $0.consume(launch) } ?? launch()
    identityBoundSpawnObserver(
      executable.receipt, prepared.request.process, spawned.processIdentifier)
    if preservesCanonicalPath {
      do {
        try verifiedNamespace?.revalidate()
        try executable.revalidate(path: prepared.request.process.executable)
        for resource in verifiedResources { try resource.revalidate() }
        guard !control.hasStopRequest else {
          throw ProcessExecutionError.launchAuthorizationInvalidated
        }
        try verifySuspendedExecutableMapping(
          processIdentifier: spawned.processIdentifier,
          receipt: executable.receipt)
        guard Darwin.kill(spawned.processIdentifier, SIGCONT) == 0 else {
          throw ProcessExecutionError.launchFailed("could not resume verified process")
        }
      } catch {
        terminateSuspendedProcess(spawned)
        throw error
      }
    }
    let execution = await collectExecution(
      of: spawned,
      request: prepared.request.process,
      captureLimit: captureLimit,
      control: control,
      onOutput: onOutput)
    return ProcessIdentityBoundExecutionResult(
      execution: execution, executableIdentity: executable.receipt)
  }

  private func collectExecution(
    of spawned: SpawnedProcess,
    request: ProcessRequest,
    captureLimit: Int,
    control: ProcessControl,
    onOutput: @escaping ProcessOutputHandler
  ) async -> ProcessExecutionResult {
    let capture = OutputCapture(limit: captureLimit, onOutput: onOutput)
    let drain = PipeDrain()
    control.attach(drain: drain)
    installReader(for: spawned.stdout, stream: .stdout, capture: capture, drain: drain)
    installReader(for: spawned.stderr, stream: .stderr, capture: capture, drain: drain)
    control.attach(processIdentifier: spawned.processIdentifier)
    let timeoutTask = makeTimeoutTask(for: request.timeout, control: control)
    defer { timeoutTask?.cancel() }

    let waitResult = await waitForExit(of: spawned.processIdentifier)
    if control.markLeaderReapedIfGroupEmpty(processIdentifier: spawned.processIdentifier) {
      timeoutTask?.cancel()
    }
    await drain.waitUntilFinished()
    control.markReaped()
    timeoutTask?.cancel()
    let groupTermination = await control.waitForProcessGroupTermination()
    if control.termination != nil {
      capture.recordExecutionCutShort()
    }
    return ProcessExecutionResult(
      termination: control.termination ?? termination(from: waitResult),
      processGroupTermination: groupTermination,
      stdout: capture.capture(for: .stdout),
      stderr: capture.capture(for: .stderr)
    )
  }

  private func spawn(
    _ request: ProcessRequest,
    executablePath: String? = nil,
    startSuspended: Bool = false
  ) throws -> SpawnedProcess {
    var arguments = try unsafe makeCStringVector(
      [request.argumentZero ?? request.executable.path] + request.arguments)
    defer { unsafe freeCStringVector(arguments) }
    var environment = try unsafe makeCStringVector(
      Self.baseChildEnvironment()
        .merging(request.environment) { _, requested in requested }
        .sorted(by: { $0.key < $1.key })
        .map { "\($0.key)=\($0.value)" }
    )
    defer { unsafe freeCStringVector(environment) }

    var stdoutDescriptors: [Int32] = [-1, -1]
    var stderrDescriptors: [Int32] = [-1, -1]
    defer { closeAll(stdoutDescriptors + stderrDescriptors) }
    guard unsafe Darwin.pipe(&stdoutDescriptors) == 0 else {
      throw ProcessExecutionError.launchFailed(
        "could not allocate output pipes: \(unsafe String(cString: strerror(errno)))")
    }
    guard unsafe Darwin.pipe(&stderrDescriptors) == 0 else {
      throw ProcessExecutionError.launchFailed(
        "could not allocate output pipes: \(unsafe String(cString: strerror(errno)))")
    }
    for fd in stdoutDescriptors + stderrDescriptors {
      _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)
    }

    var fileActions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    var initializedFileActions = false
    var initializedAttributes = false
    defer {
      if initializedFileActions {
        unsafe posix_spawn_file_actions_destroy(&fileActions)
      }
      if initializedAttributes {
        unsafe posix_spawnattr_destroy(&attributes)
      }
    }

    guard unsafe posix_spawn_file_actions_init(&fileActions) == 0 else {
      throw ProcessExecutionError.launchFailed("could not initialize posix_spawn file actions")
    }
    initializedFileActions = true
    if let directory = request.workingDirectory {
      let result = unsafe directory.path.withCString {
        unsafe posix_spawn_file_actions_addchdir(&fileActions, $0)
      }
      guard result == 0 else {
        throw ProcessExecutionError.launchFailed(
          "could not bind working directory: \(unsafe String(cString: strerror(result)))")
      }
    }
    guard unsafe posix_spawn_file_actions_adddup2(
      &fileActions, stdoutDescriptors[1], STDOUT_FILENO) == 0,
      unsafe posix_spawn_file_actions_adddup2(
        &fileActions, stderrDescriptors[1], STDERR_FILENO) == 0,
      unsafe posix_spawn_file_actions_addclose(&fileActions, stdoutDescriptors[0]) == 0,
      unsafe posix_spawn_file_actions_addclose(&fileActions, stderrDescriptors[0]) == 0,
      unsafe posix_spawn_file_actions_addclose(&fileActions, stdoutDescriptors[1]) == 0,
      unsafe posix_spawn_file_actions_addclose(&fileActions, stderrDescriptors[1]) == 0
    else {
      throw ProcessExecutionError.launchFailed("could not configure posix_spawn")
    }
    guard unsafe posix_spawnattr_init(&attributes) == 0 else {
      throw ProcessExecutionError.launchFailed("could not initialize posix_spawn attributes")
    }
    initializedAttributes = true
    var spawnFlags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
    if startSuspended {
      spawnFlags |= Int16(POSIX_SPAWN_START_SUSPENDED)
    }
    guard unsafe posix_spawnattr_setflags(&attributes, spawnFlags) == 0,
      unsafe posix_spawnattr_setpgroup(&attributes, 0) == 0
    else {
      throw ProcessExecutionError.launchFailed("could not configure posix_spawn process group")
    }

    var processIdentifier: pid_t = 0
    let spawnResult = unsafe arguments.withUnsafeMutableBufferPointer { argumentBuffer in
      unsafe environment.withUnsafeMutableBufferPointer { environmentBuffer in
        unsafe (executablePath ?? request.executable.path).withCString { executablePath in
          unsafe posix_spawn(
            &processIdentifier,
            executablePath,
            &fileActions,
            &attributes,
            argumentBuffer.baseAddress,
            environmentBuffer.baseAddress
          )
        }
      }
    }
    Darwin.close(stdoutDescriptors[1])
    stdoutDescriptors[1] = -1
    Darwin.close(stderrDescriptors[1])
    stderrDescriptors[1] = -1

    guard spawnResult == 0 else {
      throw unsafe ProcessExecutionError.launchFailed(String(cString: strerror(spawnResult)))
    }
    launchObserver(processIdentifier)
    let stdout = stdoutDescriptors[0]
    stdoutDescriptors[0] = -1
    let stderr = stderrDescriptors[0]
    stderrDescriptors[0] = -1
    return SpawnedProcess(
      processIdentifier: processIdentifier,
      stdout: stdout,
      stderr: stderr
    )
  }

  /// A START_SUSPENDED child has not executed user code. The first executable
  /// VM region therefore provides a kernel-backed identity handoff from the
  /// canonical bundle path to the descriptor verified before spawn.
  private func verifySuspendedExecutableMapping(
    processIdentifier: pid_t,
    receipt: ProcessExecutableIdentityReceipt
  ) throws {
    var information = proc_regionwithpathinfo()
    let expectedSize = Int32(MemoryLayout<proc_regionwithpathinfo>.size)
    let actualSize = unsafe proc_pidinfo(
      processIdentifier,
      PROC_PIDREGIONPATHINFO,
      0,
      &information,
      expectedSize)
    let mapped = information.prp_vip.vip_vi.vi_stat
    guard actualSize == expectedSize,
      information.prp_prinfo.pri_protection & UInt32(VM_PROT_EXECUTE) != 0,
      UInt64(mapped.vst_dev) == receipt.device,
      UInt64(mapped.vst_ino) == receipt.inode
    else {
      throw ProcessExecutionError.executableMappedIdentityMismatch
    }
  }

  private func terminateSuspendedProcess(_ spawned: SpawnedProcess) {
    Darwin.kill(-spawned.processIdentifier, SIGKILL)
    Darwin.kill(spawned.processIdentifier, SIGKILL)
    var status: Int32 = 0
    while unsafe Darwin.waitpid(spawned.processIdentifier, &status, 0) < 0, errno == EINTR {}
    Darwin.close(spawned.stdout)
    Darwin.close(spawned.stderr)
  }

  /// A stop request kills the child's process group, so the write end closes
  /// moments later. The reader keeps draining across that window instead of
  /// abandoning bytes the child already wrote, and this bound caps the wait
  /// when a surviving descendant holds the write end open instead.
  private static let stoppedDrainGrace: TimeInterval = 0.5

  private func installReader(
    for descriptor: Int32,
    stream: ProcessStream,
    capture: OutputCapture,
    drain: PipeDrain
  ) {
    drain.enter()
    let grace = Self.stoppedDrainGrace
    DispatchQueue.global(qos: .utility).async {
      defer {
        Darwin.close(descriptor)
        drain.leave()
      }
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      var pollDescriptor = pollfd(
        fd: descriptor,
        events: Int16(POLLIN | POLLHUP | POLLERR),
        revents: 0
      )
      // Armed on the first cancelled turn, never before it, so a cancelled
      // reader always takes at least one more turn: a writer blocked on a full
      // pipe leaves a buffer's worth of produced bytes behind, and returning
      // straight away would drop them from the accounting as well as the data.
      var drainDeadline: DispatchTime?
      while true {
        if drain.isCancelled {
          let deadline = drainDeadline ?? DispatchTime.now() + grace
          drainDeadline = deadline
          if DispatchTime.now() >= deadline {
            return
          }
        }
        pollDescriptor.revents = 0
        let pollResult = unsafe Darwin.poll(&pollDescriptor, 1, 25)
        if pollResult == -1 {
          if errno == EINTR {
            continue
          }
          return
        }
        if pollResult == 0 {
          continue
        }
        let byteCount = unsafe buffer.withUnsafeMutableBytes { bytes in
          unsafe Darwin.read(descriptor, bytes.baseAddress, bytes.count)
        }
        if byteCount > 0 {
          capture.accept(
            ProcessOutputChunk(
              stream: stream,
              bytes: Data(buffer.prefix(byteCount))
            )
          )
          continue
        }
        if byteCount == 0 {
          // The one exit that proves nothing is left unread. Every other exit
          // leaves the stream marked incomplete on purpose.
          capture.recordEndOfStream(for: stream)
          return
        }
        if byteCount == -1, errno == EINTR {
          continue
        }
        return
      }
    }
  }

  private func waitForExit(of processIdentifier: pid_t) async -> ProcessWaitResult {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .utility).async {
        var status: Int32 = 0
        while true {
          if unsafe Darwin.waitpid(processIdentifier, &status, 0) == processIdentifier {
            continuation.resume(returning: .status(status))
            return
          }
          if errno != EINTR {
            continuation.resume(returning: .failure(errno))
            return
          }
        }
      }
    }
  }

  private func termination(from waitResult: ProcessWaitResult) -> ProcessTermination {
    let status: Int32
    switch waitResult {
    case .status(let observedStatus):
      status = observedStatus
    case .failure(let code):
      return .waitFailed(code)
    }
    // Equivalent to the Darwin WIFEXITED/WEXITSTATUS and WTERMSIG macros,
    // which Swift cannot import because they are function-like macros.
    let terminationSignal = status & 0x7f
    if terminationSignal == 0 {
      return .exited((status >> 8) & 0xff)
    }
    if terminationSignal != 0x7f {
      return .signalled(terminationSignal)
    }
    return .unrecognizedWaitStatus(status)
  }

  private func makeTimeoutTask(for timeout: TimeInterval?, control: ProcessControl) -> Task<
    Void, Never
  >? {
    guard let timeout else { return nil }
    return Task {
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled else { return }
      control.stop(reason: .timedOut)
    }
  }
}

package final class VerifiedExecutableDescriptor {
  private(set) var fileDescriptor: Int32
  private var hashDescriptor: Int32
  let receipt: ProcessExecutableIdentityReceipt
  private let expectedSHA256: String
  private let openedDevice: dev_t
  private let openedInode: ino_t

  var inodeLaunchPath: String { receipt.inodeLaunchPath }

  private init(
    fileDescriptor: Int32,
    hashDescriptor: Int32,
    receipt: ProcessExecutableIdentityReceipt,
    expectedSHA256: String,
    openedDevice: dev_t,
    openedInode: ino_t
  ) {
    self.fileDescriptor = fileDescriptor
    self.hashDescriptor = hashDescriptor
    self.receipt = receipt
    self.expectedSHA256 = expectedSHA256
    self.openedDevice = openedDevice
    self.openedInode = openedInode
  }

  package static func open(path: URL, expectedSHA256: String) throws -> VerifiedExecutableDescriptor
  {
    var pathMetadata = stat()
    guard unsafe path.path.withCString({ unsafe lstat($0, &pathMetadata) }) == 0 else {
      throw ProcessExecutionError.executableOpenFailed(path.path, errno)
    }
    guard (pathMetadata.st_mode & mode_t(S_IFMT)) != mode_t(S_IFLNK) else {
      throw ProcessExecutionError.executableMustNotBeSymlink
    }

    let descriptor = unsafe Darwin.open(path.path, O_EXEC | O_NOFOLLOW)
    guard descriptor >= 0 else {
      if errno == ELOOP {
        throw ProcessExecutionError.executableMustNotBeSymlink
      }
      throw ProcessExecutionError.executableOpenFailed(path.path, errno)
    }
    let hashDescriptor = unsafe Darwin.open(path.path, O_RDONLY | O_NOFOLLOW)
    guard hashDescriptor >= 0 else {
      let openError = errno
      Darwin.close(descriptor)
      throw ProcessExecutionError.executableOpenFailed(path.path, openError)
    }
    do {
      guard fcntl(descriptor, F_SETFD, FD_CLOEXEC) == 0,
        fcntl(hashDescriptor, F_SETFD, FD_CLOEXEC) == 0
      else {
        throw ProcessExecutionError.executableDescriptorInvalid
      }
      var descriptorMetadata = stat()
      var hashDescriptorMetadata = stat()
      guard unsafe fstat(descriptor, &descriptorMetadata) == 0 else {
        throw ProcessExecutionError.executableDescriptorInvalid
      }
      guard unsafe fstat(hashDescriptor, &hashDescriptorMetadata) == 0,
        hashDescriptorMetadata.st_dev == descriptorMetadata.st_dev,
        hashDescriptorMetadata.st_ino == descriptorMetadata.st_ino
      else {
        throw ProcessExecutionError.executableIdentityChanged
      }
      guard (descriptorMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else {
        throw ProcessExecutionError.executableMustBeRegularFile
      }
      let executableBits = mode_t(S_IXUSR | S_IXGRP | S_IXOTH)
      guard descriptorMetadata.st_mode & executableBits != 0,
        unsafe path.path.withCString({ unsafe access($0, X_OK) }) == 0
      else {
        throw ProcessExecutionError.executableMustBeExecutable
      }
      guard pathMetadata.st_dev == descriptorMetadata.st_dev,
        pathMetadata.st_ino == descriptorMetadata.st_ino
      else {
        throw ProcessExecutionError.executableIdentityChanged
      }

      let sha256 = try hash(fileDescriptor: hashDescriptor)
      guard sha256 == expectedSHA256 else {
        throw ProcessExecutionError.executableHashMismatch(
          expected: expectedSHA256, actual: sha256)
      }
      // A shim runs whichever developer tool the kernel names it by, which a
      // launch from its inode leaves to chance; the tool it names is the one
      // to pin (`XcodeToolShim.resolve(tool:)`).
      guard !XcodeToolShim.isToolShim(fileDescriptor: hashDescriptor) else {
        throw ProcessExecutionError.executableIsToolShim
      }
      let device = UInt64(UInt32(bitPattern: descriptorMetadata.st_dev))
      let inode = UInt64(descriptorMetadata.st_ino)
      let inodeLaunchPath = "/.vol/\(device)/\(inode)"
      var inodePathMetadata = stat()
      guard unsafe inodeLaunchPath.withCString({ unsafe lstat($0, &inodePathMetadata) }) == 0,
        inodePathMetadata.st_dev == descriptorMetadata.st_dev,
        inodePathMetadata.st_ino == descriptorMetadata.st_ino,
        (inodePathMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
      else {
        throw ProcessExecutionError.executableInodePathUnavailable
      }
      let receipt = ProcessExecutableIdentityReceipt(
        authorizedPath: path.path,
        inodeLaunchPath: inodeLaunchPath,
        device: device,
        inode: inode,
        fileSize: descriptorMetadata.st_size,
        mode: UInt32(descriptorMetadata.st_mode),
        sha256: sha256)
      return VerifiedExecutableDescriptor(
        fileDescriptor: descriptor,
        hashDescriptor: hashDescriptor,
        receipt: receipt,
        expectedSHA256: expectedSHA256,
        openedDevice: descriptorMetadata.st_dev,
        openedInode: descriptorMetadata.st_ino)
    } catch {
      Darwin.close(descriptor)
      Darwin.close(hashDescriptor)
      throw error
    }
  }

  package func revalidate(path: URL) throws {
    guard fileDescriptor >= 0, hashDescriptor >= 0 else {
      throw ProcessExecutionError.executableDescriptorInvalid
    }
    var descriptorMetadata = stat()
    var hashDescriptorMetadata = stat()
    guard unsafe fstat(fileDescriptor, &descriptorMetadata) == 0,
      unsafe fstat(hashDescriptor, &hashDescriptorMetadata) == 0,
      descriptorMetadata.st_dev == openedDevice,
      descriptorMetadata.st_ino == openedInode,
      hashDescriptorMetadata.st_dev == openedDevice,
      hashDescriptorMetadata.st_ino == openedInode,
      (descriptorMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    else {
      throw ProcessExecutionError.executableDescriptorInvalid
    }

    var pathMetadata = stat()
    guard unsafe path.path.withCString({ unsafe lstat($0, &pathMetadata) }) == 0,
      (pathMetadata.st_mode & mode_t(S_IFMT)) != mode_t(S_IFLNK),
      pathMetadata.st_dev == openedDevice,
      pathMetadata.st_ino == openedInode
    else {
      throw ProcessExecutionError.executableIdentityChanged
    }
    var inodePathMetadata = stat()
    guard unsafe inodeLaunchPath.withCString({ unsafe lstat($0, &inodePathMetadata) }) == 0,
      inodePathMetadata.st_dev == openedDevice,
      inodePathMetadata.st_ino == openedInode,
      (inodePathMetadata.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG)
    else {
      throw ProcessExecutionError.executableInodePathUnavailable
    }
    let finalHash = try Self.hash(fileDescriptor: hashDescriptor)
    guard finalHash == expectedSHA256 else {
      throw ProcessExecutionError.executableHashMismatch(
        expected: expectedSHA256, actual: finalHash)
    }
  }

  package func close() {
    if fileDescriptor >= 0 {
      Darwin.close(fileDescriptor)
      fileDescriptor = -1
    }
    if hashDescriptor >= 0 {
      Darwin.close(hashDescriptor)
      hashDescriptor = -1
    }
  }

  deinit { close() }

  private static func hash(fileDescriptor: Int32) throws -> String {
    var hasher = SHA256()
    var offset: off_t = 0
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = unsafe buffer.withUnsafeMutableBytes { bytes in
        unsafe pread(fileDescriptor, bytes.baseAddress, bytes.count, offset)
      }
      if count == 0 { break }
      if count < 0 {
        if errno == EINTR { continue }
        throw ProcessExecutionError.executableDescriptorInvalid
      }
      buffer.withUnsafeBytes { raw in
        if let base = raw.baseAddress {
          unsafe hasher.update(bufferPointer: UnsafeRawBufferPointer(start: base, count: count))
        }
      }
      offset += off_t(count)
    }
    return SHA256Hex.hexString(hasher.finalize())
  }
}

private struct SpawnedProcess {
  let processIdentifier: pid_t
  let stdout: Int32
  let stderr: Int32
}

private enum ProcessWaitResult: Sendable {
  case status(Int32)
  case failure(Int32)
}

extension ProcessExecutionResult {
  fileprivate static func empty(termination: ProcessTermination) -> ProcessExecutionResult {
    ProcessExecutionResult(
      termination: termination,
      processGroupTermination: .notRequested,
      stdout: ProcessStreamCapture(data: Data(), totalByteCount: 0, wasTruncated: false),
      stderr: ProcessStreamCapture(data: Data(), totalByteCount: 0, wasTruncated: false)
    )
  }
}

private final class SemanticEvaluationBox<Evaluator: ProcessSemanticEvaluating>: @unchecked Sendable
{
  private let lock = NSLock()
  private var evaluator: Evaluator

  init(_ evaluator: Evaluator) {
    self.evaluator = evaluator
  }

  func consume(_ chunk: ProcessOutputChunk) {
    lock.lock()
    evaluator.consume(chunk)
    lock.unlock()
  }

  func finish(execution: ProcessExecutionResult) -> Evaluator.SemanticResult {
    lock.lock()
    defer { lock.unlock() }
    return evaluator.finish(execution: execution)
  }
}

private final class ProcessControl: @unchecked Sendable {
  private let lock = NSLock()
  private let processGroupCleanup = DispatchGroup()
  private var processIdentifier: pid_t?
  private var drain: PipeDrain?
  private var stopped = false
  private var reaped = false
  private var cleanupStarted = false
  private var storedTermination: ProcessTermination?
  private var groupTermination: ProcessGroupTerminationResult = .notRequested

  var hasStopRequest: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  var termination: ProcessTermination? {
    lock.lock()
    defer { lock.unlock() }
    return storedTermination
  }

  func attach(drain: PipeDrain) {
    lock.lock()
    self.drain = drain
    let shouldCancel = stopped
    lock.unlock()
    if shouldCancel {
      drain.cancel()
    }
  }

  func attach(processIdentifier: pid_t) {
    lock.lock()
    self.processIdentifier = processIdentifier
    let shouldStartCleanup = prepareCleanupIfNeeded()
    lock.unlock()
    if shouldStartCleanup {
      terminateProcessGroup(processIdentifier)
    }
  }

  /// Disarms `stop()` once the leader has been reaped and no descendant
  /// processes remain in `-pgid`, so a late timeout or cancellation cannot
  /// signal a kernel-reused PGID while still allowing cancellation/timeout to
  /// terminate surviving child processes that outlive the leader.
  func markLeaderReapedIfGroupEmpty(processIdentifier: pid_t) -> Bool {
    guard !processGroupExists(processIdentifier) else { return false }
    markReaped()
    return true
  }

  /// Detaches the reaped child PID so a late timeout or cancellation cannot
  /// signal a kernel-reused PGID or overwrite an already-reaped clean exit.
  func markReaped() {
    lock.lock()
    if !stopped {
      processIdentifier = nil
      reaped = true
    }
    lock.unlock()
  }

  func stop(reason: ProcessTermination) {
    lock.lock()
    guard !stopped, !reaped else {
      lock.unlock()
      return
    }
    stopped = true
    storedTermination = reason
    let processIdentifier = processIdentifier
    let drain = drain
    let shouldStartCleanup = prepareCleanupIfNeeded()
    lock.unlock()
    drain?.cancel()
    if shouldStartCleanup, let processIdentifier {
      terminateProcessGroup(processIdentifier)
    }
  }

  func waitForProcessGroupTermination() async -> ProcessGroupTerminationResult {
    let wasStopped = lock.withLock { stopped }
    guard wasStopped else { return .notRequested }

    await withCheckedContinuation { continuation in
      processGroupCleanup.notify(queue: .global(qos: .utility)) {
        continuation.resume()
      }
    }
    return lock.withLock { groupTermination }
  }

  /// Called with `lock` held. Entering the DispatchGroup while still locked
  /// prevents a waiter from observing a stop request before cleanup exists.
  private func prepareCleanupIfNeeded() -> Bool {
    guard stopped, processIdentifier != nil, !cleanupStarted else { return false }
    cleanupStarted = true
    processGroupCleanup.enter()
    return true
  }

  private func terminateProcessGroup(_ processIdentifier: pid_t) {
    // POSIX_SPAWN_SETPGROUP uses the child PID as its new process-group ID.
    Darwin.kill(-processIdentifier, SIGTERM)
    DispatchQueue.global(qos: .utility).async { [weak self] in
      guard let self else { return }
      if self.waitForGroupToDisappear(processIdentifier, timeout: 0.25) {
        self.completeGroupTermination(.noSurvivingMembers(forcedKill: false))
        return
      }

      let forcedKill = Darwin.kill(-processIdentifier, SIGKILL) == 0
      let disappeared = self.waitForGroupToDisappear(processIdentifier, timeout: 1.0)
      self.completeGroupTermination(
        disappeared
          ? .noSurvivingMembers(forcedKill: forcedKill)
          : .unconfirmed(forcedKill: forcedKill)
      )
    }
  }

  private func waitForGroupToDisappear(_ processIdentifier: pid_t, timeout: TimeInterval) -> Bool {
    let deadline = DispatchTime.now() + timeout
    repeat {
      if !processGroupExists(processIdentifier) {
        return true
      }
      usleep(10_000)
    } while DispatchTime.now() < deadline
    return !processGroupExists(processIdentifier)
  }

  private func processGroupExists(_ processIdentifier: pid_t) -> Bool {
    if Darwin.kill(-processIdentifier, 0) == 0 {
      return true
    }
    return errno != ESRCH
  }

  private func completeGroupTermination(_ result: ProcessGroupTerminationResult) {
    lock.lock()
    groupTermination = result
    lock.unlock()
    processGroupCleanup.leave()
  }
}

private final class OutputCapture: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private let onOutput: ProcessOutputHandler
  private var stdout = MutableStreamCapture()
  private var stderr = MutableStreamCapture()

  init(limit: Int, onOutput: @escaping ProcessOutputHandler) {
    self.limit = limit
    self.onOutput = onOutput
  }

  func accept(_ chunk: ProcessOutputChunk) {
    lock.lock()
    switch chunk.stream {
    case .stdout:
      stdout.append(chunk.bytes, limit: limit)
    case .stderr:
      stderr.append(chunk.bytes, limit: limit)
    }
    lock.unlock()
    onOutput(chunk)
  }

  func recordEndOfStream(for stream: ProcessStream) {
    lock.lock()
    switch stream {
    case .stdout:
      stdout.recordEndOfStream()
    case .stderr:
      stderr.recordEndOfStream()
    }
    lock.unlock()
  }

  /// The executor terminated the child mid-run, so whatever it would have
  /// written next never reached either pipe. Neither stream may claim to hold
  /// the complete output afterwards, however cleanly its own drain ended.
  func recordExecutionCutShort() {
    lock.lock()
    stdout.recordExecutionCutShort()
    stderr.recordExecutionCutShort()
    lock.unlock()
  }

  func capture(for stream: ProcessStream) -> ProcessStreamCapture {
    lock.lock()
    defer { lock.unlock() }
    switch stream {
    case .stdout:
      return stdout.value
    case .stderr:
      return stderr.value
    }
  }
}

private struct MutableStreamCapture {
  private var data = Data()
  private var totalByteCount: Int64 = 0
  private var droppedBytes = false
  private var reachedEndOfStream = false
  private var executionCutShort = false

  mutating func append(_ bytes: Data, limit: Int) {
    let (newTotal, overflowed) = totalByteCount.addingReportingOverflow(Int64(bytes.count))
    totalByteCount = overflowed ? .max : newTotal
    let remaining = max(0, limit - data.count)
    if remaining > 0 {
      data.append(bytes.prefix(remaining))
    }
    droppedBytes = droppedBytes || overflowed || bytes.count > remaining
  }

  mutating func recordEndOfStream() {
    reachedEndOfStream = true
  }

  mutating func recordExecutionCutShort() {
    executionCutShort = true
  }

  /// Completeness is asserted only from evidence: bytes kept under the capture
  /// limit, a drain that read through to end-of-stream, and a child left to
  /// finish. A reader that gave up at a full pipe once reported exactly the
  /// capture limit as untruncated output, which reads as "this is everything".
  var value: ProcessStreamCapture {
    ProcessStreamCapture(
      data: data,
      totalByteCount: totalByteCount,
      wasTruncated: droppedBytes || !reachedEndOfStream || executionCutShort)
  }
}

private final class PipeDrain: @unchecked Sendable {
  private let group = DispatchGroup()
  private let lock = NSLock()
  private var unfinishedStreams = 0
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }

  func enter() {
    lock.lock()
    unfinishedStreams += 1
    lock.unlock()
    group.enter()
  }

  func leave() {
    lock.lock()
    guard unfinishedStreams > 0 else {
      lock.unlock()
      return
    }
    unfinishedStreams -= 1
    lock.unlock()
    group.leave()
  }

  func waitUntilFinished() async {
    await withCheckedContinuation { continuation in
      group.notify(queue: .global()) {
        continuation.resume()
      }
    }
  }
}

private func makeCStringVector(_ strings: [String]) throws -> [UnsafeMutablePointer<CChar>?] {
  var vector: [UnsafeMutablePointer<CChar>?] = unsafe []
  for string in strings {
    guard !string.contains("\0"), let pointer = unsafe strdup(string) else {
      unsafe freeCStringVector(vector)
      throw ProcessExecutionError.launchFailed("argument or environment contains a NUL byte")
    }
    unsafe vector.append(pointer)
  }
  unsafe vector.append(nil)
  return unsafe vector
}

private func freeCStringVector(_ vector: [UnsafeMutablePointer<CChar>?]) {
  for unsafe pointer in unsafe vector {
    unsafe free(pointer)
  }
}

private func closeAll(_ fileDescriptors: [Int32]) {
  for descriptor in fileDescriptors where descriptor >= 0 {
    Darwin.close(descriptor)
  }
}
