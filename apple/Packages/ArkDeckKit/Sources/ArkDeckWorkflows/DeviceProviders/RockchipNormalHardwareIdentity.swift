// Bounded CPU identity and factory SN evidence linking Normal to an already
// bound Loader (TASK-NLP-001, TASK-VSA-001).
//
// The Normal USB CID, CPU serial, and factory Loader SN remain separate facts.
// Only fixed, target-scoped kernel/vendor reads are accepted. No caller path,
// offset, model/build match, topology alone, or old receipt proves it.

import ArkDeckCore
import ArkDeckOpenHarmony
import ArkDeckProcess
import Foundation

package struct RockchipVendorSerialProof: Equatable, Sendable {
  package static let sourceName = "rockchip-emmc-vendor-sn-and-cpu-v1"
  package let serialSHA256: String
  package let sourceSHA256: String
  package let sourceByteCount: Int

  package var summary: [String: String] {
    [
      "identitySource": Self.sourceName,
      "loaderSerialSha256": serialSHA256,
      "vendorSourceSha256": sourceSHA256,
      "vendorSourceByteCount": String(sourceByteCount),
    ]
  }
}

package struct RockchipNormalHardwareIdentity: Equatable, Sendable {
  package static let sourceName = "linux-proc-cpuinfo-serial-v1"
  package let normalIdentitySHA256: String
  package let hardwareSerialSHA256: String
  package let usbTopology: String
  package let connectorIdentitySHA256: String
  package let stdoutSHA256: String
  package let stdoutByteCount: Int
  package var vendorSerial: RockchipVendorSerialProof?

  package var loaderSerialSHA256: String {
    vendorSerial?.serialSHA256 ?? hardwareSerialSHA256
  }

  package func matchesLoader(_ expectedSHA256: String) -> Bool {
    loaderSerialSHA256 == expectedSHA256
  }

  package var summary: [String: String] {
    var result: [String: String] = [
      "identitySource": Self.sourceName,
      "hdcNormalIdentitySha256": normalIdentitySHA256,
      "hardwareSerialSha256": hardwareSerialSHA256,
      "usbTopology": usbTopology,
      "usbConnectorSha256": connectorIdentitySHA256,
      "sourceStdoutSha256": stdoutSHA256,
      "sourceStdoutByteCount": String(stdoutByteCount),
    ]
    if let vendorSerial {
      for (key, value) in vendorSerial.summary {
        result[key] = value
      }
    }
    return result
  }
}

package enum RockchipNormalHardwareIdentityError: Error, Equatable, Sendable, CustomStringConvertible {
  case failed(String)

  package var code: String {
    switch self {
    case .failed(let code): code
    }
  }

  package var description: String { code }
}

package struct RockchipNormalHardwareUSBAttachment: Equatable, Sendable {
  package let serialDigestSHA256: String
  package let topology: String
  package let connectorIdentitySHA256: String
}

package protocol RockchipNormalHardwareUSBProbing: Sendable {
  func singleHDCNormal(expectedIdentitySHA256: String) throws -> RockchipNormalHardwareUSBAttachment
}

package protocol RockchipNormalHardwareCommandDispatching: Sendable {
  func dispatch(arguments: [String], timeoutSeconds: TimeInterval, captureBytes: Int) throws -> (
    exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool
  )
}

package enum RockchipNormalHardwareIdentityObserver {
  private static let cpuinfoCaptureBytes = 64 * 1024
  private static let cpuinfoTimeoutSeconds: TimeInterval = 15
  private static let vendorDiskPath = "/dev/block/mmcblk0"
  private static let vendorBaseOffset = 7168 * 512
  private static let vendorSlotSize = 64 * 1024
  private static let vendorDataOffset = 1024
  private static let vendorDataSize = 64504
  private static let vendorTimeoutSeconds: TimeInterval = 30
  private static let vendorMagic: UInt32 = 0x524b_5644

  package static func cpuinfoArguments(connectKey: String) -> [String] {
    HDCDeviceArguments.targeting(connectKey: connectKey, command: ["shell", "cat", "/proc/cpuinfo"])
  }

  /// Read one exact USB-routed Normal target and prove that the attachment did
  /// not change across the read. Unsupported kernels fail closed.
  package static func observeNormalHardwareIdentity(
    hdc: any RockchipNormalHardwareCommandDispatching,
    usb: any RockchipNormalHardwareUSBProbing,
    connectKey: String
  ) throws -> RockchipNormalHardwareIdentity {
    guard !connectKey.isEmpty else {
      throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.connectKeyMissing")
    }
    let normalIdentitySHA256 = SHA256Hex.string(of: Data(connectKey.utf8))
    let before: RockchipNormalHardwareUSBAttachment
    do {
      before = try usb.singleHDCNormal(expectedIdentitySHA256: normalIdentitySHA256)
    } catch {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.exactNormalTargetUnavailable")
    }
    guard before.serialDigestSHA256 == normalIdentitySHA256, !before.topology.isEmpty else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.normalIdentityMismatch")
    }
    guard SHA256Hex.isLowercaseSHA256(before.connectorIdentitySHA256) else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.usbConnectorUnavailable")
    }
    let receipt: (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
    do {
      receipt = try hdc.dispatch(
        arguments: cpuinfoArguments(connectKey: connectKey),
        timeoutSeconds: cpuinfoTimeoutSeconds,
        captureBytes: cpuinfoCaptureBytes)
    } catch {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.hardwareReadUnavailable")
    }
    let hardwareSerialSHA256 = try parseHardwareSerial(receipt)
    let after: RockchipNormalHardwareUSBAttachment
    do {
      after = try usb.singleHDCNormal(expectedIdentitySHA256: normalIdentitySHA256)
    } catch {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.normalIdentityChanged")
    }
    guard before == after else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.normalIdentityChanged")
    }
    return RockchipNormalHardwareIdentity(
      normalIdentitySHA256: normalIdentitySHA256,
      hardwareSerialSHA256: hardwareSerialSHA256,
      usbTopology: before.topology,
      connectorIdentitySHA256: before.connectorIdentitySHA256,
      stdoutSHA256: SHA256Hex.string(of: receipt.stdout),
      stdoutByteCount: receipt.stdout.count,
      vendorSerial: nil)
  }

  /// Preserves the kernel-serial route. Boards whose Loader uses a factory SN
  /// need independent agreement with the bootloader's bounded vendor record,
  /// the boot device tree, and a repeated CPU/USB observation within 30s.
  package static func observeNormalLoaderIdentity(
    hdc: any RockchipNormalHardwareCommandDispatching,
    usb: any RockchipNormalHardwareUSBProbing,
    connectKey: String,
    expectedLoaderSHA256: String
  ) throws -> RockchipNormalHardwareIdentity {
    let started = ContinuousClock.now
    var before = try observeNormalHardwareIdentity(hdc: hdc, usb: usb, connectKey: connectKey)
    if before.matchesLoader(expectedLoaderSHA256) {
      return before
    }
    let proof = try observeVendorSerial(
      hdc: hdc, connectKey: connectKey, expectedSHA256: expectedLoaderSHA256, started: started)
    let after = try observeNormalHardwareIdentity(hdc: hdc, usb: usb, connectKey: connectKey)
    guard before == after, started.duration(to: .now) <= .seconds(30) else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorCaptureChangedOrExpired")
    }
    before.vendorSerial = proof
    return before
  }

  /// Fresh chain for a Normal-only historical binding during recommissioning.
  /// Never treats CPU equality alone as sufficient: both factory-SN sources
  /// must agree and CPU + USB attachment are sampled again before returning.
  package static func observeRecommissionIdentity(
    hdc: any RockchipNormalHardwareCommandDispatching,
    usb: any RockchipNormalHardwareUSBProbing,
    connectKey: String
  ) throws -> RockchipNormalHardwareIdentity {
    let started = ContinuousClock.now
    var before = try observeNormalHardwareIdentity(hdc: hdc, usb: usb, connectKey: connectKey)
    let proof = try observeVendorSerial(
      hdc: hdc, connectKey: connectKey, expectedSHA256: nil, started: started)
    let after = try observeNormalHardwareIdentity(hdc: hdc, usb: usb, connectKey: connectKey)
    guard before == after, started.duration(to: .now) <= .seconds(30) else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorCaptureChangedOrExpired")
    }
    before.vendorSerial = proof
    return before
  }

  package static func parseHardwareSerial(
    _ receipt: (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
  ) throws -> String {
    guard receipt.exitStatus == 0, !receipt.truncated, receipt.stderr.isEmpty,
      receipt.stdout.count <= cpuinfoCaptureBytes
    else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.hardwareReadUnconfirmed")
    }
    let invalid = "normalLoaderIdentity.hardwareSerialMissingOrMalformed"
    guard let text = String(data: receipt.stdout, encoding: .utf8) else {
      throw RockchipNormalHardwareIdentityError.failed(invalid)
    }
    var found: [String] = []
    for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let key = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
      guard key == "Serial" else { continue }
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
      found.append(value)
    }
    guard found.count == 1, let serial = found.first else {
      throw RockchipNormalHardwareIdentityError.failed(invalid)
    }
    let bytes = Array(serial.utf8)
    guard bytes.count == 16,
      bytes.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }),
      !bytes.allSatisfy({ $0 == 48 }),
      !bytes.allSatisfy({ $0 == 102 })
    else {
      throw RockchipNormalHardwareIdentityError.failed(invalid)
    }
    return SHA256Hex.string(of: Data(bytes))
  }

  // MARK: - Vendor factory SN verification (TASK-VSA-001)

  private struct VendorSlot: Equatable {
    let base: Int
    let header: [UInt8]
    let footer: [UInt8]
    let valid: Bool
    let version: UInt32
    let items: Int

    static func parse(base: Int, header: [UInt8], footer: [UInt8]) throws -> VendorSlot {
      guard header.count == 16, footer.count == 4 else {
        throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.vendorRecordInvalid")
      }
      let version = dword(header, 4)
      let items = Int(word(header, 10))
      let valid = dword(header, 0) == vendorMagic && version == dword(footer, 0)
      if valid {
        guard version != 0,
          word(header, 8) < 4,
          items > 0, items <= 126,
          Int(word(header, 12)) + Int(word(header, 14)) <= vendorDataSize
        else {
          throw RockchipNormalHardwareIdentityError.failed(
            "normalLoaderIdentity.vendorRecordInvalid")
        }
      }
      return VendorSlot(
        base: base, header: header, footer: footer, valid: valid, version: version, items: items)
    }
  }

  private struct VendorReader {
    let hdc: any RockchipNormalHardwareCommandDispatching
    let connectKey: String
    let started: ContinuousClock.Instant
    var digests: [String] = []
    var byteCount: Int = 0

    mutating func readHex(path: String, offset: Int, count: Int) throws -> [UInt8] {
      let elapsed = started.duration(to: .now)
      let elapsedSeconds =
        Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
      let remaining = vendorTimeoutSeconds - elapsedSeconds
      guard remaining > 0 else {
        throw RockchipNormalHardwareIdentityError.failed(
          "normalLoaderIdentity.vendorCaptureChangedOrExpired")
      }
      let receipt: (exitStatus: Int32, stdout: Data, stderr: Data, truncated: Bool)
      do {
        receipt = try hdc.dispatch(
          arguments: HDCDeviceArguments.targeting(
            connectKey: connectKey,
            command: [
              "shell", "od", "-An", "-v", "-tx1",
              "-j", String(offset), "-N", String(count), path,
            ]),
          timeoutSeconds: min(remaining, 15),
          captureBytes: 4096)
      } catch {
        throw RockchipNormalHardwareIdentityError.failed(
          "normalLoaderIdentity.vendorReadUnavailable")
      }
      let afterElapsed = started.duration(to: .now)
      let afterSeconds =
        Double(afterElapsed.components.seconds)
        + Double(afterElapsed.components.attoseconds) / 1e18
      guard receipt.exitStatus == 0, !receipt.truncated, receipt.stderr.isEmpty,
        receipt.stdout.count <= 4096, afterSeconds <= vendorTimeoutSeconds
      else {
        throw RockchipNormalHardwareIdentityError.failed(
          "normalLoaderIdentity.vendorReadUnconfirmed")
      }
      let bytes = try parseHexBytes(receipt.stdout, maximum: count)
      byteCount += receipt.stdout.count
      digests.append("\(receipt.stdout.count):\(SHA256Hex.string(of: receipt.stdout))")
      return bytes
    }

    mutating func readDisk(offset: Int, count: Int) throws -> [UInt8] {
      let invalid = "normalLoaderIdentity.vendorRecordInvalid"
      guard count > 0, count <= 1008, offset >= vendorBaseOffset,
        let end = offset.addingReportingOverflow(count).overflow ? nil : offset + count,
        end <= vendorBaseOffset + 4 * vendorSlotSize
      else {
        throw RockchipNormalHardwareIdentityError.failed(invalid)
      }
      let bytes = try readHex(path: vendorDiskPath, offset: offset, count: count)
      guard bytes.count == count else {
        throw RockchipNormalHardwareIdentityError.failed(invalid)
      }
      return bytes
    }

    mutating func readSlots() throws -> [VendorSlot] {
      try (0..<4).map { index in
        let base = vendorBaseOffset + index * vendorSlotSize
        let header = try readDisk(offset: base, count: 16)
        let footer = try readDisk(offset: base + vendorSlotSize - 4, count: 4)
        return try VendorSlot.parse(base: base, header: header, footer: footer)
      }
    }
  }

  private static func observeVendorSerial(
    hdc: any RockchipNormalHardwareCommandDispatching,
    connectKey: String,
    expectedSHA256: String?,
    started: ContinuousClock.Instant
  ) throws -> RockchipVendorSerialProof {
    let keyBytes = Array(connectKey.utf8)
    guard keyBytes.count == 32,
      keyBytes.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) })
    else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorNormalIdentityMismatch")
    }
    var reader = VendorReader(hdc: hdc, connectKey: connectKey, started: started)
    let compatible = try reader.readHex(path: "/proc/device-tree/compatible", offset: 0, count: 256)
    let expectedCompat = Array("rockchip,rk3568-toybrick-dev-linux-x0".utf8)
    guard compatible.count < 256,
      compatible.split(separator: 0).contains(where: { Array($0) == expectedCompat })
    else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorProfileUnsupported")
    }
    var cid = try reader.readHex(
      path: "/sys/class/block/mmcblk0/device/cid", offset: 0, count: 34)
    if cid.last == 0x0A { cid.removeLast() }
    guard cid.count == 32, cid == keyBytes else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorNormalIdentityMismatch")
    }
    let tree = try reader.readHex(path: "/proc/device-tree/serial-number", offset: 0, count: 18)
    let treeSerial = try canonicalVendorSerial(tree)
    let treeSerialSHA256 = SHA256Hex.string(of: Data(treeSerial))
    if let expectedSHA256, treeSerialSHA256 != expectedSHA256 {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.boundLoaderIdentityMismatch")
    }
    let slots = try reader.readSlots()
    let validSlots = slots.filter(\.valid)
    guard let selected = validSlots.max(by: { $0.version < $1.version }) else {
      throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.vendorRecordInvalid")
    }
    guard validSlots.filter({ $0.version == selected.version }).count == 1 else {
      throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.vendorRecordAmbiguous")
    }
    let table = try reader.readDisk(offset: selected.base + 16, count: selected.items * 8)
    let (itemOffset, itemSize) = try parseSerialItem(table)
    let serial = try reader.readDisk(
      offset: selected.base + vendorDataOffset + itemOffset, count: itemSize)
    guard try canonicalVendorSerial(serial) == treeSerial else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorBootSerialMismatch")
    }
    // Re-read serial, table, slots, and device tree to reject any mid-capture change.
    let rereadSerial = try reader.readDisk(
      offset: selected.base + vendorDataOffset + itemOffset, count: itemSize)
    let rereadTable = try reader.readDisk(offset: selected.base + 16, count: selected.items * 8)
    let rereadSlots = try reader.readSlots()
    let rereadTree = try reader.readHex(
      path: "/proc/device-tree/serial-number", offset: 0, count: 18)
    guard rereadSerial == serial, rereadTable == table, rereadSlots == slots, rereadTree == tree
    else {
      throw RockchipNormalHardwareIdentityError.failed(
        "normalLoaderIdentity.vendorCaptureChangedOrExpired")
    }
    return RockchipVendorSerialProof(
      serialSHA256: treeSerialSHA256,
      sourceSHA256: SHA256Hex.string(of: Data(reader.digests.joined(separator: "\n").utf8)),
      sourceByteCount: reader.byteCount)
  }

  private static func parseHexBytes(_ stdout: Data, maximum: Int) throws -> [UInt8] {
    let invalid = "normalLoaderIdentity.vendorRecordInvalid"
    guard let text = String(data: stdout, encoding: .utf8) else {
      throw RockchipNormalHardwareIdentityError.failed(invalid)
    }
    var bytes: [UInt8] = []
    for token in text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" })
    {
      guard token.count == 2, bytes.count < maximum, let value = UInt8(token, radix: 16) else {
        throw RockchipNormalHardwareIdentityError.failed(invalid)
      }
      bytes.append(value)
    }
    return bytes
  }

  private static func word(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
    UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
  }

  private static func dword(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | (UInt32(bytes[offset + 1]) << 8)
      | (UInt32(bytes[offset + 2]) << 16)
      | (UInt32(bytes[offset + 3]) << 24)
  }

  private static func parseSerialItem(_ table: [UInt8]) throws -> (Int, Int) {
    let invalid = "normalLoaderIdentity.vendorRecordInvalid"
    guard table.count % 8 == 0 else {
      throw RockchipNormalHardwareIdentityError.failed(invalid)
    }
    var serial: (Int, Int)?
    var ranges: [(Int, Int)] = []
    var seenIDs: Set<UInt16> = []
    for index in stride(from: 0, to: table.count, by: 8) {
      let id = word(table, index)
      let offset = Int(word(table, index + 2))
      let size = Int(word(table, index + 4))
      let end = offset + size
      guard seenIDs.insert(id).inserted, size > 0, offset % 64 == 0, end <= vendorDataSize,
        !ranges.contains(where: { start, prevEnd in offset < prevEnd && start < end })
      else {
        throw RockchipNormalHardwareIdentityError.failed(invalid)
      }
      ranges.append((offset, end))
      if id == 1 {
        guard (16...17).contains(size) else {
          throw RockchipNormalHardwareIdentityError.failed(invalid)
        }
        serial = (offset, size)
      }
    }
    guard let serial else {
      throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.vendorSerialMissing")
    }
    return serial
  }

  private static func canonicalVendorSerial(_ bytes: [UInt8]) throws -> [UInt8] {
    var serial = bytes
    if serial.last == 0 { serial.removeLast() }
    guard serial.count == 16,
      serial.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 97 && $0 <= 102) }),
      !serial.allSatisfy({ $0 == 48 }),
      !serial.allSatisfy({ $0 == 102 })
    else {
      throw RockchipNormalHardwareIdentityError.failed("normalLoaderIdentity.vendorSerialMalformed")
    }
    return serial
  }
}
