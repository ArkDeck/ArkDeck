import CryptoKit
import Foundation

/// The single spelling for the lowercase-hex SHA-256 strings used as identity
/// material across the package. Every module already depends on ArkDeckCore,
/// so digest formatting must not be re-derived per call site: a second
/// spelling is how two components silently disagree about the same identity.
package enum SHA256Hex {
  private static let lowercaseDigits = Array("0123456789abcdef".utf8)

  package static func string(of data: Data) -> String {
    hexString(SHA256.hash(data: data))
  }

  package static func hexString(_ digest: SHA256.Digest) -> String {
    lowercaseHex(digest)
  }

  /// Encodes arbitrary bytes without routing through C varargs. Keeping the
  /// spelling here lets native-boundary callers share the same memory-safe
  /// lowercase representation as SHA-256 identities.
  package static func lowercaseHex<Bytes: Sequence>(_ bytes: Bytes) -> String
  where Bytes.Element == UInt8 {
    var encoded: [UInt8] = []
    encoded.reserveCapacity(bytes.underestimatedCount * 2)
    for byte in bytes {
      encoded.append(lowercaseDigits[Int(byte >> 4)])
      encoded.append(lowercaseDigits[Int(byte & 0x0f)])
    }
    return String(decoding: encoded, as: UTF8.self)
  }

  /// True exactly for 64 lowercase hexadecimal characters — the closed wire
  /// shape shared by artifact, archive, capability and binding digests.
  package static func isLowercaseSHA256(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
  }
}

/// Factories for the two canonical `JSONEncoder` configurations used for
/// digest input and durable documents. Sites that hash encoder output must
/// take the encoder from here so the byte form (and therefore the digest)
/// cannot drift between call sites. Callers may add further configuration
/// (date strategies etc.) on the returned instance.
package enum CanonicalJSONEncoders {
  /// `[.sortedKeys, .withoutEscapingSlashes]` — the package-wide canonical form.
  package static func canonical() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return encoder
  }

  /// The canonical form plus `.prettyPrinted`, for human-facing durable
  /// documents whose digests are computed over the pretty bytes.
  package static func canonicalPretty() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
    return encoder
  }
}

/// Fast, zero-exception RFC 3339 / ISO-8601 UTC & offset timestamp parser and
/// canonical formatter. Accepts exact internet date-times with optional
/// fractional seconds and `Z` / `±HH:MM` offsets using integer calendar math
/// (Howard Hinnant's civil-to-days formula) so plain timestamps never pay a
/// thrown `ParseStrategyError`.
package enum ISO8601Timestamps {
  private static let plain = Date.ISO8601FormatStyle()
  private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

  package static func parse(_ value: String) -> Date? {
    if let fast = parseFastRFC3339(value) {
      return fast
    }
    // Reject any YYYY-MM-DDTHH:MM:SS-shaped string that failed strict calendar
    // validation (e.g. Feb 29 on non-leap year, month 13, 24:00:00) instead of
    // letting Foundation's ISO8601FormatStyle roll it over to a different date.
    let utf8 = value.utf8
    let count = utf8.count
    guard count >= 17 else { return nil }
    var idx = utf8.startIndex
    var hasT = false
    var dashCount = 0
    var colonCount = 0
    while idx < utf8.endIndex {
      let b = utf8[idx]
      if b == 0x54 || b == 0x74 { hasT = true }
      else if b == 0x2D { dashCount += 1 }
      else if b == 0x3A { colonCount += 1 }
      utf8.formIndex(after: &idx)
    }
    guard hasT, !(dashCount >= 2 && colonCount >= 2) else { return nil }
    return (try? plain.parse(value)) ?? (try? fractional.parse(value))
  }

  package static func parseCanonicalPlain(_ value: String) -> Date? {
    // Canonical plain UTC is exact 20-byte "YYYY-MM-DDTHH:MM:SSZ".
    guard value.utf8.count == 20, value.utf8.last == 0x5A else { return nil }
    return parseFastRFC3339(value)
  }

  package static func string(
    from date: Date,
    includingFractionalSeconds: Bool = false
  ) -> String {
    if includingFractionalSeconds {
      return fractional.format(date)
    }
    return plain.format(date)
  }

  private static func parseFastRFC3339(_ value: String) -> Date? {
    let utf8 = value.utf8
    let count = utf8.count
    // Minimum: "YYYY-MM-DDTHH:MM:SSZ" (20 bytes)
    guard count >= 20 else { return nil }

    let end = utf8.endIndex
    var i = utf8.startIndex
    let y0 = utf8[i]; utf8.formIndex(after: &i)
    let y1 = utf8[i]; utf8.formIndex(after: &i)
    let y2 = utf8[i]; utf8.formIndex(after: &i)
    let y3 = utf8[i]; utf8.formIndex(after: &i)
    let sep1 = utf8[i]; utf8.formIndex(after: &i)
    let m0 = utf8[i]; utf8.formIndex(after: &i)
    let m1 = utf8[i]; utf8.formIndex(after: &i)
    let sep2 = utf8[i]; utf8.formIndex(after: &i)
    let d0 = utf8[i]; utf8.formIndex(after: &i)
    let d1 = utf8[i]; utf8.formIndex(after: &i)
    let sepT = utf8[i]; utf8.formIndex(after: &i)
    let h0 = utf8[i]; utf8.formIndex(after: &i)
    let h1 = utf8[i]; utf8.formIndex(after: &i)
    let sep3 = utf8[i]; utf8.formIndex(after: &i)
    let mi0 = utf8[i]; utf8.formIndex(after: &i)
    let mi1 = utf8[i]; utf8.formIndex(after: &i)
    let sep4 = utf8[i]; utf8.formIndex(after: &i)
    let s0 = utf8[i]; utf8.formIndex(after: &i)
    let s1 = utf8[i]; utf8.formIndex(after: &i)

    guard sep1 == 0x2D, sep2 == 0x2D,
      (sepT == 0x54 || sepT == 0x74),
      sep3 == 0x3A, sep4 == 0x3A
    else { return nil }

    // Unsigned subtraction wraps any non-digit byte to >= 10.
    let dy0 = y0 &- 0x30; let dy1 = y1 &- 0x30; let dy2 = y2 &- 0x30; let dy3 = y3 &- 0x30
    let dm0 = m0 &- 0x30; let dm1 = m1 &- 0x30
    let dd0 = d0 &- 0x30; let dd1 = d1 &- 0x30
    let dh0 = h0 &- 0x30; let dh1 = h1 &- 0x30
    let dmi0 = mi0 &- 0x30; let dmi1 = mi1 &- 0x30
    let ds0 = s0 &- 0x30; let ds1 = s1 &- 0x30

    guard dy0 <= 9, dy1 <= 9, dy2 <= 9, dy3 <= 9,
      dm0 <= 9, dm1 <= 9, dd0 <= 9, dd1 <= 9,
      dh0 <= 9, dh1 <= 9, dmi0 <= 9, dmi1 <= 9,
      ds0 <= 9, ds1 <= 9
    else { return nil }

    let year = Int(dy0) * 1000 + Int(dy1) * 100 + Int(dy2) * 10 + Int(dy3)
    let month = Int(dm0) * 10 + Int(dm1)
    let day = Int(dd0) * 10 + Int(dd1)
    let hour = Int(dh0) * 10 + Int(dh1)
    let minute = Int(dmi0) * 10 + Int(dmi1)
    let second = Int(ds0) * 10 + Int(ds1)

    guard month >= 1, month <= 12,
      hour <= 23, minute <= 59, second <= 59,
      day >= 1, day <= daysInMonth(year: year, month: month)
    else { return nil }

    var fracSeconds: Double = 0
    if i < end, utf8[i] == 0x2E {  // '.'
      utf8.formIndex(after: &i)
      var fracDigits = 0
      var scale = 0.1
      while i < end {
        let d = utf8[i] &- 0x30
        guard d <= 9 else { break }
        if fracDigits < 9 {
          fracSeconds += Double(d) * scale
          scale *= 0.1
        }
        fracDigits += 1
        utf8.formIndex(after: &i)
      }
      guard fracDigits > 0 else { return nil }
    }

    guard i < end else { return nil }
    let tzByte = utf8[i]
    utf8.formIndex(after: &i)
    let tzOffsetSeconds: Int64
    if tzByte == 0x5A || tzByte == 0x7A {  // 'Z' or 'z'
      guard i == end else { return nil }
      tzOffsetSeconds = 0
    } else if tzByte == 0x2B || tzByte == 0x2D {  // '+' or '-'
      guard utf8.distance(from: i, to: end) == 5 else { return nil }
      let th0 = utf8[i] &- 0x30; utf8.formIndex(after: &i)
      let th1 = utf8[i] &- 0x30; utf8.formIndex(after: &i)
      let tzSep = utf8[i]; utf8.formIndex(after: &i)
      let tm0 = utf8[i] &- 0x30; utf8.formIndex(after: &i)
      let tm1 = utf8[i] &- 0x30
      guard tzSep == 0x3A, th0 <= 9, th1 <= 9, tm0 <= 9, tm1 <= 9 else { return nil }
      let tzHour = Int(th0) * 10 + Int(th1)
      let tzMin = Int(tm0) * 10 + Int(tm1)
      guard tzHour <= 23, tzMin <= 59 else { return nil }
      let mag = Int64(tzHour) * 3600 + Int64(tzMin) * 60
      tzOffsetSeconds = tzByte == 0x2B ? mag : -mag
    } else {
      return nil
    }

    let days = daysFromCivil(year: year, month: month, day: day)
    let epochSeconds =
      days * 86_400 + Int64(hour) * 3_600 + Int64(minute) * 60 + Int64(second) - tzOffsetSeconds
    return Date(timeIntervalSince1970: Double(epochSeconds) + fracSeconds)
  }

  private static func isLeapYear(_ year: Int) -> Bool {
    (year % 4 == 0 && year % 100 != 0) || (year % 400 == 0)
  }

  private static func daysInMonth(year: Int, month: Int) -> Int {
    switch month {
    case 1, 3, 5, 7, 8, 10, 12: return 31
    case 4, 6, 9, 11: return 30
    case 2: return isLeapYear(year) ? 29 : 28
    default: return 0
    }
  }

  /// Howard Hinnant's proleptic Gregorian days-since-1970-01-01 formula.
  private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int64 {
    let y = Int64(month <= 2 ? year - 1 : year)
    let era = (y >= 0 ? y : y - 399) / 400
    let yoe = y - era * 400
    let m = Int64(month)
    let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + Int64(day) - 1
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
    return era * 146_097 + doe - 719_468
  }
}
