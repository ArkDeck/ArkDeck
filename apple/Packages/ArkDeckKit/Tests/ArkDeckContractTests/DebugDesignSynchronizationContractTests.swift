import Foundation
import XCTest

/// Preserves the shipped Debug workbench identifiers, policy boundaries, and
/// localized copy now that the historical HTML prototype mirror is archived.
final class DebugDesignSynchronizationContractTests: XCTestCase {
  private var repositoryRoot: URL {
    URL(filePath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func localizedValue(
    _ key: String,
    table: String = "DebugLocalizable",
    locale: String = "zh-Hans"
  ) throws -> String {
    let data = try Data(
      contentsOf: repositoryRoot.appending(path: "apple/ArkDeckApp/Resources/\(table).xcstrings"))
    let document = try XCTUnwrap(
      JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try XCTUnwrap(document["strings"] as? [String: Any])
    let entry = try XCTUnwrap(strings[key] as? [String: Any], "missing \(key)")
    let localizations = try XCTUnwrap(entry["localizations"] as? [String: Any])
    let localization = try XCTUnwrap(localizations[locale] as? [String: Any])
    let unit = try XCTUnwrap(localization["stringUnit"] as? [String: Any])
    return try XCTUnwrap(unit["value"] as? String)
  }

  private func debugWorkbenchSource() throws -> String {
    let directory = repositoryRoot.appending(path: "apple/ArkDeckApp/Features/Debug")
    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "swift" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
  }

  func testShippedDebugIdentifiersAndLifecyclePolicyBoundariesHold() throws {
    let debugSource = try debugWorkbenchSource()

    let identifiers = [
      "debug.scope",
      "debug.target",
      "debug.tabs",
      "debug.availability.status",
      "debug.artifacts.chooseDirectory",
      "debug.artifacts.batch.add",
      "debug.artifacts.batch.prepare",
      "debug.artifacts.batch.submit",
      "debug.artifacts.preview",
      "debug.artifacts.submit",
      "debug.artifacts.openLogs",
      "debug.artifacts.productionBoundary",
      "debug.logs.start",
      "debug.logs.pauseViewport",
      "debug.logs.request",
      "debug.network.add",
      "debug.commands.run",
      "debug.commands.footer",
    ]

    for identifier in identifiers {
      XCTAssertTrue(debugSource.contains("\"\(identifier)\""), "App lost \(identifier)")
    }
    for unpublishedPolicy in ["installFresh", "restorePrevious"] {
      XCTAssertFalse(
        debugSource.contains(".tag(\"\(unpublishedPolicy)\")"),
        "the App must not offer a lifecycle policy the Catalog refuses")
    }
  }

  func testDebugLocalizedCopyRemainsBilingual() throws {
    let keys = [
      "debug.scope",
      "debug.artifacts.source.title",
      "debug.artifacts.destination.title",
      "debug.artifacts.review.title",
      "debug.artifacts.preview",
      "debug.artifacts.sheet.run",
      "debug.artifacts.openLogs",
      "debug.artifacts.productionBoundary",
      "debug.artifacts.sourceBoundary",
      "debug.artifacts.batch.detail",
      "debug.artifacts.batch.warning",
      "debug.logs.capture.title",
      "debug.logs.live.title",
      "debug.logs.shards.title",
      "debug.apps.package.title",
      "debug.apps.plan.title",
      "debug.network.rules.title",
      "debug.commands.argv.title",
      "debug.commands.select",
      "debug.jobs.title",
      "debug.availability.available",
      "debug.blocked.bufferOperation",
      "debug.blocked.packageLifecycle",
    ]

    for key in keys {
      for locale in ["zh-Hans", "en"] {
        let value = try localizedValue(key, locale: locale)
        XCTAssertFalse(value.isEmpty, "empty DebugLocalizable \(locale) value for \(key)")
      }
    }
  }
}
