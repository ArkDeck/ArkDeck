// Resolve an obfuscated ArkTS crash stack back to its original source.
//
// An OpenHarmony `jscrash` fault log carries a `Stacktrace:` block whose frames
// name a compiled unit, a line and a column:
//
//     at anonymous (entry|entry|1.0.0|src/main/ets/h/l.ts:14:1)
//
// With obfuscation enabled that unit name, the property that failed and the
// position are all mangled — the frame above is `CrashProbe.ets:30:16` in the
// source someone can actually open. The build writes `sourceMaps.map`, whose
// top-level keys are exactly those frame units, so the resolution is a lookup
// and a Source Map v3 decode. Nothing here guesses: a frame either has a
// mapping segment that covers it or it is reported unresolved.

import Foundation

public enum JSCrashSymbolizerError: Error, Equatable, Sendable {
  case sourceMapUnreadable(String)
  case dumpUnreadable(String)
}

public enum JSCrashSymbolizer {
  /// Precomputed 128-entry ASCII Base64 lookup table (`-1` = invalid byte).
  private static let base64LUT: [Int8] = {
    var table = [Int8](repeating: -1, count: 128)
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    for (idx, byte) in alphabet.enumerated() {
      table[Int(byte)] = Int8(idx)
    }
    return table
  }()

  /// Frames look like `at <something> (<unit>:<line>:<column>)`.
  static func parseFrame(_ line: String) -> (unit: String, line: Int, column: Int)? {
    guard let open = line.lastIndex(of: "("), let close = line.lastIndex(of: ")"),
      open < close
    else { return nil }
    let inner = line[line.index(after: open)..<close]
    let parts = inner.split(separator: ":", omittingEmptySubsequences: false)
    guard parts.count >= 3, let column = Int(parts[parts.count - 1]),
      let row = Int(parts[parts.count - 2])
    else { return nil }
    let unit = parts[0..<(parts.count - 2)].joined(separator: ":")
    guard !unit.isEmpty else { return nil }
    return (unit, row, column)
  }

  /// Base64 VLQ, as Source Map v3 defines it: six bits per digit, the low bit
  /// of the decoded value is the sign, and the continuation bit says whether
  /// another digit follows. Bounded against shift overflow on untrusted inputs.
  static func decodeVLQ(_ text: Substring) -> [Int]? {
    decodeVLQ(bytes: text.utf8)
  }

  private static func decodeVLQ<S: Sequence>(bytes: S) -> [Int]? where S.Element == UInt8 {
    var values: [Int] = []
    values.reserveCapacity(5)
    var result: Int64 = 0
    var shift = 0
    for byte in bytes {
      guard byte < 128 else { return nil }
      let digit = Int64(base64LUT[Int(byte)])
      guard digit >= 0, shift <= 55 else { return nil }
      let hasContinuation = (digit & 32) != 0
      result |= (digit & 31) << shift
      if hasContinuation {
        shift += 5
        continue
      }
      let negative = (result & 1) == 1
      let magnitude = result >> 1
      values.append(Int(negative ? -magnitude : magnitude))
      result = 0
      shift = 0
    }
    return shift == 0 ? values : nil
  }

  /// How exactly a frame's position could be placed.
  public enum Precision: String, Equatable, Sendable {
    case column
    case line
  }

  private struct DecodedSegment {
    let generatedColumn: Int
    let sourceIndex: Int
    let originalLine: Int
    let originalColumn: Int
  }

  /// Decoded line-indexed table for one source-map unit, enabling O(log S)
  /// lookup across multiple stack frames from the same bundle without
  /// re-decoding the entire mappings string per frame.
  private struct DecodedUnitMappings {
    let sources: [String]
    let rows: [[DecodedSegment]]

    init(mappings: String, sources: [String]) {
      self.sources = sources
      var decodedRows: [[DecodedSegment]] = []
      var sourceIndex = 0
      var originalLine = 0
      var originalColumn = 0
      let utf8 = Array(mappings.utf8)
      let count = utf8.count
      var pos = 0

      // Pre-estimate row count by counting ';'
      var semiCount = 1
      for b in utf8 where b == 0x3B { semiCount += 1 }
      decodedRows.reserveCapacity(semiCount)

      while true {
        var rowSegments: [DecodedSegment] = []
        var generatedColumn = 0
        while pos < count && utf8[pos] != 0x3B {
          if utf8[pos] == 0x2C {
            pos += 1
            continue
          }
          var fields: (Int, Int, Int, Int, Int) = (0, 0, 0, 0, 0)
          var fieldCount = 0
          var valid = true
          while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B {
            var result: Int64 = 0
            var shift = 0
            var completed = false
            while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B {
              let b = utf8[pos]
              pos += 1
              guard b < 128 else { valid = false; break }
              let digit = Int64(JSCrashSymbolizer.base64LUT[Int(b)])
              guard digit >= 0, shift <= 55 else { valid = false; break }
              result |= (digit & 31) << shift
              if (digit & 32) == 0 {
                completed = true
                break
              }
              shift += 5
            }
            guard valid && completed else { valid = false; break }
            let val = Int((result & 1) == 1 ? -(result >> 1) : (result >> 1))
            switch fieldCount {
            case 0: fields.0 = val
            case 1: fields.1 = val
            case 2: fields.2 = val
            case 3: fields.3 = val
            default: break
            }
            fieldCount += 1
          }
          // Skip rest of malformed segment up to ',' or ';'
          while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B { pos += 1 }
          if valid && fieldCount > 0 {
            generatedColumn += fields.0
            if fieldCount >= 4 {
              sourceIndex += fields.1
              originalLine += fields.2
              originalColumn += fields.3
              rowSegments.append(
                DecodedSegment(
                  generatedColumn: generatedColumn,
                  sourceIndex: sourceIndex,
                  originalLine: originalLine,
                  originalColumn: originalColumn))
            }
          }
          if pos < count && utf8[pos] == 0x2C { pos += 1 }
        }
        decodedRows.append(rowSegments)
        if pos >= count { break }
        pos += 1  // skip ';'
      }
      self.rows = decodedRows
    }

    func lookup(line: Int, column: Int) -> (source: String, line: Int, column: Int, precision: Precision)? {
      guard line >= 1, line <= rows.count else { return nil }
      let segments = rows[line - 1]
      guard let first = segments.first else { return nil }
      let targetCol = column - 1
      var covering: DecodedSegment?
      for seg in segments where seg.generatedColumn <= targetCol {
        covering = seg
      }
      let precision: Precision = covering != nil ? .column : .line
      let answer = covering ?? first
      guard answer.sourceIndex >= 0, answer.sourceIndex < sources.count else { return nil }
      return (sources[answer.sourceIndex], answer.originalLine + 1, answer.originalColumn + 1, precision)
    }
  }

  /// The mapping segment covering `column` on `line`, as an original position.
  static func originalPosition(
    mappings: String, sources: [String], line: Int, column: Int
  ) -> (source: String, line: Int, column: Int, precision: Precision)? {
    guard line >= 1 else { return nil }
    let targetRow = line - 1
    let targetCol = column - 1
    var sourceIndex = 0
    var originalLine = 0
    var originalColumn = 0
    var rowNumber = 0
    var covering: (Int, Int, Int)?
    var firstOnLine: (Int, Int, Int)?

    let utf8 = Array(mappings.utf8)
    let count = utf8.count
    var pos = 0

    while rowNumber <= targetRow {
      var generatedColumn = 0
      while pos < count && utf8[pos] != 0x3B {
        if utf8[pos] == 0x2C {
          pos += 1
          continue
        }
        var f0 = 0, f1 = 0, f2 = 0, f3 = 0
        var fieldCount = 0
        var valid = true
        while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B {
          var result: Int64 = 0
          var shift = 0
          var completed = false
          while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B {
            let b = utf8[pos]
            pos += 1
            guard b < 128 else { valid = false; break }
            let digit = Int64(base64LUT[Int(b)])
            guard digit >= 0, shift <= 55 else { valid = false; break }
            result |= (digit & 31) << shift
            if (digit & 32) == 0 {
              completed = true
              break
            }
            shift += 5
          }
          guard valid && completed else { valid = false; break }
          let val = Int((result & 1) == 1 ? -(result >> 1) : (result >> 1))
          switch fieldCount {
          case 0: f0 = val
          case 1: f1 = val
          case 2: f2 = val
          case 3: f3 = val
          default: break
          }
          fieldCount += 1
        }
        while pos < count && utf8[pos] != 0x2C && utf8[pos] != 0x3B { pos += 1 }
        if valid && fieldCount > 0 {
          generatedColumn += f0
          if fieldCount >= 4 {
            sourceIndex += f1
            originalLine += f2
            originalColumn += f3
            if rowNumber == targetRow {
              if firstOnLine == nil {
                firstOnLine = (sourceIndex, originalLine, originalColumn)
              }
              if generatedColumn <= targetCol {
                covering = (sourceIndex, originalLine, originalColumn)
              }
            }
          }
        }
        if pos < count && utf8[pos] == 0x2C { pos += 1 }
      }
      if rowNumber == targetRow { break }
      if pos >= count { return nil }
      pos += 1  // skip ';'
      rowNumber += 1
    }

    let precision: Precision = covering != nil ? .column : .line
    guard let answer = covering ?? firstOnLine, answer.0 >= 0, answer.0 < sources.count
    else { return nil }
    return (sources[answer.0], answer.1 + 1, answer.2 + 1, precision)
  }

  /// Symbolize every frame of the dump's `Stacktrace:` block.
  public static func symbolize(sourceMapData: Data, dumpText: String) throws -> String {
    let object: [String: Any]
    do {
      guard let parsed = try JSONSerialization.jsonObject(with: sourceMapData) as? [String: Any]
      else { throw JSCrashSymbolizerError.sourceMapUnreadable("not a JSON object") }
      object = parsed
    } catch let error as JSCrashSymbolizerError {
      throw error
    } catch {
      throw JSCrashSymbolizerError.sourceMapUnreadable("\(error)")
    }

    var report: [String] = []
    var inStack = false
    var frameCount = 0
    var resolvedCount = 0
    var decodedCache: [String: DecodedUnitMappings] = [:]

    for raw in dumpText.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw)
      if line.hasPrefix("Stacktrace:") {
        inStack = true
        report.append(line)
        continue
      }
      guard inStack else { continue }
      guard line.hasPrefix("    ") || line.hasPrefix("\t") else {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        inStack = false
        continue
      }
      report.append(line)
      frameCount += 1
      guard let frame = parseFrame(line) else {
        report.append("        <unparsed frame>")
        continue
      }
      let decodedUnit: DecodedUnitMappings
      if let cached = decodedCache[frame.unit] {
        decodedUnit = cached
      } else {
        guard let entry = object[frame.unit] as? [String: Any],
          let mappings = entry["mappings"] as? String,
          let sources = entry["sources"] as? [String]
        else {
          report.append("        <unresolved: no mapping for \(frame.unit)>")
          continue
        }
        decodedUnit = DecodedUnitMappings(mappings: mappings, sources: sources)
        decodedCache[frame.unit] = decodedUnit
      }
      guard let position = decodedUnit.lookup(line: frame.line, column: frame.column) else {
        report.append("        <unresolved: line \(frame.line) has no mapping segment>")
        continue
      }
      resolvedCount += 1
      let placed = position.precision == .column ? "" : "  (placed by line)"
      report.append(
        "        -> \(position.source):\(position.line):\(position.column)\(placed)")
    }

    report.append("")
    report.append("frames: \(frameCount)  resolved: \(resolvedCount)")
    return report.joined(separator: "\n") + "\n"
  }
}
