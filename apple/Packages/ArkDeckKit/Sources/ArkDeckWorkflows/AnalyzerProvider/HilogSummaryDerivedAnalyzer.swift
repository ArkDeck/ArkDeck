import ArkDeckCore
import Darwin
import Foundation

package enum HilogSummaryDerivedAnalyzer {
  package static let analyzerRef = HilogSummaryArtifactContract.analyzerRef
  package static let analyzerVersion = HilogSummaryArtifactContract.analyzerVersion
  package static let maximumInputBytes = HilogSummaryArtifactContract.maximumInputBytes
  package static let maximumOutputBytes = HilogSummaryArtifactContract.maximumOutputBytes
  package static let incompatibleExecutableReason = "analyzer.hilogRequiresCurrentDaemon"

  package static func profile(
    executable: ResolvedExecutable, currentDaemon: ResolvedExecutable
  ) -> AnalyzerProfile? {
    guard executable.sha256 == currentDaemon.sha256 else { return nil }
    return AnalyzerProfile(
      analyzerRef: analyzerRef, analyzerVersion: analyzerVersion,
      executablePath: executable.path, executableSHA256: executable.sha256,
      fixedArguments: ["--summarize-hilog"], timeoutSeconds: 120,
      outputByteBudget: maximumOutputBytes)
  }

  package static func analyzeFile(at path: String) throws -> Data {
    let snapshot = try ArkTraceProfileFileReader.read(
      path: path, maximumByteCount: maximumInputBytes, allowKernelInodeAlias: true)
    return try analyze(snapshot.data)
  }

  /// Zero-allocation byte-level HiLog header analyzer matching the exact grammar:
  /// `^(?:0[1-9]|1[0-2])-(?:0[1-9]|[12][0-9]|3[01])[ \t]+(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]\.[0-9]{3}(?:[0-9]{3}){0,2}[ \t]+[0-9]{1,10}[ \t]+[0-9]{1,10}[ \t]+([DIWEF])[ \t]+[A-Z]?[0-9A-Fa-f]{5,8}/[^\x00-\x1F\x7F]{1,31}:(?:[ \t]|$)`
  package static func analyze(_ bytes: Data) throws -> Data {
    guard bytes.count <= maximumInputBytes else {
      throw DeviceProviderError.unsupportedAction("analyzer.hilogInputLimitExceeded")
    }
    var lines = 0
    var blanks = 0
    var unknown = 0
    var countD = 0
    var countI = 0
    var countW = 0
    var countE = 0
    var countF = 0

    bytes.withUnsafeBytes { rawBuffer in
      guard let base = rawBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
      let total = rawBuffer.count
      var lineStart = 0

      @inline(__always)
      func processLine(start: Int, end: Int) {
        lines += 1
        // Check blank line (only SP, TAB, CR)
        var isBlank = true
        var scan = start
        while scan < end {
          let b = base[scan]
          if b != 0x20 && b != 0x09 && b != 0x0D {
            isBlank = false
            break
          }
          scan += 1
        }
        if isBlank {
          blanks += 1
          return
        }
        // Only the bounded 256-byte prefix participates in header parsing, matching
        // the original capped prefix behavior (trailing CR stripped if within prefix).
        var prefixLen = min(end - start, 256)
        if prefixLen > 0 && base[start + prefixLen - 1] == 0x0D {
          prefixLen -= 1
        }
        if let level = matchHilogLevel(base: base, start: start, length: prefixLen) {
          switch level {
          case 0x44: countD += 1  // 'D'
          case 0x49: countI += 1  // 'I'
          case 0x57: countW += 1  // 'W'
          case 0x45: countE += 1  // 'E'
          case 0x46: countF += 1  // 'F'
          default: unknown += 1
          }
        } else {
          unknown += 1
        }
      }

      while lineStart < total {
        let remaining = total - lineStart
        if let nlPtr = memchr(base + lineStart, 0x0A, remaining) {
          let nlOffset = UnsafePointer(nlPtr.assumingMemoryBound(to: UInt8.self)) - base
          processLine(start: lineStart, end: nlOffset)
          lineStart = nlOffset + 1
        } else {
          processLine(start: lineStart, end: total)
          break
        }
      }
    }

    let levels: [String: Int] = [
      "D": countD, "I": countI, "W": countW, "E": countE, "F": countF,
    ]
    let coverage = HilogSummaryArtifactContract.coverage(lines: lines, blanks: blanks, unknown: unknown)
    return try HilogSummaryAnalysis(
      schemaVersion: "1.0.0", analyzerRef: analyzerRef, analyzerVersion: analyzerVersion,
      scope: "default-hilog-header-lines", redaction: "content-and-identifiers-omitted",
      sourceSHA256: AnalyzerProvider.sha256(bytes), sourceByteCount: bytes.count,
      headerCoverage: coverage, lineCount: lines, blankLineCount: blanks,
      unrecognizedLineCount: unknown, levelCounts: levels
    ).canonicalData()
  }

  @inline(__always)
  private static func isDigit(_ b: UInt8) -> Bool { b >= 0x30 && b <= 0x39 }

  @inline(__always)
  private static func isHex(_ b: UInt8) -> Bool {
    (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x46) || (b >= 0x61 && b <= 0x66)
  }

  @inline(__always)
  private static func isHWS(_ b: UInt8) -> Bool { b == 0x20 || b == 0x09 }

  /// Parses the OpenHarmony default HiLog header prefix and returns the ASCII
  /// level byte (`D`/`I`/`W`/`E`/`F`) or `nil` if unrecognized.
  private static func matchHilogLevel(
    base: UnsafePointer<UInt8>, start: Int, length: Int
  ) -> UInt8? {
    // Minimum valid header length: "01-01 00:00:00.000 1 1 I 00000/a:" = 33 bytes
    guard length >= 33 else { return nil }
    let end = start + length
    var i = start

    // MM (01..12)
    let m0 = base[i], m1 = base[i + 1]
    guard (m0 == 0x30 && m1 >= 0x31 && m1 <= 0x39)
      || (m0 == 0x31 && m1 >= 0x30 && m1 <= 0x32),
      base[i + 2] == 0x2D  // '-'
    else { return nil }

    // DD (01..31)
    let d0 = base[i + 3], d1 = base[i + 4]
    guard (d0 == 0x30 && d1 >= 0x31 && d1 <= 0x39)
      || ((d0 == 0x31 || d0 == 0x32) && isDigit(d1))
      || (d0 == 0x33 && (d1 == 0x30 || d1 == 0x31))
    else { return nil }
    i += 5

    // [ \t]+
    guard i < end && isHWS(base[i]) else { return nil }
    repeat { i += 1 } while i < end && isHWS(base[i])

    // HH:MM:SS.fff(fff){0,2}
    guard i + 12 <= end else { return nil }
    let h0 = base[i], h1 = base[i + 1]
    guard ((h0 == 0x30 || h0 == 0x31) && isDigit(h1))
      || (h0 == 0x32 && h1 >= 0x30 && h1 <= 0x33),
      base[i + 2] == 0x3A,
      base[i + 3] >= 0x30 && base[i + 3] <= 0x35 && isDigit(base[i + 4]),
      base[i + 5] == 0x3A,
      base[i + 6] >= 0x30 && base[i + 6] <= 0x35 && isDigit(base[i + 7]),
      base[i + 8] == 0x2E,
      isDigit(base[i + 9]) && isDigit(base[i + 10]) && isDigit(base[i + 11])
    else { return nil }
    i += 12
    var fracExtra = 0
    while i < end && isDigit(base[i]) && fracExtra < 7 {
      fracExtra += 1
      i += 1
    }
    guard fracExtra == 0 || fracExtra == 3 || fracExtra == 6 else { return nil }

    // [ \t]+ PID(1..10 digits)
    guard i < end && isHWS(base[i]) else { return nil }
    repeat { i += 1 } while i < end && isHWS(base[i])
    let pidStart = i
    while i < end && isDigit(base[i]) { i += 1 }
    let pidLen = i - pidStart
    guard pidLen >= 1 && pidLen <= 10 else { return nil }

    // [ \t]+ TID(1..10 digits)
    guard i < end && isHWS(base[i]) else { return nil }
    repeat { i += 1 } while i < end && isHWS(base[i])
    let tidStart = i
    while i < end && isDigit(base[i]) { i += 1 }
    let tidLen = i - tidStart
    guard tidLen >= 1 && tidLen <= 10 else { return nil }

    // [ \t]+ ([DIWEF])
    guard i < end && isHWS(base[i]) else { return nil }
    repeat { i += 1 } while i < end && isHWS(base[i])
    guard i < end else { return nil }
    let level = base[i]
    guard level == 0x44 || level == 0x49 || level == 0x57 || level == 0x45 || level == 0x46 else {
      return nil
    }
    i += 1

    // [ \t]+ [A-Z]?[0-9A-Fa-f]{5,8}/
    guard i < end && isHWS(base[i]) else { return nil }
    repeat { i += 1 } while i < end && isHWS(base[i])
    let domainStart = i
    while i < end && base[i] != 0x2F { i += 1 }  // '/'
    guard i < end else { return nil }
    let domainLen = i - domainStart
    guard domainLen >= 5 && domainLen <= 9 else { return nil }
    var hexStart = domainStart
    if base[domainStart] >= 0x41 && base[domainStart] <= 0x5A {
      // Optional uppercase type prefix: either hex [A-F] counts as part of 5..8 hex digits
      // or as the single optional [A-Z] prefix when domainLen >= 6 (or when non-hex [G-Z]).
      if domainLen > 8 || base[domainStart] > 0x46 {
        hexStart += 1
      } else if domainLen >= 6 {
        // Still valid either way if all remaining are hex; if domainStart is A-F and domainLen in 6..8,
        // all bytes are hex whether or not prefix matched.
      }
    }
    let hexLen = i - hexStart
    guard hexLen >= 5 && hexLen <= 8 else { return nil }
    var hPos = hexStart
    while hPos < i {
      guard isHex(base[hPos]) else { return nil }
      hPos += 1
    }
    i += 1  // skip '/'

    // Tag: [^\x00-\x1F\x7F]{1,31}:(?:[ \t]|$)
    // Regex `.` / `[^...]` matches UTF-16 code units (or Unicode scalars); match greedy up to
    // the last ':' within 1..31 UTF-16 units where ':' is followed by SP/TAB/end.
    var tagUnits = 0
    var matchedEnd = false
    while i < end {
      let b = base[i]
      if b < 0x20 || b == 0x7F { break }
      if b == 0x3A {  // ':'
        if tagUnits >= 1 && tagUnits <= 31 {
          let afterColon = i + 1
          if afterColon == end || isHWS(base[afterColon]) {
            matchedEnd = true
            break
          }
        }
      }
      if b < 0x80 {
        tagUnits += 1
        i += 1
      } else {
        // Decode UTF-8 sequence to count UTF-16 code units accurately (handles multibyte tags).
        let seqLen: Int
        let utf16Cost: Int
        if (b & 0xE0) == 0xC0 {
          seqLen = 2; utf16Cost = 1
        } else if (b & 0xF0) == 0xE0 {
          seqLen = 3; utf16Cost = 1
        } else if (b & 0xF8) == 0xF0 {
          seqLen = 4; utf16Cost = 2
        } else {
          // Invalid UTF-8 byte decodes as U+FFFD replacement char (1 UTF-16 unit) in String(decoding:as:UTF8.self)
          seqLen = 1; utf16Cost = 1
        }
        tagUnits += utf16Cost
        i = min(end, i + seqLen)
      }
      if tagUnits > 31 { break }
    }
    return matchedEnd ? level : nil
  }

  package static func validate(_ bytes: Data, invocation: AnalyzerInvocation) -> Bool {
    guard invocation.analyzerRef == analyzerRef, invocation.analyzerVersion == analyzerVersion else {
      return false
    }
    return validateReport(
      bytes, sourceSHA256: invocation.sourceSHA256, sourceByteCount: invocation.sourceByteCount)
  }

  package static func validateReport(
    _ bytes: Data, sourceSHA256: String, sourceByteCount: Int
  ) -> Bool {
    HilogSummaryArtifactContract.validateReport(
      bytes, sourceSHA256: sourceSHA256, sourceByteCount: sourceByteCount)
  }
}
