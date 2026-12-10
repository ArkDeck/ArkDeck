import Foundation
import XCTest

/// Preserves the shipped Device interaction identifiers and bilingual boundary
/// copy now that the historical HTML prototype mirror is archived.
final class DeviceDesignSynchronizationContractTests: XCTestCase {
  private var root: URL {
    URL(filePath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func deviceSource() throws -> String {
    let directory = root.appending(path: "apple/ArkDeckApp/Features/Device")
    let files = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: nil
    )
    .filter { $0.pathExtension == "swift" }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }
    return try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n")
  }

  func testDeviceWorkspacePreservesStateAndFailureIdentifiers() throws {
    let view = try deviceSource()
    for identifier in [
      "device.capture", "device.screen.empty", "device.screen.surface", "device.stale.badge",
      "device.log.refused", "device.log.entry", "device.record.frames", "device.record.start",
      "device.record.stage", "device.record.failed", "device.record.refused", "device.record.shrink",
      "device.record.headroomUnknown", "device.record.ready", "device.record.gap",
      "device.record.location", "device.record.reveal", "device.record.saveAs", "device.record.again",
      "device.performance", "device.frame.age", "device.boundary",
      "device.preview.toggle", "device.preview.status", "device.keyboard.position",
      "device.keyboard.focus", "device.keyboard.tap", "device.keyboard.longPress", "device.keyboard.swipe",
    ] {
      XCTAssertTrue(view.contains("\"\(identifier)\""), "App lost \(identifier)")
    }
  }

  func testDeviceLocalizedBoundariesRemainBilingual() throws {
    let data = try Data(
      contentsOf: root.appending(path: "apple/ArkDeckApp/Resources/DeviceLocalizable.xcstrings"))
    let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let strings = try XCTUnwrap(document["strings"] as? [String: Any])
    for key in [
      "device.screen.empty.title", "device.screen.empty.ready", "device.screen.empty.noTarget",
      "device.stale.refused", "device.stale.refused.detail", "device.boundary",
      "device.record.ceiling", "device.record.timeline", "device.record.headroomUnknown",
      "device.record.preflighting", "device.preview.detail", "device.keyboard.help",
      "device.record.noRoom", "device.record.noRoom.detail", "device.performance.detail",
    ] {
      let entry = try XCTUnwrap(strings[key] as? [String: Any], "missing \(key)")
      let locales = try XCTUnwrap(entry["localizations"] as? [String: Any])
      for locale in ["zh-Hans", "en"] {
        let value = try XCTUnwrap(locales[locale] as? [String: Any])
        let unit = try XCTUnwrap(value["stringUnit"] as? [String: Any])
        let text = try XCTUnwrap(unit["value"] as? String)
        XCTAssertFalse(text.isEmpty, "empty \(locale) value for \(key)")
      }
    }
  }
}
