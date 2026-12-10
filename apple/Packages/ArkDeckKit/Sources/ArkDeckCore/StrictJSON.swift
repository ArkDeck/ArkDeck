import Foundation

package enum StrictJSONError: Error, Equatable, Sendable {
  case duplicateMemberName(path: String)
  case malformed(String)
}

package struct StrictJSONDuplicateValidator {
  private enum PathSegment {
    case key(String)
    case index(Int)
  }

  private let bytes: [UInt8]
  private var index = 0
  private var pathStack: [PathSegment] = []

  package init(data: Data) {
    self.bytes = Array(data)
  }

  package mutating func validate() throws {
    skipWhitespace()
    try validateValue(depth: 0)
    skipWhitespace()
    guard index == bytes.count else {
      throw StrictJSONError.malformed("unexpected trailing data at byte offset \(index)")
    }
  }

  /// Single-pass strict RFC 8259 parse + duplicate-member-name validation
  /// producing a `JSONValue` directly without Foundation `JSONDecoder` overhead.
  package static func parseValue(data: Data) throws -> JSONValue {
    var parser = StrictJSONDuplicateValidator(data: data)
    return try parser.parseRootValue()
  }

  package mutating func parseRootValue() throws -> JSONValue {
    skipWhitespace()
    let value = try parseValue(depth: 0)
    skipWhitespace()
    guard index == bytes.count else {
      throw StrictJSONError.malformed("unexpected trailing data at byte offset \(index)")
    }
    return value
  }

  private func formattedDuplicatePath(endingWith name: String) -> String {
    var path = "$"
    for segment in pathStack {
      switch segment {
      case .key(let key):
        path += ".\(key)"
      case .index(let element):
        path += "[\(element)]"
      }
    }
    path += ".\(name)"
    return path
  }

  // MARK: - Validate-only pass (skips value allocations for strings/numbers/arrays)

  private mutating func validateValue(depth: Int) throws {
    guard depth <= 256, index < bytes.count else {
      throw StrictJSONError.malformed(
        depth > 256 ? "JSON nesting exceeds 256 levels" : "missing JSON value")
    }
    switch bytes[index] {
    case 0x7B:  // '{'
      try validateObject(depth: depth)
    case 0x5B:  // '['
      try validateArray(depth: depth)
    case 0x22:  // '"'
      try skipAndValidateString()
    case 0x2D, 0x30...0x39:  // '-', '0'...'9'
      _ = try scanNumber()
    case 0x74:  // 't'
      try consumeTrue()
    case 0x66:  // 'f'
      try consumeFalse()
    case 0x6E:  // 'n'
      try consumeNull()
    default:
      throw StrictJSONError.malformed("unexpected byte at byte offset \(index)")
    }
  }

  private mutating func validateObject(depth: Int) throws {
    index += 1  // '{'
    skipWhitespace()
    if index < bytes.count, bytes[index] == 0x7D {
      index += 1
      return
    }
    var names: Set<String> = []
    while true {
      guard index < bytes.count, bytes[index] == 0x22 else {
        throw StrictJSONError.malformed("object member name must be a string")
      }
      let name = try decodeString()
      guard names.insert(name).inserted else {
        throw StrictJSONError.duplicateMemberName(path: formattedDuplicatePath(endingWith: name))
      }
      skipWhitespace()
      guard index < bytes.count, bytes[index] == 0x3A else {
        throw StrictJSONError.malformed("expected colon after member name at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
      pathStack.append(.key(name))
      try validateValue(depth: depth + 1)
      pathStack.removeLast()
      skipWhitespace()
      guard index < bytes.count else {
        throw StrictJSONError.malformed("expected comma between object members at byte offset \(index)")
      }
      let next = bytes[index]
      if next == 0x7D {
        index += 1
        return
      }
      guard next == 0x2C else {
        throw StrictJSONError.malformed("expected comma between object members at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
    }
  }

  private mutating func validateArray(depth: Int) throws {
    index += 1  // '['
    skipWhitespace()
    if index < bytes.count, bytes[index] == 0x5D {
      index += 1
      return
    }
    var elementIndex = 0
    while true {
      pathStack.append(.index(elementIndex))
      try validateValue(depth: depth + 1)
      pathStack.removeLast()
      elementIndex += 1
      skipWhitespace()
      guard index < bytes.count else {
        throw StrictJSONError.malformed("expected comma between array elements at byte offset \(index)")
      }
      let next = bytes[index]
      if next == 0x5D {
        index += 1
        return
      }
      guard next == 0x2C else {
        throw StrictJSONError.malformed("expected comma between array elements at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
    }
  }

  // MARK: - Single-pass JSONValue construction

  private mutating func parseValue(depth: Int) throws -> JSONValue {
    guard depth <= 256, index < bytes.count else {
      throw StrictJSONError.malformed(
        depth > 256 ? "JSON nesting exceeds 256 levels" : "missing JSON value")
    }
    switch bytes[index] {
    case 0x7B:  // '{'
      return .object(try parseObject(depth: depth))
    case 0x5B:  // '['
      return .array(try parseArray(depth: depth))
    case 0x22:  // '"'
      return .string(try decodeString())
    case 0x2D, 0x30...0x39:  // '-', '0'...'9'
      return try parseNumberValue()
    case 0x74:  // 't'
      try consumeTrue()
      return .bool(true)
    case 0x66:  // 'f'
      try consumeFalse()
      return .bool(false)
    case 0x6E:  // 'n'
      try consumeNull()
      return .null
    default:
      throw StrictJSONError.malformed("unexpected byte at byte offset \(index)")
    }
  }

  private mutating func parseObject(depth: Int) throws -> [String: JSONValue] {
    index += 1  // '{'
    skipWhitespace()
    if index < bytes.count, bytes[index] == 0x7D {
      index += 1
      return [:]
    }
    var result: [String: JSONValue] = [:]
    while true {
      guard index < bytes.count, bytes[index] == 0x22 else {
        throw StrictJSONError.malformed("object member name must be a string")
      }
      let name = try decodeString()
      if result[name] != nil {
        throw StrictJSONError.duplicateMemberName(path: formattedDuplicatePath(endingWith: name))
      }
      skipWhitespace()
      guard index < bytes.count, bytes[index] == 0x3A else {
        throw StrictJSONError.malformed("expected colon after member name at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
      pathStack.append(.key(name))
      let value = try parseValue(depth: depth + 1)
      pathStack.removeLast()
      result[name] = value
      skipWhitespace()
      guard index < bytes.count else {
        throw StrictJSONError.malformed("expected comma between object members at byte offset \(index)")
      }
      let next = bytes[index]
      if next == 0x7D {
        index += 1
        return result
      }
      guard next == 0x2C else {
        throw StrictJSONError.malformed("expected comma between object members at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
    }
  }

  private mutating func parseArray(depth: Int) throws -> [JSONValue] {
    index += 1  // '['
    skipWhitespace()
    if index < bytes.count, bytes[index] == 0x5D {
      index += 1
      return []
    }
    var result: [JSONValue] = []
    var elementIndex = 0
    while true {
      pathStack.append(.index(elementIndex))
      result.append(try parseValue(depth: depth + 1))
      pathStack.removeLast()
      elementIndex += 1
      skipWhitespace()
      guard index < bytes.count else {
        throw StrictJSONError.malformed("expected comma between array elements at byte offset \(index)")
      }
      let next = bytes[index]
      if next == 0x5D {
        index += 1
        return result
      }
      guard next == 0x2C else {
        throw StrictJSONError.malformed("expected comma between array elements at byte offset \(index)")
      }
      index += 1
      skipWhitespace()
    }
  }

  // MARK: - Fast UTF-8 String Scanner & Decoder

  private mutating func skipAndValidateString() throws {
    index += 1  // '"'
    let count = bytes.count
    var hasNonASCII = false
    let contentStart = index
    while index < count {
      let byte = bytes[index]
      if byte == 0x22 {  // '"'
        let contentEnd = index
        index += 1
        if hasNonASCII, !Self.isValidUTF8(bytes[contentStart..<contentEnd]) {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        return
      }
      if byte == 0x5C {  // '\\'
        if hasNonASCII, !Self.isValidUTF8(bytes[contentStart..<index]) {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        try skipRemainingEscapedString()
        return
      }
      if byte < 0x20 {
        throw StrictJSONError.malformed("unescaped control character in JSON string")
      }
      if byte >= 0x80 { hasNonASCII = true }
      index += 1
    }
    throw StrictJSONError.malformed("unterminated JSON string")
  }

  private mutating func skipRemainingEscapedString() throws {
    let count = bytes.count
    var segStart = index
    var segNonASCII = false
    while index < count {
      let byte = bytes[index]
      if byte == 0x22 {  // '"'
        if segNonASCII, !Self.isValidUTF8(bytes[segStart..<index]) {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        index += 1
        return
      }
      if byte == 0x5C {  // '\\'
        if segNonASCII, !Self.isValidUTF8(bytes[segStart..<index]) {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        _ = try decodeEscapeScalar()
        segStart = index
        segNonASCII = false
        continue
      }
      if byte < 0x20 {
        throw StrictJSONError.malformed("unescaped control character in JSON string")
      }
      if byte >= 0x80 { segNonASCII = true }
      index += 1
    }
    throw StrictJSONError.malformed("unterminated JSON string")
  }

  private mutating func decodeString() throws -> String {
    index += 1  // '"'
    let count = bytes.count
    let contentStart = index
    var hasNonASCII = false
    while index < count {
      let byte = bytes[index]
      if byte == 0x22 {  // '"'
        let slice = bytes[contentStart..<index]
        index += 1
        if !hasNonASCII {
          return String(decoding: slice, as: UTF8.self)
        }
        guard let decoded = String(bytes: slice, encoding: .utf8) else {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        return decoded
      }
      if byte == 0x5C {  // '\\'
        return try decodeEscapedString(prefixStart: contentStart, prefixNonASCII: hasNonASCII)
      }
      if byte < 0x20 {
        throw StrictJSONError.malformed("unescaped control character in JSON string")
      }
      if byte >= 0x80 { hasNonASCII = true }
      index += 1
    }
    throw StrictJSONError.malformed("unterminated JSON string")
  }

  private mutating func decodeEscapedString(
    prefixStart: Int, prefixNonASCII: Bool
  ) throws -> String {
    let count = bytes.count
    var buffer: [UInt8] = []
    if index > prefixStart {
      if prefixNonASCII, !Self.isValidUTF8(bytes[prefixStart..<index]) {
        throw StrictJSONError.malformed("invalid JSON string")
      }
      buffer.append(contentsOf: bytes[prefixStart..<index])
    }
    var segStart = index
    var segNonASCII = false
    while index < count {
      let byte = bytes[index]
      if byte == 0x22 {  // '"'
        if index > segStart {
          if segNonASCII, !Self.isValidUTF8(bytes[segStart..<index]) {
            throw StrictJSONError.malformed("invalid JSON string")
          }
          buffer.append(contentsOf: bytes[segStart..<index])
        }
        index += 1
        return String(decoding: buffer, as: UTF8.self)
      }
      if byte == 0x5C {  // '\\'
        if index > segStart {
          if segNonASCII, !Self.isValidUTF8(bytes[segStart..<index]) {
            throw StrictJSONError.malformed("invalid JSON string")
          }
          buffer.append(contentsOf: bytes[segStart..<index])
        }
        let scalar = try decodeEscapeScalar()
        for utf8Byte in scalar.utf8 { buffer.append(utf8Byte) }
        segStart = index
        segNonASCII = false
        continue
      }
      if byte < 0x20 {
        throw StrictJSONError.malformed("unescaped control character in JSON string")
      }
      if byte >= 0x80 { segNonASCII = true }
      index += 1
    }
    throw StrictJSONError.malformed("unterminated JSON string")
  }

  private mutating func decodeEscapeScalar() throws -> Unicode.Scalar {
    index += 1  // '\\'
    guard index < bytes.count else {
      throw StrictJSONError.malformed("unterminated JSON escape")
    }
    let escaped = bytes[index]
    index += 1
    switch escaped {
    case 0x22: return "\""
    case 0x5C: return "\\"
    case 0x2F: return "/"
    case 0x62: return "\u{08}"
    case 0x66: return "\u{0C}"
    case 0x6E: return "\n"
    case 0x72: return "\r"
    case 0x74: return "\t"
    case 0x75:  // 'u'
      let codeUnit = try parseHex4()
      if (0xD800...0xDBFF).contains(codeUnit) {
        guard index + 2 <= bytes.count, bytes[index] == 0x5C, bytes[index + 1] == 0x75 else {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        index += 2
        let low = try parseHex4()
        guard (0xDC00...0xDFFF).contains(low) else {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        let combined = 0x10000 + ((codeUnit - 0xD800) << 10) + (low - 0xDC00)
        guard let scalar = Unicode.Scalar(combined) else {
          throw StrictJSONError.malformed("invalid JSON string")
        }
        return scalar
      }
      if (0xDC00...0xDFFF).contains(codeUnit) {
        throw StrictJSONError.malformed("invalid JSON string")
      }
      guard let scalar = Unicode.Scalar(codeUnit) else {
        throw StrictJSONError.malformed("invalid JSON string")
      }
      return scalar
    default:
      throw StrictJSONError.malformed("invalid JSON escape")
    }
  }

  private mutating func parseHex4() throws -> UInt32 {
    guard index + 4 <= bytes.count else {
      throw StrictJSONError.malformed("invalid Unicode escape")
    }
    var value: UInt32 = 0
    for _ in 0..<4 {
      let byte = bytes[index]
      index += 1
      let nibble: UInt32
      if byte >= 0x30 && byte <= 0x39 {
        nibble = UInt32(byte - 0x30)
      } else if byte >= 0x61 && byte <= 0x66 {
        nibble = UInt32(byte - 0x61 + 10)
      } else if byte >= 0x41 && byte <= 0x46 {
        nibble = UInt32(byte - 0x41 + 10)
      } else {
        throw StrictJSONError.malformed("invalid Unicode escape")
      }
      value = (value << 4) | nibble
    }
    return value
  }

  private static func isValidUTF8(_ slice: ArraySlice<UInt8>) -> Bool {
    String(bytes: slice, encoding: .utf8) != nil
  }

  // MARK: - Literals & Numbers

  private mutating func consumeTrue() throws {
    guard index + 4 <= bytes.count,
      bytes[index + 1] == 0x72, bytes[index + 2] == 0x75, bytes[index + 3] == 0x65
    else { throw StrictJSONError.malformed("invalid JSON literal") }
    index += 4
  }

  private mutating func consumeFalse() throws {
    guard index + 5 <= bytes.count,
      bytes[index + 1] == 0x61, bytes[index + 2] == 0x6C,
      bytes[index + 3] == 0x73, bytes[index + 4] == 0x65
    else { throw StrictJSONError.malformed("invalid JSON literal") }
    index += 5
  }

  private mutating func consumeNull() throws {
    guard index + 4 <= bytes.count,
      bytes[index + 1] == 0x75, bytes[index + 2] == 0x6C, bytes[index + 3] == 0x6C
    else { throw StrictJSONError.malformed("invalid JSON literal") }
    index += 4
  }

  /// Scans an RFC 8259 number and returns `(start, end, isNegative, isFloat)`.
  private mutating func scanNumber() throws -> (Int, Int, Bool, Bool) {
    let start = index
    let count = bytes.count
    var isNegative = false
    if bytes[index] == 0x2D {
      isNegative = true
      index += 1
      guard index < count else {
        throw StrictJSONError.malformed("minus must be followed by a number")
      }
    }
    if bytes[index] == 0x30 {
      index += 1
      if index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 {
        throw StrictJSONError.malformed("leading zero in JSON number")
      }
    } else {
      guard bytes[index] >= 0x31 && bytes[index] <= 0x39 else {
        throw StrictJSONError.malformed("invalid JSON integer")
      }
      index += 1
      while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
    }
    var isFloat = false
    if index < count, bytes[index] == 0x2E {
      isFloat = true
      index += 1
      guard index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 else {
        throw StrictJSONError.malformed("fraction requires a digit")
      }
      index += 1
      while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
    }
    if index < count, bytes[index] == 0x65 || bytes[index] == 0x45 {
      isFloat = true
      index += 1
      if index < count, bytes[index] == 0x2B || bytes[index] == 0x2D { index += 1 }
      guard index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 else {
        throw StrictJSONError.malformed("exponent requires a digit")
      }
      index += 1
      while index < count, bytes[index] >= 0x30 && bytes[index] <= 0x39 { index += 1 }
    }
    return (start, index, isNegative, isFloat)
  }

  private mutating func parseNumberValue() throws -> JSONValue {
    let (start, end, isNegative, isFloat) = try scanNumber()
    if !isFloat {
      // Fast pure-integer path without String allocation
      let digitStart = isNegative ? start + 1 : start
      var acc: UInt64 = 0
      var overflow = false
      for pos in digitStart..<end {
        let digit = UInt64(bytes[pos] - 0x30)
        let (mul, o1) = acc.multipliedReportingOverflow(by: 10)
        let (sum, o2) = mul.addingReportingOverflow(digit)
        if o1 || o2 {
          overflow = true
          break
        }
        acc = sum
      }
      if !overflow {
        if isNegative {
          if acc <= UInt64(Int64.max) {
            return .integer(-Int64(acc))
          } else if acc == UInt64(Int64.max) + 1 {
            return .integer(Int64.min)
          }
        } else {
          if acc <= UInt64(Int64.max) {
            return .integer(Int64(acc))
          }
          return .unsignedInteger(acc)
        }
      }
    }
    let text = String(decoding: bytes[start..<end], as: UTF8.self)
    guard let doubleVal = Double(text), doubleVal.isFinite else {
      throw StrictJSONError.malformed("invalid JSON number")
    }
    if let i64 = Int64(exactly: doubleVal) {
      return .integer(i64)
    }
    if let u64 = UInt64(exactly: doubleVal) {
      return .unsignedInteger(u64)
    }
    return .number(doubleVal)
  }

  private mutating func skipWhitespace() {
    let count = bytes.count
    while index < count {
      let b = bytes[index]
      if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D {
        index += 1
      } else {
        break
      }
    }
  }
}
