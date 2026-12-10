import CryptoKit
import Darwin
import Foundation

enum ManualUIFlashFixtureError: Error, CustomStringConvertible {
  case moduleCacheNotOwnerPrivate(String)
  case aotCompileFailed(Int32, String)

  var description: String {
    switch self {
    case .moduleCacheNotOwnerPrivate(let path):
      return "manual UI module cache is not an owner-private real directory: \(path)"
    case .aotCompileFailed(let status, let stderr):
      return "manual UI validator AOT compilation failed (\(status)): \(stderr)"
    }
  }
}

/// Shared support for the contract tests that exercise
/// `tools/experiments/manual_ui_flash/manual_ui_flash.swift`.
enum ManualUIFlashFixtures {
  private static var cacheBaseDirectory: URL {
    if let configured = ProcessInfo.processInfo.environment["ARKDECK_SWIFTPM_CACHE_ROOT"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !configured.isEmpty
    {
      return URL(filePath: configured, directoryHint: .isDirectory).standardizedFileURL
    }
    return FileManager.default.temporaryDirectory
  }

  private static func ensureOwnerPrivateDirectory(named name: String) throws -> URL {
    let directory = cacheBaseDirectory
      .appending(path: name, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    var status = stat()
    guard directory.path.withCString({ lstat($0, &status) }) == 0,
      status.st_mode & S_IFMT == S_IFDIR,
      status.st_uid == geteuid()
    else {
      throw ManualUIFlashFixtureError.moduleCacheNotOwnerPrivate(directory.path)
    }
    if status.st_mode & (S_IRWXG | S_IRWXO) != 0 {
      _ = directory.path.withCString { chmod($0, 0o700) }
      guard directory.path.withCString({ lstat($0, &status) }) == 0,
        status.st_mode & S_IFMT == S_IFDIR,
        status.st_uid == geteuid()
      else {
        throw ManualUIFlashFixtureError.moduleCacheNotOwnerPrivate(directory.path)
      }
    }
    guard status.st_mode & (S_IRWXG | S_IRWXO) == 0 else {
      throw ManualUIFlashFixtureError.moduleCacheNotOwnerPrivate(directory.path)
    }
    return directory
  }

  /// The one Clang module cache every interpreting test process shares.
  static func sharedModuleCache() throws -> URL {
    try ensureOwnerPrivateDirectory(named: "arkdeck-manual-ui-test-modules")
  }

  /// Compile `manual_ui_flash.swift` once per source/toolchain digest across
  /// parallel `xctest` worker processes instead of re-interpreting 2,181 lines
  /// of Swift on every validator test case.
  static func compiledDriver(at driverURL: URL) throws -> URL {
    let moduleCache = try sharedModuleCache()
    let aotRoot = try ensureOwnerPrivateDirectory(named: "arkdeck-manual-ui-test-validator-aot")
    var hasher = SHA256()
    hasher.update(data: try Data(contentsOf: driverURL))
    hasher.update(
      data: Data((ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? "").utf8))
    let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
    let binaryURL = aotRoot.appending(path: "manual-ui-flash-\(digest)")

    let lockPath = aotRoot.appending(path: "compile.lock").path
    let lockFD = lockPath.withCString { open($0, O_CREAT | O_RDWR, 0o600) }
    guard lockFD >= 0 else {
      throw ManualUIFlashFixtureError.moduleCacheNotOwnerPrivate(lockPath)
    }
    defer {
      _ = flock(lockFD, LOCK_UN)
      _ = close(lockFD)
    }
    guard flock(lockFD, LOCK_EX) == 0 else {
      throw ManualUIFlashFixtureError.moduleCacheNotOwnerPrivate(lockPath)
    }

    if FileManager.default.isExecutableFile(atPath: binaryURL.path) {
      return binaryURL
    }

    let stagedURL = aotRoot.appending(path: "staging-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: stagedURL) }
    let errors = Pipe()
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/xcrun")
    process.arguments = [
      "swiftc", "-Onone",
      "-module-cache-path", moduleCache.path,
      driverURL.path,
      "-o", stagedURL.path,
    ]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errors
    try process.run()
    let stderr = errors.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw ManualUIFlashFixtureError.aotCompileFailed(
        process.terminationStatus, String(decoding: stderr, as: UTF8.self))
    }
    _ = stagedURL.path.withCString { chmod($0, 0o700) }
    if FileManager.default.fileExists(atPath: binaryURL.path) {
      try? FileManager.default.removeItem(at: binaryURL)
    }
    try FileManager.default.moveItem(at: stagedURL, to: binaryURL)

    if let entries = try? FileManager.default.contentsOfDirectory(
      at: aotRoot, includingPropertiesForKeys: nil)
    {
      for entry in entries
      where entry.lastPathComponent.hasPrefix("manual-ui-flash-") && entry.lastPathComponent != binaryURL.lastPathComponent {
        try? FileManager.default.removeItem(at: entry)
      }
    }
    return binaryURL
  }
}
