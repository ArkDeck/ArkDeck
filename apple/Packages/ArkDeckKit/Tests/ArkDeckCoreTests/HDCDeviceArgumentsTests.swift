import XCTest
@testable import ArkDeckCore

final class HDCDeviceArgumentsTests: XCTestCase {
  func testTargetingPrependsConnectKeyFlag() {
    let args = HDCDeviceArguments.targeting(
      connectKey: "1234567890abcdef",
      command: ["shell", "param", "get", "const.product.model"])
    XCTAssertEqual(args, ["-t", "1234567890abcdef", "shell", "param", "get", "const.product.model"])
  }

  func testTargetingValidatedRejectsEmptyConnectKeyAndCommand() {
    XCTAssertThrowsError(
      try HDCDeviceArguments.targetingValidated(connectKey: nil, command: ["shell", "id"])
    ) { error in
      XCTAssertEqual(error as? HDCDeviceArguments.ValidationError, .emptyConnectKey)
    }
    XCTAssertThrowsError(
      try HDCDeviceArguments.targetingValidated(connectKey: "   \n", command: ["shell", "id"])
    ) { error in
      XCTAssertEqual(error as? HDCDeviceArguments.ValidationError, .emptyConnectKey)
    }
    XCTAssertThrowsError(
      try HDCDeviceArguments.targetingValidated(connectKey: "dev-1", command: [])
    ) { error in
      XCTAssertEqual(error as? HDCDeviceArguments.ValidationError, .emptyCommand)
    }
  }

  func testRedactedForDisclosureReplacesConnectKeyOnly() {
    let args = HDCDeviceArguments.targeting(connectKey: "SN-SECRET-01", command: ["shell", "hilog", "-x"])
    XCTAssertEqual(
      HDCDeviceArguments.redactedForDisclosure(args),
      ["-t", "<redacted-connect-key>", "shell", "hilog", "-x"])
    XCTAssertEqual(
      HDCDeviceArguments.redactedForDisclosure(["list", "targets"]),
      ["list", "targets"])
  }
}
