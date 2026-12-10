import Foundation

/// `arkdeck.cli.canonical-json/1` — RFC 8785 JSON Canonicalization Scheme.
///
/// §8.2 pins this so that two implementations of the CLI, in two languages,
/// produce the same bytes for the same value. Foundation's `.sortedKeys` is
/// close enough to read but is not the scheme: it orders keys by Unicode
/// scalar, and JCS orders them by UTF-16 code unit. The two disagree for any
/// key containing a character above the basic plane, because such a character's
/// surrogate pair begins at U+D800 — *below* the U+E000…U+FFFF range that sorts
/// after it by scalar. A digest computed over "close enough" bytes is a digest
/// two implementations will disagree about exactly when the input gets
/// interesting.
///
/// Scope, from §8.2: only a field whose schema declares `sha256-jcs` is hashed
/// over these bytes. Catalog digests, materialized plan hashes, artifact
/// digests and capability/facts digests keep their own accepted
/// canonicalization and travel through the CLI as opaque values — recomputing
/// one here would invent a second identity for something that already has one.
package enum PortableCanonicalJSON {
  package static let version = "arkdeck.cli.canonical-json/1"

  package enum Failure: Error, Equatable {
    /// JCS has no representation for these, and I-JSON does not admit them.
    case nonFiniteNumber
    /// An integer outside the range a binary64 can carry exactly. §8.2 requires
    /// such a field to be a canonical decimal *string* rather than a number, so
    /// that it survives a JavaScript reader.
    case integerBeyondExactRange(String)
    /// A lone surrogate cannot be encoded as UTF-8 and is not valid I-JSON.
    case unpairedSurrogate
  }

  /// The canonical UTF-8 bytes. No BOM, no insignificant whitespace, and no
  /// trailing newline — a frame delimiter is the caller's business and is not
  /// part of the canonical form or of any digest over it.
  package static func canonicalBytes(_ value: JSONValue) throws -> Data {
    var output: [UInt8] = []
    output.reserveCapacity(256)
    try append(value, to: &output)
    return Data(output)
  }

  package static func canonicalString(_ value: JSONValue) throws -> String {
    var output: [UInt8] = []
    output.reserveCapacity(256)
    try append(value, to: &output)
    return String(decoding: output, as: UTF8.self)
  }

  /// Exact canonical UTF-8 byte count without constructing serialized `Data`.
  package static func canonicalByteCount(_ value: JSONValue) throws -> Int {
    switch value {
    case .null: return 4
    case .bool(let flag): return flag ? 4 : 5
    case .integer(let number):
      guard UInt64(number.magnitude) <= exactIntegerLimit else {
        throw Failure.integerBeyondExactRange(String(number))
      }
      return decimalDigitCount(number)
    case .unsignedInteger(let number):
      guard number <= exactIntegerLimit else {
        throw Failure.integerBeyondExactRange(String(number))
      }
      return unsignedDecimalDigitCount(number)
    case .number(let number):
      return try serialize(number).utf8.count
    case .string(let text):
      return try canonicalStringByteCount(text)
    case .array(let items):
      var total = 2 + max(0, items.count - 1)
      for item in items { total += try canonicalByteCount(item) }
      return total
    case .object(let fields):
      var total = 2 + max(0, fields.count - 1)
      for (key, val) in fields {
        total += try canonicalStringByteCount(key) + 1 + (try canonicalByteCount(val))
      }
      return total
    }
  }

  // MARK: Serialization

  private static let hexDigits: [UInt8] = Array("0123456789abcdef".utf8)
  private static let nullBytes: [UInt8] = Array("null".utf8)
  private static let trueBytes: [UInt8] = Array("true".utf8)
  private static let falseBytes: [UInt8] = Array("false".utf8)

  private static func append(_ value: JSONValue, to output: inout [UInt8]) throws {
    switch value {
    case .null:
      output.append(contentsOf: nullBytes)
    case .bool(let flag):
      output.append(contentsOf: flag ? trueBytes : falseBytes)
    case .integer(let number):
      let mag = UInt64(number.magnitude)
      guard mag <= exactIntegerLimit else {
        throw Failure.integerBeyondExactRange(String(number))
      }
      if number < 0 { output.append(0x2D) }
      appendUnsignedDecimal(mag, to: &output)
    case .unsignedInteger(let number):
      guard number <= exactIntegerLimit else {
        throw Failure.integerBeyondExactRange(String(number))
      }
      appendUnsignedDecimal(number, to: &output)
    case .number(let number):
      output.append(contentsOf: try serialize(number).utf8)
    case .string(let text):
      try appendString(text, to: &output)
    case .array(let items):
      output.append(0x5B)  // '['
      var first = true
      for item in items {
        if !first { output.append(0x2C) }
        first = false
        try append(item, to: &output)
      }
      output.append(0x5D)  // ']'
    case .object(let fields):
      output.append(0x7B)  // '{'
      let keys = try sortedKeys(of: fields)
      var first = true
      for key in keys {
        if !first { output.append(0x2C) }
        first = false
        try appendString(key, to: &output)
        output.append(0x3A)  // ':'
        try append(fields[key] ?? .null, to: &output)
      }
      output.append(0x7D)  // '}'
    }
  }

  /// §8.2's exact-integer rule. `9007199254740992` is the first integer a
  /// binary64 cannot distinguish from its neighbour, so emitting it as a JSON
  /// number would hand a JavaScript reader a value one away from the truth.
  /// Refusing is the honest answer; the schema is expected to declare the field
  /// a canonical decimal string instead.
  private static let exactIntegerLimit: UInt64 = 9_007_199_254_740_991

  private static func appendUnsignedDecimal(_ value: UInt64, to output: inout [UInt8]) {
    if value == 0 {
      output.append(0x30)
      return
    }
    var n = value
    var digits: [UInt8] = []
    digits.reserveCapacity(20)
    while n > 0 {
      digits.append(0x30 &+ UInt8(n % 10))
      n /= 10
    }
    for byte in digits.reversed() { output.append(byte) }
  }

  private static func decimalDigitCount(_ value: Int64) -> Int {
    (value < 0 ? 1 : 0) + unsignedDecimalDigitCount(UInt64(value.magnitude))
  }

  private static func unsignedDecimalDigitCount(_ value: UInt64) -> Int {
    if value < 10 { return 1 }
    var n = value
    var c = 0
    while n > 0 {
      c += 1
      n /= 10
    }
    return c
  }

  /// ECMAScript `Number::toString`, which is what JCS specifies for numbers
  /// (RFC 8785 §3.2.2.3). Enforces §8.2's exact-integer limit for all integral
  /// binary64 values below 1e21 (including >= 2^63) and formats `1e-6 <= |x| < 1e21`
  /// in fixed decimal rather than scientific notation.
  package static func serialize(_ number: Double) throws -> String {
    guard number.isFinite else { throw Failure.nonFiniteNumber }
    if number == 0 { return "0" }
    let absNumber = abs(number)
    if number.rounded() == number, absNumber < 1e21 {
      guard absNumber <= Double(exactIntegerLimit), let exact = Int64(exactly: number) else {
        throw Failure.integerBeyondExactRange(String(number))
      }
      return String(exact)
    }
    // Swift's `Double.description` produces the shortest round-trip decimal digits.
    // Convert to exact ECMAScript Number::toString form: fixed for 1e-6 <= |x| < 1e21,
    // exponential with explicit `e+`/`e-` and no leading exponent zeros otherwise.
    let isNegative = number < 0
    let rendered = "\(absNumber)"
    let mantissaSub: Substring
    let expVal: Int
    if let eIdx = rendered.firstIndex(of: "e") ?? rendered.firstIndex(of: "E") {
      mantissaSub = rendered[..<eIdx]
      expVal = Int(rendered[rendered.index(after: eIdx)...]) ?? 0
    } else {
      mantissaSub = rendered[...]
      expVal = 0
    }
    var digits = ""
    var nPos: Int
    if let dot = mantissaSub.firstIndex(of: ".") {
      let intPart = mantissaSub[..<dot]
      let fracPart = mantissaSub[mantissaSub.index(after: dot)...]
      digits = String(intPart) + String(fracPart)
      nPos = intPart.count + expVal
    } else {
      digits = String(mantissaSub)
      nPos = digits.count + expVal
    }
    while digits.first == "0" {
      digits.removeFirst()
      nPos -= 1
    }
    while digits.last == "0" {
      digits.removeLast()
    }
    let k = digits.count
    let body: String
    if k <= nPos && nPos <= 21 {
      body = digits + String(repeating: "0", count: nPos - k)
    } else if 0 < nPos && nPos <= 21 {
      let split = digits.index(digits.startIndex, offsetBy: nPos)
      body = String(digits[..<split]) + "." + String(digits[split...])
    } else if -6 < nPos && nPos <= 0 {
      body = "0." + String(repeating: "0", count: -nPos) + digits
    } else {
      let e = nPos - 1
      let sign = e >= 0 ? "+" : "-"
      if k == 1 {
        body = "\(digits)e\(sign)\(abs(e))"
      } else {
        let second = digits.index(after: digits.startIndex)
        body = "\(digits[digits.startIndex]).\(digits[second...])e\(sign)\(abs(e))"
      }
    }
    return isNegative ? "-\(body)" : body
  }

  /// JCS orders object keys by their UTF-16 code units, not by Unicode scalar,
  /// without allocating intermediate `[UInt16]` arrays per comparison.
  private static func sortedKeys(of fields: [String: JSONValue]) throws -> [String] {
    for key in fields.keys where containsUnpairedSurrogate(key) {
      throw Failure.unpairedSurrogate
    }
    return fields.keys.sorted { left, right in
      left.utf16.lexicographicallyPrecedes(right.utf16)
    }
  }

  private static func containsUnpairedSurrogate(_ text: String) -> Bool {
    text.unicodeScalars.contains { (0xD800...0xDFFF).contains($0.value) }
  }

  private static func canonicalStringByteCount(_ text: String) throws -> Int {
    guard !containsUnpairedSurrogate(text) else { throw Failure.unpairedSurrogate }
    var total = 2  // opening and closing quotes
    for byte in text.utf8 {
      switch byte {
      case 0x22, 0x5C, 0x08, 0x0C, 0x0A, 0x0D, 0x09:
        total += 2
      case 0x00..<0x20:
        total += 6
      default:
        total += 1
      }
    }
    return total
  }

  /// RFC 8785 §3.2.2.2: escape only what JSON requires. Bulk-copies unescaped
  /// UTF-8 runs straight into the byte buffer without per-scalar String concat.
  private static func appendString(_ text: String, to output: inout [UInt8]) throws {
    guard !containsUnpairedSurrogate(text) else { throw Failure.unpairedSurrogate }
    output.append(0x22)  // '"'
    let utf8 = text.utf8
    var runStart = utf8.startIndex
    var cursor = runStart
    while cursor < utf8.endIndex {
      let byte = utf8[cursor]
      if byte < 0x20 || byte == 0x22 || byte == 0x5C {
        if cursor > runStart {
          output.append(contentsOf: utf8[runStart..<cursor])
        }
        switch byte {
        case 0x22:
          output.append(0x5C); output.append(0x22)
        case 0x5C:
          output.append(0x5C); output.append(0x5C)
        case 0x08:
          output.append(0x5C); output.append(0x62)
        case 0x0C:
          output.append(0x5C); output.append(0x66)
        case 0x0A:
          output.append(0x5C); output.append(0x6E)
        case 0x0D:
          output.append(0x5C); output.append(0x72)
        case 0x09:
          output.append(0x5C); output.append(0x74)
        default:
          output.append(0x5C); output.append(0x75)
          output.append(0x30); output.append(0x30)
          output.append(hexDigits[Int(byte >> 4)])
          output.append(hexDigits[Int(byte & 0x0F)])
        }
        cursor = utf8.index(after: cursor)
        runStart = cursor
      } else {
        cursor = utf8.index(after: cursor)
      }
    }
    if runStart < utf8.endIndex {
      output.append(contentsOf: utf8[runStart..<utf8.endIndex])
    }
    output.append(0x22)  // '"'
  }
}
