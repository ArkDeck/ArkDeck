import Foundation

enum TestTemporaryDirectory {
  /// Uses `ARKDECK_TEST_TMPDIR` when it points to an existing directory (such as
  /// an ephemeral APFS RAM disk in CI), falling back to Foundation's default
  /// temporary directory. Production durability paths (`F_FULLFSYNC`, `fsync`,
  /// SQLite `PRAGMA synchronous=FULL`) run identically against the real volume.
  static var url: URL {
    if let raw = ProcessInfo.processInfo.environment["ARKDECK_TEST_TMPDIR"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
      !raw.isEmpty
    {
      var isDirectory: ObjCBool = false
      if FileManager.default.fileExists(atPath: raw, isDirectory: &isDirectory),
        isDirectory.boolValue
      {
        return URL(filePath: raw, directoryHint: .isDirectory)
      }
    }
    return FileManager.default.temporaryDirectory
  }
}
