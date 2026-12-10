import Foundation
import XCTest

/// Deterministic 64-bit SplitMix64 PRNG for reproducible property-based tests.
struct PBTRNG: Sendable {
  private var state: UInt64

  init(seed: UInt64) {
    self.state = seed
  }

  mutating func nextUInt64() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }

  mutating func nextInt(in range: ClosedRange<Int>) -> Int {
    let span = UInt64(bitPattern: Int64(range.upperBound) &- Int64(range.lowerBound))
    if span == UInt64.max {
      return Int(truncatingIfNeeded: nextUInt64())
    }
    let offset = nextUInt64() % (span &+ 1)
    return Int(Int64(range.lowerBound) &+ Int64(bitPattern: offset))
  }

  mutating func nextBool() -> Bool {
    (nextUInt64() & 1) == 1
  }

  mutating func nextDoubleUnit() -> Double {
    Double(nextUInt64() >> 11) / Double(1 << 53)
  }
}

/// Hedgehog-style lazy Rose Tree for integrated shrinking: every generator
/// combinator preserves structural invariants automatically during shrinking.
struct RoseTree<Value> {
  let value: Value
  let children: () -> [RoseTree<Value>]

  init(_ value: Value, children: @escaping () -> [RoseTree<Value>] = { [] }) {
    self.value = value
    self.children = children
  }

  func map<U>(_ transform: @escaping (Value) -> U) -> RoseTree<U> {
    RoseTree<U>(transform(value)) {
      self.children().map { $0.map(transform) }
    }
  }

  func flatMap<U>(_ transform: @escaping (Value) -> RoseTree<U>) -> RoseTree<U> {
    let inner = transform(value)
    return RoseTree<U>(inner.value) {
      let outerShrinks = self.children().map { $0.flatMap(transform) }
      return outerShrinks + inner.children()
    }
  }
}

/// Composable property-based generator with built-in integrated shrinking.
struct Gen<Value> {
  let run: (inout PBTRNG, Int) -> RoseTree<Value>

  func map<U>(_ transform: @escaping (Value) -> U) -> Gen<U> {
    Gen<U> { rng, size in
      self.run(&rng, size).map(transform)
    }
  }

  func flatMap<U>(_ transform: @escaping (Value) -> Gen<U>) -> Gen<U> {
    Gen<U> { rng, size in
      let seed = rng.nextUInt64()
      return self.run(&rng, size).flatMap { val in
        var sub = PBTRNG(seed: seed)
        return transform(val).run(&sub, size)
      }
    }
  }

  static func pure(_ value: Value) -> Gen<Value> {
    Gen { _, _ in RoseTree(value) }
  }

  static func int(in range: ClosedRange<Int>) -> Gen<Int> {
    Gen<Int> { rng, _ in
      let v = rng.nextInt(in: range)
      return shrinkInt(v, target: range.contains(0) ? 0 : range.lowerBound, in: range)
    }
  }

  static func bool() -> Gen<Bool> {
    Gen<Bool> { rng, _ in
      let v = rng.nextBool()
      return RoseTree(v) { v ? [RoseTree(false)] : [] }
    }
  }

  static func element(of choices: [Value]) -> Gen<Value> {
    precondition(!choices.isEmpty)
    return Gen<Int>.int(in: 0...(choices.count - 1)).map { choices[$0] }
  }

  static func oneOf(_ generators: [Gen<Value>]) -> Gen<Value> {
    precondition(!generators.isEmpty)
    return Gen<Int>.int(in: 0...(generators.count - 1)).flatMap { generators[$0] }
  }

  static func array(of element: Gen<Value>, count range: ClosedRange<Int>) -> Gen<[Value]> {
    Gen<[Value]> { rng, size in
      let count = rng.nextInt(in: range)
      var trees: [RoseTree<Value>] = []
      trees.reserveCapacity(count)
      for _ in 0..<count {
        trees.append(element.run(&rng, max(1, size - 1)))
      }
      return shrinkArray(trees, minCount: range.lowerBound)
    }
  }

  static func bytes(count range: ClosedRange<Int>) -> Gen<[UInt8]> {
    Gen<[UInt8]> { rng, _ in
      let count = rng.nextInt(in: range)
      var buf: [UInt8] = []
      buf.reserveCapacity(count)
      for _ in 0..<count {
        buf.append(UInt8(truncatingIfNeeded: rng.nextUInt64()))
      }
      return shrinkByteArray(buf, minCount: range.lowerBound)
    }
  }

  static func asciiString(
    count range: ClosedRange<Int>,
    alphabet: [UInt8] = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_./:".utf8)
  ) -> Gen<String> {
    Gen<String> { rng, _ in
      let count = rng.nextInt(in: range)
      var buf: [UInt8] = []
      buf.reserveCapacity(count)
      for _ in 0..<count {
        buf.append(alphabet[rng.nextInt(in: 0...(alphabet.count - 1))])
      }
      return shrinkByteArray(buf, minCount: range.lowerBound).map {
        String(decoding: $0, as: UTF8.self)
      }
    }
  }

  static func hexString(length: Int, uppercase: Bool = false) -> Gen<String> {
    let digits = Array((uppercase ? "0123456789ABCDEF" : "0123456789abcdef").utf8)
    return asciiString(count: length...length, alphabet: digits)
  }

  static func unicodeString(count range: ClosedRange<Int>) -> Gen<String> {
    let pool: [String] = [
      "a", "Z", "0", "/", "\\", "\"", "\n", "\r", "\t", " ", ":", ".", "-", "_",
      "é", "e\u{0301}", "中", "文", "😀", "👨‍👩‍👧‍👦", "\u{E000}", "\u{FF00}", "\u{1F600}",
    ]
    return Gen<String>.array(of: .element(of: pool), count: range).map { $0.joined() }
  }

  static func zip<A, B>(_ a: Gen<A>, _ b: Gen<B>) -> Gen<(A, B)> {
    a.flatMap { av in b.map { bv in (av, bv) } }
  }

  static func zip<A, B, C>(_ a: Gen<A>, _ b: Gen<B>, _ c: Gen<C>) -> Gen<(A, B, C)> {
    a.flatMap { av in b.flatMap { bv in c.map { cv in (av, bv, cv) } } }
  }

  // MARK: - Shrink Helpers

  private static func shrinkInt(_ value: Int, target: Int, in range: ClosedRange<Int>) -> RoseTree<Int> {
    RoseTree(value) {
      guard value != target else { return [] }
      var candidates: [Int] = []
      if range.contains(target) { candidates.append(target) }
      var diff = value - target
      while diff != 0 {
        let next = value - (diff / 2)
        if next != value && range.contains(next) && !candidates.contains(next) {
          candidates.append(next)
        }
        diff /= 2
      }
      return candidates.map { shrinkInt($0, target: target, in: range) }
    }
  }

  private static func shrinkArray<T>(_ items: [RoseTree<T>], minCount: Int) -> RoseTree<[T]> {
    RoseTree(items.map(\.value)) {
      var out: [RoseTree<[T]>] = []
      if items.count > minCount {
        let half = max(minCount, items.count / 2)
        if half < items.count {
          out.append(shrinkArray(Array(items.prefix(half)), minCount: minCount))
          out.append(shrinkArray(Array(items.suffix(half)), minCount: minCount))
        }
        for i in items.indices {
          var dropped = items
          dropped.remove(at: i)
          out.append(shrinkArray(dropped, minCount: minCount))
        }
      }
      for i in items.indices {
        for shrunkChild in items[i].children().prefix(3) {
          var replaced = items
          replaced[i] = shrunkChild
          out.append(shrinkArray(replaced, minCount: minCount))
        }
      }
      return out
    }
  }

  private static func shrinkByteArray(_ bytes: [UInt8], minCount: Int) -> RoseTree<[UInt8]> {
    RoseTree(bytes) {
      var out: [RoseTree<[UInt8]>] = []
      if bytes.count > minCount {
        let half = max(minCount, bytes.count / 2)
        if half < bytes.count {
          out.append(shrinkByteArray(Array(bytes.prefix(half)), minCount: minCount))
          out.append(shrinkByteArray(Array(bytes.suffix(half)), minCount: minCount))
        }
        if bytes.count - 1 >= minCount {
          out.append(shrinkByteArray(Array(bytes.dropLast()), minCount: minCount))
          out.append(shrinkByteArray(Array(bytes.dropFirst()), minCount: minCount))
        }
      }
      return out
    }
  }
}

/// Property-Based Testing runner with pinned regression edge cases, reproducible
/// seeding (`ARKDECK_PBT_SEED`), Rose-Tree shrinking, and stateful delta-debugging.
enum PBT {
  static var defaultSeed: UInt64 {
    if let raw = ProcessInfo.processInfo.environment["ARKDECK_PBT_SEED"],
      let parsed = UInt64(raw)
    {
      return parsed
    }
    return 0xA4CD_EC40_2026_0001
  }

  struct PropertyFailure: Error, CustomStringConvertible {
    let reason: String
    var description: String { reason }
  }

  static func check(_ condition: Bool, _ message: @autoclosure () -> String = "property violated") throws {
    if !condition {
      throw PropertyFailure(reason: message())
    }
  }

  static func forAll<T>(
    _ name: String,
    generator: Gen<T>,
    trials: Int = 100,
    seed: UInt64? = nil,
    maxShrinks: Int = 200,
    edgeCases: [T] = [],
    file: StaticString = #filePath,
    line: UInt = #line,
    property: (T) throws -> Void
  ) {
    // 1. Always execute pinned historical regression edge cases first.
    for (idx, edge) in edgeCases.enumerated() {
      do {
        try property(edge)
      } catch {
        XCTFail(
          "[\(name)] pinned edge case #\(idx) failed: \(error)\n  input: \(edge)",
          file: file, line: line)
        return
      }
    }

    // 2. Execute deterministic randomized trials with integrated shrinking.
    let activeSeed = seed ?? (defaultSeed ^ fnv1a64(name))
    var rng = PBTRNG(seed: activeSeed)
    for trial in 0..<trials {
      let size = min(32, 1 + trial / max(1, trials / 32))
      let tree = generator.run(&rng, size)
      do {
        try property(tree.value)
      } catch {
        var current = tree
        var currentError: Error = error
        var shrinkSteps = 0
        while shrinkSteps < maxShrinks {
          var foundSmaller = false
          for child in current.children() {
            do {
              try property(child.value)
            } catch let smallerError {
              current = child
              currentError = smallerError
              shrinkSteps += 1
              foundSmaller = true
              break
            }
          }
          if !foundSmaller { break }
        }
        XCTFail(
          """
          [\(name)] property falsified on trial \(trial) (seed=\(activeSeed), shrinks=\(shrinkSteps)):
            error: \(currentError)
            minimal counterexample: \(current.value)
            original failing input: \(tree.value)
          """,
          file: file, line: line)
        return
      }
    }
  }

  static func forAllAsync<T>(
    _ name: String,
    generator: Gen<T>,
    trials: Int = 40,
    seed: UInt64? = nil,
    maxShrinks: Int = 60,
    edgeCases: [T] = [],
    file: StaticString = #filePath,
    line: UInt = #line,
    property: (T) async throws -> Void
  ) async {
    for (idx, edge) in edgeCases.enumerated() {
      do {
        try await property(edge)
      } catch {
        XCTFail(
          "[\(name)] pinned edge case #\(idx) failed: \(error)\n  input: \(edge)",
          file: file, line: line)
        return
      }
    }

    let activeSeed = seed ?? (defaultSeed ^ fnv1a64(name))
    var rng = PBTRNG(seed: activeSeed)
    for trial in 0..<trials {
      let size = min(24, 1 + trial / max(1, trials / 24))
      let tree = generator.run(&rng, size)
      do {
        try await property(tree.value)
      } catch {
        var current = tree
        var currentError: Error = error
        var shrinkSteps = 0
        while shrinkSteps < maxShrinks {
          var foundSmaller = false
          for child in current.children() {
            do {
              try await property(child.value)
            } catch let smallerError {
              current = child
              currentError = smallerError
              shrinkSteps += 1
              foundSmaller = true
              break
            }
          }
          if !foundSmaller { break }
        }
        XCTFail(
          """
          [\(name)] async property falsified on trial \(trial) (seed=\(activeSeed), shrinks=\(shrinkSteps)):
            error: \(currentError)
            minimal counterexample: \(current.value)
            original failing input: \(tree.value)
          """,
          file: file, line: line)
        return
      }
    }
  }

  /// Stateful command-sequence property runner with delta-debugging shrinker.
  static func forAllStateMachine<Cmd>(
    _ name: String,
    commandGen: Gen<Cmd>,
    sequenceLength: ClosedRange<Int> = 2...16,
    trials: Int = 40,
    seed: UInt64? = nil,
    edgeSequences: [[Cmd]] = [],
    file: StaticString = #filePath,
    line: UInt = #line,
    runSequence: ([Cmd]) async throws -> Void
  ) async {
    await forAllAsync(
      name,
      generator: Gen<Cmd>.array(of: commandGen, count: sequenceLength),
      trials: trials,
      seed: seed,
      maxShrinks: 80,
      edgeCases: edgeSequences,
      file: file,
      line: line,
      property: runSequence)
  }

  private static func fnv1a64(_ string: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in string.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01B3
    }
    return hash
  }
}
