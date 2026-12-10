import Foundation

package final class RuntimeSessionCleanupRecordStore: RuntimeSessionOperationRecordStore, @unchecked Sendable {
  package init(directory: URL) throws {
    try super.init(
      directory: directory,
      kindLabel: "cleanup",
      filePrefix: "cleanup-",
      expectedSchemaVersion: "arkdeck.session-cleanup-record/1")
  }
}
