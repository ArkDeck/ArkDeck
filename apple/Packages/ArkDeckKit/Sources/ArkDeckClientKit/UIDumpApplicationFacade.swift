// App-facing Viewer projection over the Runtime's typed XPC door.
//
// Viewer is deliberately not a command surface. It submits only the
// published capture.diagnostics@1 request, pins an adopted target/binding,
// and reads immutable Job-bound Artifacts through the bounded Runtime API.

import ArkDeckCore
import CryptoKit
import Darwin
import Foundation

public enum UIDumpRuntimeAvailability: Sendable, Equatable {
  case checking
  case available
  case unavailable(reasons: [String])
}

public struct UIDumpOperationPresentation: Sendable, Equatable {
  public let reference: String
  public let title: String
  public let availability: UIDumpRuntimeAvailability
  public let minimumEffect: String
  public let permittedEffects: [String]

  public init(
    reference: String,
    title: String,
    availability: UIDumpRuntimeAvailability,
    minimumEffect: String,
    permittedEffects: [String]
  ) {
    self.reference = reference
    self.title = title
    self.availability = availability
    self.minimumEffect = minimumEffect
    self.permittedEffects = permittedEffects
  }
}

public struct UIDumpTargetPresentation: Sendable, Equatable, Identifiable {
  public let id: String
  public let bindingRevision: Int
  public let toolVersion: String
  public let adoptedAtUTC: String
  /// A fresh `device.observations` observation joined to this durable target.
  /// Viewer must never turn a historical target record into permission to
  /// capture: only a current Connected route can submit the typed request.
  public let connection: UIDumpTargetConnection

  public init(
    id: String,
    bindingRevision: Int,
    toolVersion: String,
    adoptedAtUTC: String,
    connection: UIDumpTargetConnection = .unavailable(
      reason: "No current HDC route was reported for this target")
  ) {
    self.id = id
    self.bindingRevision = bindingRevision
    self.toolVersion = toolVersion
    self.adoptedAtUTC = adoptedAtUTC
    self.connection = connection
  }

  public var isCaptureReady: Bool { connection.isCaptureReady }
  public var pickerTitle: String { "\(id) · \(connection.displayName)" }
}

public enum UIDumpTargetConnection: Sendable, Equatable {
  case connected
  case unavailable(reason: String)

  public var isCaptureReady: Bool {
    if case .connected = self { return true }
    return false
  }

  public var displayName: String {
    switch self {
    case .connected: "Connected"
    case .unavailable: "Unavailable"
    }
  }

  public var failureReason: String? {
    if case .unavailable(let reason) = self { return reason }
    return nil
  }
}

public struct UIDumpJobPresentation: Sendable, Equatable, Identifiable {
  public let id: String
  public let targetID: String
  public let state: String
  public let waitingForHuman: Bool
  public let outcomeUnknown: Bool
  public let outstandingResidueCount: Int
  public let finishedAtUTC: String?

  public init(
    id: String,
    targetID: String,
    state: String,
    waitingForHuman: Bool,
    outcomeUnknown: Bool,
    outstandingResidueCount: Int,
    finishedAtUTC: String? = nil
  ) {
    self.id = id
    self.targetID = targetID
    self.state = state
    self.waitingForHuman = waitingForHuman
    self.outcomeUnknown = outcomeUnknown
    self.outstandingResidueCount = outstandingResidueCount
    self.finishedAtUTC = finishedAtUTC
  }

  public var needsAttention: Bool {
    waitingForHuman || outcomeUnknown || outstandingResidueCount > 0
  }
}

public struct UIDumpWorkspacePresentation: Sendable, Equatable {
  public let operation: UIDumpOperationPresentation
  public let targets: [UIDumpTargetPresentation]
  public let relatedJobs: [UIDumpJobPresentation]
  public let targetLoadFailure: String?
  public let jobLoadFailure: String?

  public init(
    operation: UIDumpOperationPresentation,
    targets: [UIDumpTargetPresentation],
    relatedJobs: [UIDumpJobPresentation],
    targetLoadFailure: String? = nil,
    jobLoadFailure: String? = nil
  ) {
    self.operation = operation
    self.targets = targets
    self.relatedJobs = relatedJobs
    self.targetLoadFailure = targetLoadFailure
    self.jobLoadFailure = jobLoadFailure
  }

  public static let loading = UIDumpWorkspacePresentation(
    operation: UIDumpApplicationFacade.operationPresentation(availability: .checking),
    targets: [], relatedJobs: [])
}

public struct ViewerCaptureIdentity: Sendable, Equatable {
  public let jobID: String
  public let targetID: String
  public let bindingRevision: Int
  public let capturedAtUTC: String

  public init(jobID: String, targetID: String, bindingRevision: Int, capturedAtUTC: String) {
    self.jobID = jobID
    self.targetID = targetID
    self.bindingRevision = bindingRevision
    self.capturedAtUTC = capturedAtUTC
  }
}

public struct ViewerBounds: Sendable, Equatable {
  public let x: Double
  public let y: Double
  public let width: Double
  public let height: Double

  public init?(x: Double, y: Double, width: Double, height: Double) {
    guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
      width >= 0, height >= 0
    else { return nil }
    self.x = x
    self.y = y
    self.width = width
    self.height = height
  }

  public func contains(x pointX: Double, y pointY: Double) -> Bool {
    pointX >= x && pointY >= y && pointX <= x + width && pointY <= y + height
  }

  public func intersection(_ other: ViewerBounds) -> ViewerBounds? {
    let left = max(x, other.x)
    let top = max(y, other.y)
    let right = min(x + width, other.x + other.width)
    let bottom = min(y + height, other.y + other.height)
    guard right > left, bottom > top else { return nil }
    return ViewerBounds(x: left, y: top, width: right - left, height: bottom - top)
  }
}

/// Maps provider geometry into the pixels the screenshot can actually show.
/// Dumps may publish a partially off-screen window or node. Letting that raw
/// rectangle drive SwiftUI's frame makes the outline escape the image and
/// makes its accessibility hit area disagree with the visible screenshot.
public enum ViewerScreenshotMapping {
  public static func visibleBounds(
    _ bounds: ViewerBounds?, screenshotWidth: Int, screenshotHeight: Int
  ) -> ViewerBounds? {
    guard screenshotWidth > 0, screenshotHeight > 0, let bounds,
      let viewport = ViewerBounds(
        x: 0, y: 0, width: Double(screenshotWidth), height: Double(screenshotHeight))
    else { return nil }
    return bounds.intersection(viewport)
  }

  /// Returns the pixels of one node that are actually visible in the capture.
  /// ArkUI publishes a node's bounds separately from the `clip` flags on its
  /// ancestors. A list item can therefore have valid screen coordinates and
  /// still be partly outside the list or swiper viewport. Screenshot outlines
  /// and pointer hit testing must use the same accumulated clipping rectangle.
  public static func visibleBounds(
    of node: ViewerNode,
    in capture: ViewerCapture
  ) -> ViewerBounds? {
    guard capture.coordinatesAreVerified,
      var visible = visibleBounds(
      node.bounds,
      screenshotWidth: capture.screenshotWidth,
      screenshotHeight: capture.screenshotHeight)
    else { return nil }

    var cursor = node.parentIdentity
    var visited: Set<String> = []
    while let identity = cursor,
      visited.insert(identity).inserted,
      let ancestor = capture.node(identity: identity)
    {
      if ancestor.clipsChildren {
        guard let ancestorBounds = visibleBounds(
          ancestor.bounds,
          screenshotWidth: capture.screenshotWidth,
          screenshotHeight: capture.screenshotHeight),
          let clipped = visible.intersection(ancestorBounds)
        else { return nil }
        visible = clipped
      }
      cursor = ancestor.parentIdentity
    }
    return visible
  }
}

/// Keeps deep outline rows readable at the scroll view's leading position.
/// The tree still grows horizontally for long labels, but depth alone cannot
/// consume the whole viewport and leave only the selected background visible.
public enum ViewerTreeLayoutPolicy {
  public static func leadingIndent(
    depth: Int,
    maximumDepth: Int,
    viewportWidth: Double
  ) -> Double {
    guard viewportWidth.isFinite, viewportWidth > 0 else { return 6 }
    let baseIndent = 6.0
    let normalizedDepth = max(0, depth)
    let normalizedMaximumDepth = max(normalizedDepth, maximumDepth, 1)
    let minimumContentWidth = max(180, viewportWidth * 0.4)
    let maximumIndent = max(6, viewportWidth - minimumContentWidth)
    // Fit ordinary trees with a comfortable 18 pt step. For a fifty-level
    // real dump, reduce every step evenly instead of clamping the deepest
    // rows onto one leading edge. Extremely deep provider data keeps an 8 pt
    // step and uses the tree's horizontal scroll rather than losing hierarchy.
    let availableIndent = max(0, maximumIndent - baseIndent)
    let adaptiveStep = availableIndent / Double(normalizedMaximumDepth)
    let step = max(8, min(18, adaptiveStep))
    return baseIndent + Double(normalizedDepth) * step
  }
}

/// `identity` is private to one immutable capture. `deviceID` is only the
/// source value when it was supplied by the dump, never a synthesized path.
public struct ViewerNode: Sendable, Equatable, Identifiable {
  public let identity: String
  public let deviceID: String?
  public let parentIdentity: String?
  public let children: [String]
  public let type: String
  public let text: String?
  public let inspectorID: String?
  public let bounds: ViewerBounds?
  public let visible: Bool
  public let enabled: Bool?
  public let clickable: Bool?
  public let focusable: Bool?
  public let focused: Bool?
  public let clipsChildren: Bool
  public let hitTestBehavior: String?
  public let zIndex: Double?
  public let depth: Int
  public let rawFields: Data

  public var id: String { identity }

  /// `None` and `Transparent` nodes remain inspectable from the tree, but a
  /// coordinate click must pass through them just as it does on the device.
  /// Otherwise a full-screen transparent overlay can make every component
  /// behind it impossible to select from the screenshot.
  public var acceptsPointerHit: Bool {
    guard let behavior = hitTestBehavior?.lowercased() else { return true }
    return behavior != "none"
      && behavior != "transparent"
      && behavior != "hittestmode.none"
      && behavior != "hittestmode.transparent"
  }
}

/// One selected-component field prepared for the Viewer's key/value inspector.
///
/// The device owns both strings. Keeping this projection separate from
/// `ViewerNode` means an unknown provider field remains inspectable without
/// turning it into a field ArkDeck claims to understand.
public struct ViewerDumpField: Sendable, Equatable {
  public let key: String
  public let value: String

  public init(key: String, value: String) {
    self.key = key
    self.value = value
  }
}

/// The two ArkUI identifiers accepted by the published `componentDetail`
/// recipe. Both values originate in one immutable ui-tree Artifact; no App
/// surface can supply argv or a remote path.
public struct ViewerAdvancedDumpSelection: Sendable, Equatable {
  public let windowID: String
  public let componentID: String

  public init(windowID: String, componentID: String) {
    self.windowID = windowID
    self.componentID = componentID
  }
}

public enum ViewerAdvancedDumpSubmissionResult: Sendable, Equatable {
  case captured([ViewerDumpField])
  case failed(String)
}

public enum ViewerAdvancedDumpParser {
  public static func parse(_ data: Data) throws -> [ViewerDumpField] {
    guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else {
      throw ViewerCaptureFailure.invalidAdvancedDump
    }
    if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
      let fields = object.keys.sorted().compactMap { key -> ViewerDumpField? in
        guard let value = fieldValue(object[key]) else { return nil }
        return ViewerDumpField(key: key, value: value)
      }
      if !fields.isEmpty { return fields }
    }

    var fields: [ViewerDumpField] = []
    for rawLine in text.split(whereSeparator: \Character.isNewline) {
      let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
      guard let separator = line.firstIndex(of: ":") else { continue }
      let rawKey = line[..<separator].trimmingCharacters(in: .whitespacesAndNewlines)
      let key = rawKey.trimmingCharacters(
        in: CharacterSet(charactersIn: "|`+-=>[]{} "))
      let value = line[line.index(after: separator)...]
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard !key.isEmpty else { continue }
      fields.append(ViewerDumpField(key: key, value: value))
    }
    guard !fields.isEmpty else {
      let normalized = text.lowercased()
      if normalized.contains("arkui-comp.dump") || normalized.contains("arkui.dump") {
        throw ViewerCaptureFailure.advancedDumpRequiresSidecar
      }
      throw ViewerCaptureFailure.invalidAdvancedDump
    }
    return fields
  }

  private static func fieldValue(_ value: Any?) -> String? {
    guard let value, !(value is NSNull) else { return "null" }
    if let value = value as? String { return value }
    if let value = value as? NSNumber { return value.stringValue }
    guard JSONSerialization.isValidJSONObject(value),
      let data = try? JSONSerialization.data(
        withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }
}

public struct ViewerCapture: Sendable, Equatable {
  public let screenshotData: Data
  public let screenshotWidth: Int
  public let screenshotHeight: Int
  public let roots: [String]
  public let nodes: [ViewerNode]
  public let rawDumpDocument: Data?
  public let identity: ViewerCaptureIdentity
  public let coordinatesAreVerified: Bool
  /// What this capture cost to produce. `nil` for a capture that was not
  /// measured — a fixture, or a decode in a test — so the UI can say "not
  /// measured" instead of reporting a fabricated zero.
  fileprivate final class HitTestCacheBox: @unchecked Sendable {
    struct FlatEntry {
      let x: Double
      let y: Double
      let right: Double
      let bottom: Double
      let node: ViewerNode
    }

    struct SpatialIndex {
      static let gridDim = 16
      let entries: [FlatEntry]
      let width: Double
      let height: Double
      let invCellW: Double
      let invCellH: Double
      let cells: [[Int32]]

      init(entries: [FlatEntry], width: Double, height: Double) {
        self.entries = entries
        self.width = width
        self.height = height
        self.invCellW = width > 0 ? Double(Self.gridDim) / width : 0
        self.invCellH = height > 0 ? Double(Self.gridDim) / height : 0
        var buckets = Array(repeating: [Int32](), count: Self.gridDim * Self.gridDim)
        if width > 0, height > 0 {
          let maxCell = Self.gridDim - 1
          for idx in entries.indices {
            let e = entries[idx]
            let minX = max(0, min(maxCell, Int(e.x * invCellW)))
            let maxX = max(0, min(maxCell, Int(e.right * invCellW)))
            let minY = max(0, min(maxCell, Int(e.y * invCellH)))
            let maxY = max(0, min(maxCell, Int(e.bottom * invCellH)))
            let i32 = Int32(idx)
            var cy = minY
            while cy <= maxY {
              let rowBase = cy * Self.gridDim
              var cx = minX
              while cx <= maxX {
                buckets[rowBase + cx].append(i32)
                cx += 1
              }
              cy += 1
            }
          }
        }
        self.cells = buckets
      }

      func hitTest(x: Double, y: Double) -> ViewerNode? {
        guard x.isFinite, y.isFinite, x >= 0, y >= 0, x <= width, y <= height, !entries.isEmpty else {
          return nil
        }
        let maxCell = Self.gridDim - 1
        let cx = max(0, min(maxCell, Int(x * invCellW)))
        let cy = max(0, min(maxCell, Int(y * invCellH)))
        let bucket = cells[cy * Self.gridDim + cx]
        var idx = bucket.count - 1
        while idx >= 0 {
          let entry = entries[Int(bucket[idx])]
          if x >= entry.x && y >= entry.y && x <= entry.right && y <= entry.bottom {
            return entry.node
          }
          idx -= 1
        }
        return nil
      }
    }

    struct SearchIndex {
      let buffer: [UInt8]
      let nodeEndOffsets: [Int]

      init(nodes: [ViewerNode]) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(nodes.count * 32)
        var ends: [Int] = []
        ends.reserveCapacity(nodes.count)

        @inline(__always) func appendLowerASCII(_ s: String) {
          let wrote = s.utf8.withContiguousStorageIfAvailable { buf -> Bool in
            let count = buf.count
            var i = 0
            while i < count {
              let b = buf[i]
              bytes.append((b >= 0x41 && b <= 0x5A) ? b + 32 : b)
              i += 1
            }
            return true
          }
          if wrote == nil {
            for b in s.utf8 {
              bytes.append((b >= 0x41 && b <= 0x5A) ? b + 32 : b)
            }
          }
        }

        for node in nodes {
          appendLowerASCII(node.type)
          if let text = node.text {
            bytes.append(0x20)
            appendLowerASCII(text)
          }
          if let deviceID = node.deviceID {
            bytes.append(0x20)
            appendLowerASCII(deviceID)
          }
          if let inspectorID = node.inspectorID {
            bytes.append(0x20)
            appendLowerASCII(inspectorID)
          }
          bytes.append(0x00)
          ends.append(bytes.count)
        }
        self.buffer = bytes
        self.nodeEndOffsets = ends
      }

      func matchingNodeIndices(asciiNeedle needle: [UInt8]) -> [Int] {
        guard !needle.isEmpty, !buffer.isEmpty else { return [] }
        var matched: [Int] = []
        let total = buffer.count
        let needleLen = needle.count
        let nodeCount = nodeEndOffsets.count
        buffer.withUnsafeBytes { hayRaw in
          needle.withUnsafeBytes { needleRaw in
            guard let hayBase = hayRaw.baseAddress, let needleBase = needleRaw.baseAddress else {
              return
            }
            var pos = 0
            var nodeIdx = 0
            while pos + needleLen <= total {
              guard let found = Darwin.memmem(hayBase + pos, total - pos, needleBase, needleLen) else {
                break
              }
              let hitOffset = UnsafeRawPointer(found) - hayBase
              // Binary search for the node owning `hitOffset` within `nodeIdx..<nodeCount`.
              var lo = nodeIdx
              var hi = nodeCount - 1
              while lo < hi {
                let mid = (lo + hi) >> 1
                if nodeEndOffsets[mid] <= hitOffset {
                  lo = mid + 1
                } else {
                  hi = mid
                }
              }
              nodeIdx = lo
              matched.append(nodeIdx)
              // Skip directly past this node's NUL terminator so each node matches at most once.
              pos = nodeEndOffsets[nodeIdx]
              nodeIdx += 1
            }
          }
        }
        return matched
      }
    }

    private let lock = NSLock()
    private var indicesByRoot: [String: SpatialIndex] = [:]
    private var cachedSearchIndex: SearchIndex?

    func searchIndex(build: () -> SearchIndex) -> SearchIndex {
      lock.lock()
      if let cached = cachedSearchIndex {
        lock.unlock()
        return cached
      }
      lock.unlock()
      let built = build()
      lock.lock()
      if let existing = cachedSearchIndex {
        lock.unlock()
        return existing
      }
      cachedSearchIndex = built
      lock.unlock()
      return built
    }

    func spatialIndex(for rootKey: String, build: () -> SpatialIndex) -> SpatialIndex {
      lock.lock()
      if let cached = indicesByRoot[rootKey] {
        lock.unlock()
        return cached
      }
      lock.unlock()
      let built = build()
      lock.lock()
      if let existing = indicesByRoot[rootKey] {
        lock.unlock()
        return existing
      }
      indicesByRoot[rootKey] = built
      lock.unlock()
      return built
    }
  }

  public let metrics: ViewerCaptureMetrics?
  private let nodeIndex: [String: ViewerNode]
  private let hitTestCache = HitTestCacheBox()

  public static func == (lhs: ViewerCapture, rhs: ViewerCapture) -> Bool {
    lhs.screenshotData == rhs.screenshotData
      && lhs.screenshotWidth == rhs.screenshotWidth
      && lhs.screenshotHeight == rhs.screenshotHeight
      && lhs.roots == rhs.roots
      && lhs.nodes == rhs.nodes
      && lhs.rawDumpDocument == rhs.rawDumpDocument
      && lhs.identity == rhs.identity
      && lhs.coordinatesAreVerified == rhs.coordinatesAreVerified
      && lhs.metrics == rhs.metrics
  }

  public init(
    screenshotData: Data,
    screenshotWidth: Int,
    screenshotHeight: Int,
    roots: [String],
    nodes: [ViewerNode],
    rawDumpDocument: Data?,
    identity: ViewerCaptureIdentity,
    coordinatesAreVerified: Bool,
    metrics: ViewerCaptureMetrics? = nil
  ) {
    self.screenshotData = screenshotData
    self.screenshotWidth = screenshotWidth
    self.screenshotHeight = screenshotHeight
    self.roots = roots
    self.nodes = nodes
    self.rawDumpDocument = rawDumpDocument
    self.identity = identity
    self.coordinatesAreVerified = coordinatesAreVerified
    self.metrics = metrics
    // A capture is immutable. Build its lookup table exactly once so Viewer
    // rendering never turns a large device tree into repeated linear scans.
    var index: [String: ViewerNode] = [:]
    index.reserveCapacity(nodes.count)
    for node in nodes where index[node.identity] == nil {
      index[node.identity] = node
    }
    self.nodeIndex = index
  }

  /// Cached flat paint-ordered hit-test entries for the given root (or full capture).
  /// Pre-order DFS sorted stably by `(finiteZ, childOrder)` is order-isomorphic to
  /// `isPaintedBehind`, propagates ancestor visibility and clipping rectangles in a
  /// single O(N) pass, and lets pointer hit-testing reverse-scan contiguous memory.
  fileprivate func spatialHitIndex(rootIdentity: String?) -> HitTestCacheBox.SpatialIndex {
    let key = rootIdentity ?? ""
    return hitTestCache.spatialIndex(for: key) {
      let w = Double(screenshotWidth)
      let h = Double(screenshotHeight)
      guard coordinatesAreVerified, screenshotWidth > 0, screenshotHeight > 0,
        let viewport = ViewerBounds(x: 0, y: 0, width: w, height: h)
      else { return HitTestCacheBox.SpatialIndex(entries: [], width: 0, height: 0) }

      let startRoots: [String]
      if let rootIdentity, !rootIdentity.isEmpty {
        startRoots = nodeIndex[rootIdentity] == nil ? [] : [rootIdentity]
      } else {
        startRoots = self.roots
      }

      var result: [HitTestCacheBox.FlatEntry] = []
      result.reserveCapacity(min(nodes.count, 4096))
      var visited: Set<String> = []
      visited.reserveCapacity(nodes.count)

      func finiteZ(_ v: Double?) -> Double {
        guard let v, v.isFinite else { return 0 }
        return v
      }

      func orderedChildren(_ ids: [String]) -> [String] {
        guard ids.count > 1 else { return ids }
        var hasCustomZ = false
        for id in ids {
          if let z = nodeIndex[id]?.zIndex, z.isFinite, z != 0 {
            hasCustomZ = true
            break
          }
        }
        guard hasCustomZ else { return ids }
        return ids.enumerated().sorted { lhs, rhs in
          let lz = finiteZ(nodeIndex[lhs.element]?.zIndex)
          let rz = finiteZ(nodeIndex[rhs.element]?.zIndex)
          if lz != rz { return lz < rz }
          return lhs.offset < rhs.offset
        }.map(\.element)
      }

      // Iterative pre-order DFS (immune to deep-tree stack overflow)
      var stack: [(id: String, clip: ViewerBounds)] = []
      stack.reserveCapacity(64)
      for rootID in orderedChildren(startRoots).reversed() {
        stack.append((rootID, viewport))
      }
      while let frame = stack.popLast() {
        guard visited.insert(frame.id).inserted,
          let node = nodeIndex[frame.id],
          node.visible
        else { continue }

        let clippedBounds: ViewerBounds? = node.bounds.flatMap { $0.intersection(frame.clip) }
        if node.acceptsPointerHit, let clipped = clippedBounds, clipped.width > 0, clipped.height > 0 {
          result.append(
            HitTestCacheBox.FlatEntry(
              x: clipped.x, y: clipped.y,
              right: clipped.x + clipped.width,
              bottom: clipped.y + clipped.height,
              node: node))
        }

        let childClip: ViewerBounds?
        if node.clipsChildren {
          childClip = clippedBounds
        } else {
          childClip = frame.clip
        }
        if let nextClip = childClip, !node.children.isEmpty {
          let kids = orderedChildren(node.children)
          for kid in kids.reversed() {
            stack.append((kid, nextClip))
          }
        }
      }
      return HitTestCacheBox.SpatialIndex(entries: result, width: w, height: h)
    }
  }

  public func node(identity: String) -> ViewerNode? {
    nodeIndex[identity]
  }

  /// Prefer the foreground window fact from the Artifact. Provider order is
  /// retained only when no unique focused root is available.
  public var primaryRootIdentity: String? {
    let focusedRoots = roots.filter { nodeIndex[$0]?.focused == true }
    return focusedRoots.count == 1 ? focusedRoots[0] : roots.first
  }

  /// Returns the same capture with its measured cost attached. Parsing is
  /// itself one of the measured stages, so the number cannot exist until after
  /// the capture does.
  public func withMetrics(_ metrics: ViewerCaptureMetrics) -> ViewerCapture {
    ViewerCapture(
      screenshotData: screenshotData, screenshotWidth: screenshotWidth,
      screenshotHeight: screenshotHeight, roots: roots, nodes: nodes,
      rawDumpDocument: rawDumpDocument, identity: identity,
      coordinatesAreVerified: coordinatesAreVerified, metrics: metrics)
  }

  public func ancestors(of identity: String) -> [String] {
    var result: [String] = []
    var cursor = node(identity: identity)?.parentIdentity
    var visited: Set<String> = []
    while let value = cursor,
      visited.insert(value).inserted,
      let node = node(identity: value)
    {
      result.append(value)
      cursor = node.parentIdentity
    }
    return result.reversed()
  }

  /// Returns the visible tree rows with a bounded traversal. UI trees are
  /// provider data, so duplicate links or an unexpected cycle must neither
  /// recurse forever nor make the App's main thread unavailable.
  public func visibleTreeNodes(
    rootIdentity: String?,
    query: String,
    expandedNodeIdentities: Set<String>
  ) -> [ViewerNode] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let roots: [String]
    if let rootIdentity, !rootIdentity.isEmpty {
      roots = nodeIndex[rootIdentity] == nil ? [] : [rootIdentity]
    } else {
      roots = self.roots
    }

    var included: Set<String> = []
    if !normalizedQuery.isEmpty {
      let matches = searchMatches(rootIdentity: rootIdentity, query: normalizedQuery)
      guard !matches.isEmpty else { return [] }
      included.reserveCapacity(matches.count * 2)
      for match in matches {
        included.insert(match.identity)
      }
      for match in matches {
        var cursor = match.parentIdentity
        while let value = cursor,
          included.insert(value).inserted,
          let node = nodeIndex[value]
        {
          cursor = node.parentIdentity
        }
      }
    }

    var rows: [ViewerNode] = []
    rows.reserveCapacity(normalizedQuery.isEmpty ? min(nodes.count, 1024) : included.count)
    var visited: Set<String> = []
    visited.reserveCapacity(normalizedQuery.isEmpty ? min(nodes.count, 1024) : included.count)
    // Iterative DFS prevents stack overflow on deep device trees and avoids closure overhead.
    var stack: [String] = []
    stack.reserveCapacity(64)
    for r in roots.reversed() { stack.append(r) }
    while let identity = stack.popLast() {
      guard visited.insert(identity).inserted,
        let node = nodeIndex[identity],
        normalizedQuery.isEmpty || included.contains(identity)
      else { continue }
      rows.append(node)
      if (!normalizedQuery.isEmpty || expandedNodeIdentities.contains(identity)), !node.children.isEmpty {
        for child in node.children.reversed() {
          stack.append(child)
        }
      }
    }
    return rows
  }

  /// Exact search hits in stable provider/tree order. Ancestors are excluded:
  /// they remain visible in the filtered outline only as navigation context
  /// and must not inflate the result counter or become Next/Previous targets.
  public func searchMatches(rootIdentity: String?, query: String) -> [ViewerNode] {
    let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard !normalizedQuery.isEmpty else { return [] }

    // Fast path: flat lowercased UTF-8 search index scanned by libSystem's SIMD
    // `memmem`. NUL-separated per-node records guarantee zero cross-node bleed
    // while matching type, text, deviceID, inspectorID, and space-joined pairs.
    let isSimpleASCII = normalizedQuery.utf8.allSatisfy { $0 > 0 && $0 < 0x80 }
    if isSimpleASCII {
      let needle = Array(normalizedQuery.utf8)
      let index = hitTestCache.searchIndex { HitTestCacheBox.SearchIndex(nodes: nodes) }
      let hitIndices = index.matchingNodeIndices(asciiNeedle: needle)
      guard !hitIndices.isEmpty else { return [] }
      if let rootIdentity, !rootIdentity.isEmpty {
        guard nodeIndex[rootIdentity] != nil else { return [] }
        var included: Set<String> = []
        var pending = [rootIdentity]
        while let id = pending.popLast(), included.insert(id).inserted {
          pending.append(contentsOf: nodeIndex[id]?.children ?? [])
        }
        var filtered: [ViewerNode] = []
        filtered.reserveCapacity(hitIndices.count)
        for idx in hitIndices {
          let node = nodes[idx]
          if included.contains(node.identity) {
            filtered.append(node)
          }
        }
        return filtered
      }
      var result: [ViewerNode] = []
      result.reserveCapacity(hitIndices.count)
      for idx in hitIndices {
        result.append(nodes[idx])
      }
      return result
    }

    let hasSpace = normalizedQuery.contains(" ")
    let targetNodes = subtreeNodes(rootIdentity: rootIdentity)
    var matches: [ViewerNode] = []
    for node in targetNodes {
      if node.type.range(of: normalizedQuery, options: .caseInsensitive) != nil
        || (node.text?.range(of: normalizedQuery, options: .caseInsensitive) != nil)
        || (node.deviceID?.range(of: normalizedQuery, options: .caseInsensitive) != nil)
        || (node.inspectorID?.range(of: normalizedQuery, options: .caseInsensitive) != nil)
      {
        matches.append(node)
      } else if hasSpace {
        let combined = [node.type, node.text, node.deviceID, node.inspectorID]
          .compactMap { $0 }
          .joined(separator: " ")
        if combined.range(of: normalizedQuery, options: .caseInsensitive) != nil {
          matches.append(node)
        }
      }
    }
    return matches
  }

  /// The screenshot overlay only needs the selected root's subtree. This
  /// avoids computing every node's ancestor chain during each redraw.
  public func subtreeNodes(rootIdentity: String?) -> [ViewerNode] {
    guard let rootIdentity, !rootIdentity.isEmpty else { return nodes }
    guard nodeIndex[rootIdentity] != nil else { return [] }
    var included: Set<String> = []
    var pending = [rootIdentity]
    while let identity = pending.popLast(), included.insert(identity).inserted {
      pending.append(contentsOf: nodeIndex[identity]?.children ?? [])
    }
    return nodes.filter { included.contains($0.identity) }
  }

  public func formattedRawFields(for identity: String) -> String? {
    guard let data = node(identity: identity)?.rawFields,
      let object = try? JSONSerialization.jsonObject(with: data)
    else { return nil }
    let selectedComponent: Any
    if var fields = object as? [String: Any] {
      fields.removeValue(forKey: "children")
      selectedComponent = fields
    } else {
      selectedComponent = object
    }
    guard JSONSerialization.isValidJSONObject(selectedComponent),
      let formatted = try? JSONSerialization.data(
        withJSONObject: selectedComponent, options: [.prettyPrinted, .sortedKeys])
    else { return nil }
    return String(data: formatted, encoding: .utf8)
  }

  /// Resolves the selected component id and its nearest enclosing host window
  /// from the immutable tree. Some provider revisions repeat hostWindowId on
  /// every node while others publish it only on the window root, so ancestry
  /// is the bounded and truthful fallback.
  public func advancedDumpSelection(for identity: String) -> ViewerAdvancedDumpSelection? {
    guard let selected = node(identity: identity),
      let componentID = Self.decimalIdentifier(selected.deviceID)
    else { return nil }
    var cursor: String? = selected.identity
    var visited: Set<String> = []
    while let value = cursor, visited.insert(value).inserted, let candidate = node(identity: value) {
      if let windowID = Self.hostWindowID(in: candidate.rawFields) {
        return ViewerAdvancedDumpSelection(windowID: windowID, componentID: componentID)
      }
      cursor = candidate.parentIdentity
    }
    return nil
  }

  private static func hostWindowID(in data: Data) -> String? {
    guard let document = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return nil
    }
    let fields = document["attributes"] as? [String: Any] ?? document
    if let value = fields["hostWindowId"] as? String { return decimalIdentifier(value) }
    if let value = fields["hostWindowId"] as? NSNumber {
      return decimalIdentifier(value.stringValue)
    }
    return nil
  }

  private static func decimalIdentifier(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.count <= 20,
      value.allSatisfy({ $0.isASCII && $0.isNumber })
    else { return nil }
    return value
  }
}

public enum ViewerCaptureFailure: Error, Sendable, Equatable {
  case unreadableTree
  case invalidTree
  case invalidRawDump
  case invalidPNG
  case invalidAdvancedDump
  case advancedDumpRequiresSidecar

  public var message: String {
    switch self {
    case .unreadableTree: "The UI tree Artifact is not readable JSON"
    case .invalidTree: "The UI tree Artifact does not contain a valid node tree"
    case .invalidRawDump: "The UI dump Artifact is not readable JSON"
    case .invalidPNG: "The screenshot Artifact is not a valid PNG"
    case .invalidAdvancedDump: "ArkUI returned no readable key : value fields for this component"
    case .advancedDumpRequiresSidecar:
      "ArkUI moved this Advanced Dump to a remote sidecar; retrieval is not safely available for this device build"
    }
  }
}

/// Strictly parses the published `dumpLayout` tree while retaining every
/// original node JSON document for the Raw dump inspector.
public enum ViewerCaptureParser {
  private struct ProvisionalNode {
    let pathText: String
    let depth: Int
    let parentIndex: Int?
    var childIndices: [Int]
    let sourceID: String?
    let type: String
    let text: String?
    let inspectorID: String?
    let bounds: ViewerBounds?
    let visible: Bool
    let enabled: Bool?
    let clickable: Bool?
    let focusable: Bool?
    let focused: Bool?
    let clipsChildren: Bool
    let hitTestBehavior: String?
    let zIndex: Double?
    let rawFields: Data
  }

  public static func parse(
    screenshotData: Data,
    treeData: Data,
    rawDumpData: Data?,
    identity: ViewerCaptureIdentity
  ) throws -> ViewerCapture {
    let screenshot = try pngDimensions(screenshotData)
    // `ui-dump.json` is an optional compatibility artifact. Some device
    // providers label their text window inventory as JSON even though the
    // payload is opaque text. The structured ui-tree.json remains the Viewer
    // source of truth, so retain the raw bytes without making that optional
    // artifact capable of invalidating an otherwise verified capture.
    guard let root = try? JSONSerialization.jsonObject(with: treeData) as? [String: Any] else {
      throw ViewerCaptureFailure.unreadableTree
    }
    let document = componentRoots(of: root)
    var provisional: [ProvisionalNode] = []
    provisional.reserveCapacity(256)
    for (index, component) in document.roots.enumerated() {
      try appendNode(component, rootPathText: String(index), into: &provisional)
    }

    var identifierCounts: [String: Int] = [:]
    identifierCounts.reserveCapacity(provisional.count)
    for item in provisional {
      if let sid = item.sourceID {
        identifierCounts[sid, default: 0] += 1
      }
    }
    var identityByIndex: [String] = []
    identityByIndex.reserveCapacity(provisional.count)
    for item in provisional {
      if let sourceID = item.sourceID, identifierCounts[sourceID] == 1 {
        identityByIndex.append("device:\(sourceID)")
      } else {
        identityByIndex.append("path:\(item.pathText)")
      }
    }
    var nodes: [ViewerNode] = []
    nodes.reserveCapacity(provisional.count)
    for idx in provisional.indices {
      let item = provisional[idx]
      nodes.append(
        ViewerNode(
          identity: identityByIndex[idx],
          deviceID: item.sourceID,
          parentIdentity: item.parentIndex.map { identityByIndex[$0] },
          children: item.childIndices.map { identityByIndex[$0] },
          type: item.type,
          text: item.text,
          inspectorID: item.inspectorID,
          bounds: item.bounds,
          visible: item.visible,
          enabled: item.enabled,
          clickable: item.clickable,
          focusable: item.focusable,
          focused: item.focused,
          clipsChildren: item.clipsChildren,
          hitTestBehavior: item.hitTestBehavior,
          zIndex: item.zIndex,
          depth: item.depth,
          rawFields: item.rawFields))
    }
    guard !nodes.isEmpty else { throw ViewerCaptureFailure.invalidTree }
    let roots = nodes.filter { $0.parentIdentity == nil }.map(\.identity)
    guard !roots.isEmpty else { throw ViewerCaptureFailure.invalidTree }
    let screenshotW = Double(screenshot.width)
    let screenshotH = Double(screenshot.height)
    let coordinatesAreVerified = document.bounds.map { bounds in
      bounds.x == 0 && bounds.y == 0
        && bounds.width.rounded(.towardZero) == screenshotW
        && bounds.height.rounded(.towardZero) == screenshotH
    } ?? nodes.contains { node in
      guard node.parentIdentity == nil, let bounds = node.bounds else { return false }
      return bounds.x == 0 && bounds.y == 0
        && bounds.width.rounded(.towardZero) == screenshotW
        && bounds.height.rounded(.towardZero) == screenshotH
    }
    return ViewerCapture(
      screenshotData: screenshotData,
      screenshotWidth: screenshot.width,
      screenshotHeight: screenshot.height,
      roots: roots,
      nodes: nodes,
      rawDumpDocument: rawDumpData,
      identity: identity,
      coordinatesAreVerified: coordinatesAreVerified)
  }

  /// Steps past the dump's document envelope so the tree begins at its real
  /// root components.
  ///
  /// A device dump wraps its component tree in an object whose attributes are
  /// all empty. The envelope is the display document, not a component: it has
  /// no type or identifier and nothing to inspect. It may hold several window
  /// roots (for example the focused app plus SceneBoard's status bar), so child
  /// count is not evidence that the envelope is a component. Presenting that
  /// case made a real capture start at `Unknown` and hid every useful row one
  /// level below it.
  ///
  /// A wrapper that names itself is still a component and is kept. The full
  /// display bounds from the discarded document remain the coordinate-space
  /// proof; window roots need not each cover the status/navigation bars.
  private static func componentRoots(
    of document: [String: Any]
  ) -> (roots: [[String: Any]], bounds: ViewerBounds?) {
    var current = document
    var documentBounds: ViewerBounds?
    // Bounded: a malformed dump must not turn this into an unbounded descent.
    for _ in 0..<8 {
      let attributes = current["attributes"] as? [String: Any] ?? current
      guard string(attributes["type"]) == nil,
        string(attributes["accessibilityId"]) == nil,
        string(attributes["id"]) == nil,
        string(attributes["nodeId"]) == nil,
        string(attributes["componentId"]) == nil,
        let children = current["children"] as? [[String: Any]],
        !children.isEmpty
      else { return ([current], documentBounds) }
      documentBounds = documentBounds ?? bounds(attributes["bounds"] ?? current["bounds"])
      if children.count > 1 { return (children, documentBounds) }
      current = children[0]
    }
    return ([current], documentBounds)
  }

  private static let maximumTreeDepth = 512

  private static func appendNode(
    _ rootObject: [String: Any],
    rootPathText: String,
    into items: inout [ProvisionalNode]
  ) throws {
    // Iterative DFS with explicit depth cap prevents stack overflow on deeply
    // nested untrusted device dumps. Uses flat integer parent/child indices
    // instead of allocating and hashing `[Int]` paths for every node.
    var stack: [(object: [String: Any], pathText: String, depth: Int, parentIndex: Int?)] = [
      (rootObject, rootPathText, 0, nil)
    ]
    stack.reserveCapacity(64)
    var jsonBuf: [UInt8] = []
    jsonBuf.reserveCapacity(512)
    while let frame = stack.popLast() {
      guard frame.depth < maximumTreeDepth else {
        throw ViewerCaptureFailure.invalidTree
      }
      let object = frame.object
      let attributes = object["attributes"] as? [String: Any] ?? object
      jsonBuf.removeAll(keepingCapacity: true)
      guard serializeComponentFields(object, into: &jsonBuf) else {
        throw ViewerCaptureFailure.invalidTree
      }
      let rawFields = Data(jsonBuf)
      let childObjects: [[String: Any]]
      if let children = object["children"] {
        guard let values = children as? [[String: Any]] else { throw ViewerCaptureFailure.invalidTree }
        childObjects = values
      } else {
        childObjects = []
      }
      let sourceID = string(attributes["accessibilityId"])
        ?? string(attributes["id"])
        ?? string(attributes["nodeId"])
        ?? string(attributes["componentId"])
      let type = string(attributes["type"])
        ?? string(attributes["componentType"])
        ?? string(attributes["class"])
        ?? "Unknown"
      let myIndex = items.count
      if let parentIndex = frame.parentIndex {
        items[parentIndex].childIndices.append(myIndex)
      }
      items.append(
        ProvisionalNode(
          pathText: frame.pathText,
          depth: frame.depth,
          parentIndex: frame.parentIndex,
          childIndices: [],
          sourceID: sourceID,
          type: type,
          text: string(attributes["text"]),
          inspectorID: string(attributes["inspectorId"]),
          bounds: bounds(attributes["bounds"] ?? object["bounds"]),
          visible: bool(attributes["visible"]) ?? true,
          enabled: bool(attributes["enabled"]),
          clickable: bool(attributes["clickable"]),
          focusable: bool(attributes["focusable"]),
          focused: bool(attributes["focused"]),
          clipsChildren: bool(attributes["clip"]) ?? false,
          hitTestBehavior: string(attributes["hitTestBehavior"]),
          zIndex: number(attributes["zIndex"] ?? attributes["zOrder"]),
          rawFields: rawFields))
      let childDepth = frame.depth + 1
      for index in childObjects.indices.reversed() {
        stack.append((childObjects[index], "\(frame.pathText).\(index)", childDepth, myIndex))
      }
    }
  }

  /// Pure-Swift JSON serializer for per-node `rawFields` excluding `"children"`.
  /// Eliminates thousands of Objective-C `JSONSerialization.data` round-trips
  /// while producing valid sorted-key UTF-8 JSON.
  private static func serializeComponentFields(
    _ object: [String: Any],
    into out: inout [UInt8]
  ) -> Bool {
    out.append(0x7B)  // '{'
    var keys: [String] = []
    keys.reserveCapacity(object.count)
    for k in object.keys where k != "children" { keys.append(k) }
    keys.sort()
    var first = true
    for key in keys {
      guard let val = object[key] else { continue }
      if !first { out.append(0x2C) }
      first = false
      appendJSONString(key, into: &out)
      out.append(0x3A)  // ':'
      if !appendJSONAny(val, into: &out) { return false }
    }
    out.append(0x7D)  // '}'
    return true
  }

  private static let cfBooleanClass: AnyClass = type(of: NSNumber(value: true))

  private static func appendJSONAny(_ value: Any, into out: inout [UInt8]) -> Bool {
    switch value {
    case let s as String:
      appendJSONString(s, into: &out)
      return true
    case is NSNull:
      out.append(contentsOf: [0x6E, 0x75, 0x6C, 0x6C])  // null
      return true
    case let n as NSNumber:
      if type(of: n) === cfBooleanClass {
        if n.boolValue {
          out.append(contentsOf: [0x74, 0x72, 0x75, 0x65])
        } else {
          out.append(contentsOf: [0x66, 0x61, 0x6C, 0x73, 0x65])
        }
        return true
      }
      let d = n.doubleValue
      guard d.isFinite else { return false }
      out.append(contentsOf: n.stringValue.utf8)
      return true
    case let dict as [String: Any]:
      out.append(0x7B)
      let sortedKeys = dict.keys.sorted()
      for (i, k) in sortedKeys.enumerated() {
        if i > 0 { out.append(0x2C) }
        appendJSONString(k, into: &out)
        out.append(0x3A)
        if !appendJSONAny(dict[k]!, into: &out) { return false }
      }
      out.append(0x7D)
      return true
    case let arr as [Any]:
      out.append(0x5B)
      for (i, item) in arr.enumerated() {
        if i > 0 { out.append(0x2C) }
        if !appendJSONAny(item, into: &out) { return false }
      }
      out.append(0x5D)
      return true
    default:
      return false
    }
  }

  private static func appendJSONString(_ s: String, into out: inout [UInt8]) {
    out.append(0x22)
    let hex: [UInt8] = [
      0x30, 0x31, 0x32, 0x33, 0x34, 0x35, 0x36, 0x37,
      0x38, 0x39, 0x61, 0x62, 0x63, 0x64, 0x65, 0x66,
    ]
    let wroteContiguous = s.utf8.withContiguousStorageIfAvailable { buf -> Bool in
      var runStart = 0
      let count = buf.count
      var i = 0
      while i < count {
        let b = buf[i]
        if b < 0x20 || b == 0x22 || b == 0x5C {
          if i > runStart {
            out.append(contentsOf: buf[runStart..<i])
          }
          switch b {
          case 0x22: out.append(contentsOf: [0x5C, 0x22])
          case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
          case 0x08: out.append(contentsOf: [0x5C, 0x62])
          case 0x0C: out.append(contentsOf: [0x5C, 0x66])
          case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
          case 0x0D: out.append(contentsOf: [0x5C, 0x72])
          case 0x09: out.append(contentsOf: [0x5C, 0x74])
          default:
            out.append(contentsOf: [0x5C, 0x75, 0x30, 0x30, hex[Int(b >> 4)], hex[Int(b & 0x0F)]])
          }
          runStart = i + 1
        }
        i += 1
      }
      if count > runStart {
        out.append(contentsOf: buf[runStart..<count])
      }
      return true
    }
    if wroteContiguous == nil {
      for b in s.utf8 {
        if b < 0x20 || b == 0x22 || b == 0x5C {
          switch b {
          case 0x22: out.append(contentsOf: [0x5C, 0x22])
          case 0x5C: out.append(contentsOf: [0x5C, 0x5C])
          case 0x08: out.append(contentsOf: [0x5C, 0x62])
          case 0x0C: out.append(contentsOf: [0x5C, 0x66])
          case 0x0A: out.append(contentsOf: [0x5C, 0x6E])
          case 0x0D: out.append(contentsOf: [0x5C, 0x72])
          case 0x09: out.append(contentsOf: [0x5C, 0x74])
          default:
            out.append(contentsOf: [0x5C, 0x75, 0x30, 0x30, hex[Int(b >> 4)], hex[Int(b & 0x0F)]])
          }
        } else {
          out.append(b)
        }
      }
    }
    out.append(0x22)
  }

  private static func pngDimensions(_ data: Data) throws -> (width: Int, height: Int) {
    guard data.count >= 24 else { throw ViewerCaptureFailure.invalidPNG }
    let header: (valid: Bool, width: Int, height: Int) = data.withUnsafeBytes { raw in
      guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
        return (false, 0, 0)
      }
      guard ptr[0] == 137, ptr[1] == 80, ptr[2] == 78, ptr[3] == 71,
        ptr[4] == 13, ptr[5] == 10, ptr[6] == 26, ptr[7] == 10,
        ptr[12] == 73, ptr[13] == 72, ptr[14] == 68, ptr[15] == 82
      else { return (false, 0, 0) }
      let w = (Int(ptr[16]) << 24) | (Int(ptr[17]) << 16) | (Int(ptr[18]) << 8) | Int(ptr[19])
      let h = (Int(ptr[20]) << 24) | (Int(ptr[21]) << 16) | (Int(ptr[22]) << 8) | Int(ptr[23])
      return (w > 0 && h > 0, w, h)
    }
    guard header.valid else { throw ViewerCaptureFailure.invalidPNG }
    return (header.width, header.height)
  }

  private static func string(_ value: Any?) -> String? {
    if let value = value as? String, !value.isEmpty { return value }
    if let value = value as? NSNumber { return value.stringValue }
    return nil
  }

  private static func bool(_ value: Any?) -> Bool? {
    if let value = value as? Bool { return value }
    if let value = value as? String { return Bool(value) }
    return nil
  }

  private static func number(_ value: Any?) -> Double? {
    if let value = value as? NSNumber { return value.doubleValue.isFinite ? value.doubleValue : nil }
    if let value = value as? String, let number = Double(value), number.isFinite { return number }
    return nil
  }

  private static func bounds(_ value: Any?) -> ViewerBounds? {
    if let object = value as? [String: Any] {
      let x = number(object["x"] ?? object["left"])
      let y = number(object["y"] ?? object["top"])
      if let x, let y, let width = number(object["width"]), let height = number(object["height"]) {
        return ViewerBounds(x: x, y: y, width: width, height: height)
      }
      if let x, let y, let right = number(object["right"]), let bottom = number(object["bottom"]) {
        return ViewerBounds(x: x, y: y, width: right - x, height: bottom - y)
      }
    }
    if let values = value as? [Any], values.count == 4,
      let x = number(values[0]), let y = number(values[1]),
      let width = number(values[2]), let height = number(values[3])
    {
      return ViewerBounds(x: x, y: y, width: width, height: height)
    }
    if let value = value as? String {
      // Pure ASCII number scanner matching `[-+]?(?:\d+(?:\.\d*)?|\.\d+)` without
      // compiling an NSRegularExpression per UI node.
      var nums: (Double, Double, Double, Double) = (0, 0, 0, 0)
      var found = 0
      let utf8 = Array(value.utf8)
      let len = utf8.count
      var i = 0
      while i < len {
        let b = utf8[i]
        let isSign = b == 0x2D || b == 0x2B
        let isDot = b == 0x2E
        let isDigit = b >= 0x30 && b <= 0x39
        if isDigit || (isDot && i + 1 < len && utf8[i + 1] >= 0x30 && utf8[i + 1] <= 0x39)
          || (isSign && i + 1 < len
            && ((utf8[i + 1] >= 0x30 && utf8[i + 1] <= 0x39)
              || (utf8[i + 1] == 0x2E && i + 2 < len && utf8[i + 2] >= 0x30 && utf8[i + 2] <= 0x39)))
        {
          let start = i
          var neg = false
          if isSign {
            neg = b == 0x2D
            i += 1
          }
          var intPart: Double = 0
          var hasFrac = false
          while i < len && utf8[i] >= 0x30 && utf8[i] <= 0x39 {
            intPart = intPart * 10 + Double(utf8[i] - 0x30)
            i += 1
          }
          if i < len && utf8[i] == 0x2E {
            hasFrac = true
            i += 1
            while i < len && utf8[i] >= 0x30 && utf8[i] <= 0x39 { i += 1 }
          }
          let parsed: Double?
          if !hasFrac && (i - start) <= 15 {
            parsed = neg ? -intPart : intPart
          } else {
            parsed = Double(String(decoding: utf8[start..<i], as: UTF8.self))
          }
          if let parsed, parsed.isFinite {
            switch found {
            case 0: nums.0 = parsed
            case 1: nums.1 = parsed
            case 2: nums.2 = parsed
            case 3: nums.3 = parsed
            default: break
            }
            found += 1
          }
        } else {
          i += 1
        }
      }
      if found == 4 {
        return ViewerBounds(
          x: nums.0, y: nums.1,
          width: nums.2 - nums.0, height: nums.3 - nums.1)
      }
    }
    return nil
  }
}

public enum ViewerHitTesting {
  /// Chooses the frontmost painted branch, then its deepest node. Depth alone
  /// is insufficient: a floating TabBar is normally shallower than the list
  /// and image nodes it overlays. At the first divergent siblings, zIndex and
  /// provider child order establish which whole branch is in front.
  public static func node(
    in capture: ViewerCapture,
    rootIdentity: String? = nil,
    x: Double,
    y: Double
  ) -> ViewerNode? {
    guard capture.coordinatesAreVerified else { return nil }
    return capture.spatialHitIndex(rootIdentity: rootIdentity).hitTest(x: x, y: y)
  }
}

public enum ViewerCaptureSubmissionResult: Sendable, Equatable {
  case captured(ViewerCapture)
  case failed(String)
}

public protocol UIDumpApplicationProviding: Sendable {
  /// The device observation is supplied rather than fetched. HDC routing is
  /// one fact about the machine, not a fact about Viewer, and every surface
  /// that re-asked for it paid a probe and still went stale the moment the
  /// user looked away. The App keeps one live observation and hands it here.
  func refreshWorkspace(
    deviceObservation: DeviceListPresentation
  ) async -> UIDumpWorkspacePresentation
  func recapture(target: UIDumpTargetPresentation) async -> ViewerCaptureSubmissionResult
  /// Reads the immutable Viewer Artifact set produced by an existing terminal
  /// Job. This is a bounded read only: it never submits or runs an operation.
  func loadHistoricalCapture(
    jobID: String,
    targetID: String,
    bindingRevision: Int
  ) async -> ViewerCaptureSubmissionResult
  func advancedDump(
    target: UIDumpTargetPresentation,
    selection: ViewerAdvancedDumpSelection
  ) async -> ViewerAdvancedDumpSubmissionResult
  func cancel(jobID: String) async -> Bool
}

public extension UIDumpApplicationProviding {
  func loadHistoricalCapture(
    jobID _: String,
    targetID _: String,
    bindingRevision _: Int
  ) async -> ViewerCaptureSubmissionResult {
    .failed("This Viewer provider cannot read historical captures")
  }
}

public enum ViewerCaptureRequestBuilder {
  /// Viewer needs a current screenshot and component tree, not a prolonged
  /// diagnostic-log window. The published operation permits one second, so
  /// keep the Viewer capture bounded to its shortest truthful interval.
  public static let durationSeconds = DiagnosticCapturePreset.shortCaptureDurationSeconds

  public static func request(target: UIDumpTargetPresentation, nonce: String) throws -> RuntimeOperationRequest {
    try RuntimeOperationRequest(
      requestID: "viewer-capture-ui-\(nonce)",
      idempotencyKey: "viewer-capture-ui-\(nonce)",
      target: DurableTargetReference(
        targetID: target.id, expectedBindingRevision: target.bindingRevision),
      operation: RuntimeOperationReference(id: "capture.diagnostics", version: 1),
      // A Viewer recapture needs a verified PNG and component tree. It does
      // not consume HiLog, whose buffer drain can dominate the interaction
      // on a connected device.
      inputs: DiagnosticCapturePreset.uiDump(),
      requestedOutputs: [.rawArtifacts, .derivedArtifacts, .hardwareEvidence],
      clientContext: RuntimeWorkspaceThread.clientContext(
        clientName: ArkDeckAgentClientName.debugLogsWorkspace, targetID: target.id))
  }

  public static func advancedDumpRequest(
    target: UIDumpTargetPresentation,
    selection: ViewerAdvancedDumpSelection,
    nonce: String
  ) throws -> RuntimeOperationRequest {
    try RuntimeOperationRequest(
      requestID: "viewer-advanced-dump-\(nonce)",
      idempotencyKey: "viewer-advanced-dump-\(nonce)",
      target: DurableTargetReference(
        targetID: target.id, expectedBindingRevision: target.bindingRevision),
      operation: RuntimeOperationReference(id: "capture.diagnostics", version: 1),
      inputs: try DiagnosticCapturePreset.componentDetail(
        windowID: selection.windowID,
        componentID: selection.componentID),
      requestedOutputs: [.rawArtifacts, .derivedArtifacts, .hardwareEvidence],
      clientContext: RuntimeWorkspaceThread.clientContext(
        clientName: ArkDeckAgentClientName.debugLogsWorkspace, targetID: target.id))
  }
}

public enum UIDumpApplicationFacade {
  /// Re-joins already-decoded targets against a newer device observation, so a
  /// workspace can answer an unplug from the App's shared observation without
  /// re-reading the durable target store.
  public static func rejoin(
    targets: [UIDumpTargetPresentation], with observation: DeviceListPresentation
  ) -> [UIDumpTargetPresentation] {
    UIDumpWorkspaceResponseDecoding.rejoin(targets: targets, with: observation)
  }

  public static let operationReference = "capture.diagnostics@1"
  private static let descriptor = RuntimeOperationCatalog.descriptor(reference: operationReference)!

  public static func make() -> any UIDumpApplicationProviding {
    UIDumpProductionApplicationProvider()
  }

  static func operationPresentation(availability: UIDumpRuntimeAvailability) -> UIDumpOperationPresentation {
    UIDumpOperationPresentation(
      reference: descriptor.reference,
      title: descriptor.title,
      availability: availability,
      minimumEffect: descriptor.minimumEffect.rawValue,
      permittedEffects: descriptor.permittedEffects.map(\.rawValue))
  }
}

actor UIDumpProductionApplicationProvider: UIDumpApplicationProviding {
  typealias Send = @Sendable (String, [String: JSONValue]?) async -> RuntimeXPCRequestTransport.ResultValue
  private let send: Send

  init(send: @escaping Send = { method, params in
    await RuntimeXPCRequestTransport.request(method: method, params: params)
  }) {
    self.send = send
  }

  private func request(
    method: String, params: [String: JSONValue]? = nil
  ) async -> Result<Data, ViewerTransportFailure> {
    await send(method, params).mapError { ViewerTransportFailure.transport($0.message) }
  }

  /// Measured on a 446KB screenshot: 64KB chunks cost 21.7ms, 256KB cost
  /// 7.5ms, 1MB costs 4.8ms, and 4MB costs no less than 1MB. The cost is per
  /// request (~3ms each), not per byte, so this is the point where fewer
  /// round trips stops buying anything.
  private static let artifactChunkBytes: Int64 = 1_024 * 1_024
  private static let maximumSingleArtifactBytes = 32 * 1_024 * 1_024

  func refreshWorkspace(
    deviceObservation: DeviceListPresentation
  ) async -> UIDumpWorkspacePresentation {
    async let operations = self.request(method: "operation.list")
    // `target.list` stays: it is a durable store read, not a device probe, and
    // it carries the adoption facts a candidate does not. What Viewer no
    // longer does is re-run the HDC probe — admission still requires a fresh
    // Connected route, but freshness is now a property the shared observation
    // stamps and this workspace checks, instead of an accident of having just
    // navigated here.
    async let targets = self.request(method: "target.list")
    async let jobs = request(
      method: "job.list", params: RuntimeAppReadResources.recentSummaryParams)
    return UIDumpWorkspaceResponseDecoding.presentation(
      operationResponse: await operations,
      targetResponse: await targets,
      deviceObservation: deviceObservation,
      jobResponse: await jobs)
  }

  func recapture(target: UIDumpTargetPresentation) async -> ViewerCaptureSubmissionResult {
    do {
      let nonce = UUID().uuidString.lowercased()
      let request = try ViewerCaptureRequestBuilder.request(target: target, nonce: nonce)
      let requestData = try CanonicalJSONEncoders.canonical().encode(request)
      guard let requestJSON = String(data: requestData, encoding: .utf8) else {
        return .failed("Could not encode the typed Viewer request")
      }
      let (submitted, submitMilliseconds) = try await ViewerSignpost.measure("viewer.submit") {
        try resultObject(
          await self.request(
            method: "job.submit", params: ["requestJson": .string(requestJSON)]),
          label: "Viewer capture submission")
      }
      guard let jobID = submitted["jobId"] as? String, !jobID.isEmpty else {
        return .failed("Runtime accepted Viewer capture without returning a Job ID")
      }
      let (terminal, runMilliseconds) = try await ViewerSignpost.measure("viewer.run") {
        _ = try resultObject(
          await self.request(method: "job.run", params: ["jobId": .string(jobID)]),
          label: "Viewer capture")
        return try await self.jobPresentation(jobID: jobID)
      }
      let facts = try terminalFacts(terminal, jobID: jobID, target: target)
      guard facts.state == "succeeded", !facts.outcomeUnknown,
        !facts.waitingForHuman, facts.outstandingResidueCount == 0
      else {
        return .failed("Viewer capture did not produce a safe terminal result (\(facts.state))")
      }
      return .captured(
        try await loadCapture(
          facts: facts, targetID: target.id, bindingRevision: target.bindingRevision,
          submitMilliseconds: submitMilliseconds, runMilliseconds: runMilliseconds))
    } catch let failure as ViewerTransportFailure {
      return .failed(failure.message)
    } catch let failure as ViewerArtifactFailure {
      return .failed(failure.message)
    } catch let failure as ViewerCaptureFailure {
      return .failed(failure.message)
    } catch {
      return .failed("Viewer capture failed: \(error)")
    }
  }

  func loadHistoricalCapture(
    jobID: String,
    targetID: String,
    bindingRevision: Int
  ) async -> ViewerCaptureSubmissionResult {
    guard !jobID.isEmpty, !targetID.isEmpty, bindingRevision >= 0 else {
      return .failed("Historical Viewer context is incomplete")
    }
    do {
      let target = UIDumpTargetPresentation(
        id: targetID,
        bindingRevision: bindingRevision,
        toolVersion: "history",
        adoptedAtUTC: "")
      let status = try await jobPresentation(jobID: jobID)
      let facts = try terminalFacts(status, jobID: jobID, target: target)
      guard facts.state == "succeeded", !facts.outcomeUnknown,
        !facts.waitingForHuman, facts.outstandingResidueCount == 0
      else {
        return .failed(
          "Historical Viewer Job did not finish with a confirmed capture (\(facts.state))")
      }
      return .captured(
        try await loadCapture(
          facts: facts, targetID: targetID, bindingRevision: bindingRevision))
    } catch let failure as ViewerTransportFailure {
      return .failed(failure.message)
    } catch let failure as ViewerArtifactFailure {
      return .failed(failure.message)
    } catch let failure as ViewerCaptureFailure {
      return .failed(failure.message)
    } catch {
      return .failed("Historical Viewer capture failed: \(error)")
    }
  }

  func advancedDump(
    target: UIDumpTargetPresentation,
    selection: ViewerAdvancedDumpSelection
  ) async -> ViewerAdvancedDumpSubmissionResult {
    do {
      let nonce = UUID().uuidString.lowercased()
      let request = try ViewerCaptureRequestBuilder.advancedDumpRequest(
        target: target, selection: selection, nonce: nonce)
      let requestData = try CanonicalJSONEncoders.canonical().encode(request)
      guard let requestJSON = String(data: requestData, encoding: .utf8) else {
        return .failed("Could not encode the typed Advanced Dump request")
      }
      let submitted = try resultObject(
        await self.request(
          method: "job.submit", params: ["requestJson": .string(requestJSON)]),
        label: "Advanced Dump submission")
      guard let jobID = submitted["jobId"] as? String, !jobID.isEmpty else {
        return .failed("Runtime accepted Advanced Dump without returning a Job ID")
      }
      _ = try resultObject(
        await self.request(method: "job.run", params: ["jobId": .string(jobID)]),
        label: "Advanced Dump")
      let terminal = try await jobPresentation(jobID: jobID)
      let facts = try terminalFacts(terminal, jobID: jobID, target: target)
      guard facts.state == "succeeded", !facts.outcomeUnknown,
        !facts.waitingForHuman, facts.outstandingResidueCount == 0
      else {
        return .failed("Advanced Dump did not produce a safe terminal result (\(facts.state))")
      }
      let entries = try await inventory(jobID: jobID)
      let artifact = try requiredArtifact(
        named: "advanced-dump.txt", mediaType: "text/plain", entries: entries)
      return .captured(try ViewerAdvancedDumpParser.parse(await readArtifact(artifact, jobID: jobID)))
    } catch let failure as ViewerTransportFailure {
      return .failed(failure.message)
    } catch let failure as ViewerArtifactFailure {
      return .failed(failure.message)
    } catch let failure as ViewerCaptureFailure {
      return .failed(failure.message)
    } catch {
      return .failed("Advanced Dump failed: \(error)")
    }
  }

  // Run/status responses are acknowledgements. Only the current job.show
  // projection supplies target identity, unknown outcome and residue facts.
  private func jobPresentation(jobID: String) async throws -> [String: Any] {
    try await RuntimeAppReadResources.statusPresentation(jobID: jobID) { method, params in
      try await self.request(method: method, params: params).get()
    }
  }

  func cancel(jobID: String) async -> Bool {
    guard let result = try? await resultObject(
      self.request(method: "job.cancel", params: ["jobId": .string(jobID)]),
      label: "Viewer cancellation")
    else { return false }
    return result["cancelRequested"] as? Bool == true
  }

  private func loadCapture(
    facts: ViewerTerminalFacts,
    targetID: String,
    bindingRevision: Int,
    submitMilliseconds: Double = 0,
    runMilliseconds: Double = 0
  ) async throws -> ViewerCapture {
    let (selection, listMilliseconds) = try await ViewerSignpost.measure("viewer.artifactList") {
      let entries = try await inventory(jobID: facts.jobID)
      let screenshot = try requiredArtifact(
        named: "screenshot.png", mediaType: "image/png", entries: entries)
      let tree = try requiredArtifact(
        named: "ui-tree.json", mediaType: "application/json", entries: entries)
      let rawDump = try optionalArtifact(
        named: "ui-dump.json", mediaType: "application/json", entries: entries)
      let total = ([screenshot, tree] + (rawDump.map { [$0] } ?? []))
        .reduce(Int64(0)) { $0 + $1.byteCount }
      guard total <= Int64(UIDumpOfflineInspector.maximumCaptureBytes) else {
        throw ViewerArtifactFailure(
          message: "Viewer Artifact set exceeds its in-memory safety limit")
      }
      return (screenshot: screenshot, tree: tree, rawDump: rawDump)
    }
    let screenshot = selection.screenshot
    let tree = selection.tree
    let rawDump = selection.rawDump
    let (payload, readMilliseconds) = try await ViewerSignpost.measure("viewer.artifactRead") {
      let screenshotData = try await readArtifact(screenshot, jobID: facts.jobID)
      let treeData = try await readArtifact(tree, jobID: facts.jobID)
      let rawDumpData: Data?
      if let rawDump {
        rawDumpData = try await readArtifact(rawDump, jobID: facts.jobID)
      } else {
        rawDumpData = nil
      }
      return (screenshotData: screenshotData, treeData: treeData, rawDumpData: rawDumpData)
    }
    let screenshotData = payload.screenshotData
    let treeData = payload.treeData
    let rawDumpData = payload.rawDumpData
    guard let capturedAtUTC = facts.finishedAtUTC, !capturedAtUTC.isEmpty else {
      throw ViewerArtifactFailure(message: "Runtime did not report a terminal Viewer capture time")
    }
    let (capture, parseMilliseconds) = try ViewerSignpost.measureSync("viewer.parse") {
      func artifact(_ metadata: ViewerArtifactMetadata, _ data: Data) throws
        -> UIDumpOfflineArtifact
      {
        try UIDumpOfflineArtifact(
          source: UIDumpOfflineSource(
            artifactID: metadata.id,
            name: metadata.name,
            mediaType: metadata.mediaType,
            sha256: metadata.sha256,
            byteCount: Int(metadata.byteCount)),
          data: data)
      }
      do {
        let inspection = try UIDumpOfflineInspector().inspect(
          UIDumpOfflineCaptureInput(
            identity: ViewerCaptureIdentity(
              jobID: facts.jobID,
              targetID: targetID,
              bindingRevision: bindingRevision,
              capturedAtUTC: capturedAtUTC),
            screenshot: try artifact(screenshot, screenshotData),
            tree: try artifact(tree, treeData),
            rawDump: try rawDump.map { metadata in
              try artifact(metadata, rawDumpData ?? Data())
            },
            observedFromUTC: nil,
            observedToUTC: capturedAtUTC))
        return inspection.capture
      } catch {
        throw ViewerArtifactFailure(
          message: "Viewer offline inspection rejected the published Artifact set: \(error)")
      }
    }
    return capture.withMetrics(
      ViewerCaptureMetrics(
        submitMilliseconds: submitMilliseconds,
        runMilliseconds: runMilliseconds,
        listMilliseconds: listMilliseconds,
        readMilliseconds: readMilliseconds,
        readBytes: screenshotData.count + treeData.count + (rawDumpData?.count ?? 0),
        parseMilliseconds: parseMilliseconds,
        nodeCount: capture.nodes.count))
  }

  private func inventory(jobID: String) async throws -> [ViewerArtifactMetadata] {
    let rows = try await RuntimeAppReadResources.artifactInventory(jobID: jobID) { method, params in
      try await self.request(method: method, params: params).get()
    }
    return try rows.map { row in
      let projection = try ArtifactResourceProjection(row)
      guard case .object(let fields) = row,
        case .string(let name)? = fields["name"], case .string(let media)? = fields["mediaType"],
        case .string(let privacy)? = fields["privacy"], case .string(let status)? = fields["status"] else {
        throw ViewerArtifactFailure(message: "Runtime returned incomplete Viewer Artifact metadata")
      }
      return ViewerArtifactMetadata(id: projection.id, name: name, mediaType: media,
        byteCount: Int64(projection.byteCount), sha256: projection.digest ?? "", privacy: privacy, status: status)
    }
  }

  private func readArtifact(_ artifact: ViewerArtifactMetadata, jobID: String) async throws -> Data {
    var bytes = Data()
    var digest = SHA256()
    var offset: Int64 = 0
    while offset < artifact.byteCount {
      let response = await self.request(
        method: "artifact.read",
        params: [
          "owner": .object(["kind": .string("job"), "id": .string(jobID)]), "artifactId": .string(artifact.id),
          "offset": .integer(offset), "maxBytes": .integer(Self.artifactChunkBytes),
          "allowSensitive": .bool(true),
        ])
      let chunk = try artifactChunk(response, artifact: artifact, expectedOffset: offset)
      guard !chunk.data.isEmpty else {
        throw ViewerArtifactFailure(message: "Runtime returned an empty non-terminal Viewer Artifact chunk")
      }
      bytes.append(chunk.data)
      digest.update(data: chunk.data)
      offset = chunk.nextOffset
      guard chunk.eof == (offset == artifact.byteCount) else {
        throw ViewerArtifactFailure(message: "Runtime Artifact end-of-file facts drifted during Viewer read")
      }
    }
    guard sha256(digest.finalize()) == artifact.sha256 else {
      throw ViewerArtifactFailure(message: "Viewer Artifact SHA-256 does not match Runtime metadata")
    }
    return bytes
  }

  private func requiredArtifact(
    named name: String, mediaType: String, entries: [ViewerArtifactMetadata]
  ) throws -> ViewerArtifactMetadata {
    let matches = entries.filter { $0.name == name }
    guard matches.count == 1 else {
      throw ViewerArtifactFailure(message: "Viewer capture is missing exactly one \(name) Artifact")
    }
    return try validated(matches[0], expectedMediaType: mediaType)
  }

  private func optionalArtifact(
    named name: String, mediaType: String, entries: [ViewerArtifactMetadata]
  ) throws -> ViewerArtifactMetadata? {
    let matches = entries.filter { $0.name == name }
    guard matches.count <= 1 else {
      throw ViewerArtifactFailure(message: "Viewer capture returned duplicate \(name) Artifacts")
    }
    return try matches.first.map { try validated($0, expectedMediaType: mediaType) }
  }

  private func validated(
    _ artifact: ViewerArtifactMetadata, expectedMediaType: String
  ) throws -> ViewerArtifactMetadata {
    guard artifact.status == "published", artifact.privacy == "sensitive",
      artifact.mediaType == expectedMediaType,
      artifact.byteCount >= 0, artifact.byteCount <= Int64(Self.maximumSingleArtifactBytes),
      isSHA256(artifact.sha256)
    else {
      throw ViewerArtifactFailure(message: "Viewer Artifact metadata failed validation for \(artifact.name)")
    }
    return artifact
  }
}

private struct ViewerTerminalFacts {
  let jobID: String
  let state: String
  let waitingForHuman: Bool
  let outcomeUnknown: Bool
  let outstandingResidueCount: Int
  let finishedAtUTC: String?
}

private struct ViewerArtifactMetadata {
  let id: String
  let name: String
  let mediaType: String
  let byteCount: Int64
  let sha256: String
  let privacy: String
  let status: String
}

private struct ViewerArtifactFailure: Error { let message: String }

enum UIDumpWorkspaceResponseDecoding {
  fileprivate static func presentation(
    operationResponse: Result<Data, ViewerTransportFailure>,
    targetResponse: Result<Data, ViewerTransportFailure>,
    deviceObservation: DeviceListPresentation,
    jobResponse: Result<Data, ViewerTransportFailure>
  ) -> UIDumpWorkspacePresentation {
    let targets = decodeTargets(targetResponse, observation: deviceObservation)
    let jobs = decodeJobs(jobResponse)
    return UIDumpWorkspacePresentation(
      operation: UIDumpApplicationFacade.operationPresentation(
        availability: decodeAvailability(operationResponse)),
      targets: targets.value ?? [], relatedJobs: jobs.value ?? [],
      targetLoadFailure: targets.failure, jobLoadFailure: jobs.failure)
  }

  private static func decodeAvailability(
    _ response: Result<Data, ViewerTransportFailure>
  ) -> UIDumpRuntimeAvailability {
    guard case .success(let data) = response,
      let entries = try? resultArray(data, label: "Operation list"),
      let entry = entries.first(where: { $0["reference"] as? String == UIDumpApplicationFacade.operationReference }),
      let availability = entry["availability"] as? String,
      let reasons = entry["reasons"] as? [String]
    else {
      let reason: String
      if case .failure(let failure) = response { reason = failure.message }
      else { reason = "capture.diagnostics@1 is missing complete availability facts" }
      return .unavailable(reasons: [reason])
    }
    return availability == "available" ? .available : .unavailable(
      reasons: reasons.isEmpty ? ["Runtime did not report an availability reason"] : reasons)
  }

  private static func decodeTargets(
    _ response: Result<Data, ViewerTransportFailure>,
    observation: DeviceListPresentation
  ) -> ViewerDecodedList<UIDumpTargetPresentation> {
    do {
      let entries = try resultArray(response.get(), label: "Target list")
      let routes = targetConnections(observation)
      var targets: [UIDumpTargetPresentation] = []
      for entry in entries {
        guard let id = entry["targetId"] as? String,
          let revision = entry["bindingRevision"] as? Int,
          let toolVersion = entry["toolVersion"] as? String,
          let adoptedAtUTC = entry["adoptedAtUtc"] as? String
        else { return ViewerDecodedList(failure: "Runtime returned a target without complete binding facts") }
        targets.append(UIDumpTargetPresentation(
          id: id,
          bindingRevision: revision,
          toolVersion: toolVersion,
          adoptedAtUTC: adoptedAtUTC,
          connection: routes.connections[id] ?? .unavailable(
            reason: routes.failure ?? "No current HDC route was reported for this target")))
      }
      return ViewerDecodedList(value: targets)
    } catch let failure as ViewerTransportFailure {
      return ViewerDecodedList(failure: failure.message)
    } catch let failure as ViewerArtifactFailure {
      return ViewerDecodedList(failure: failure.message)
    } catch {
      return ViewerDecodedList(failure: "Runtime returned an unreadable target list")
    }
  }

  /// Re-joins already-decoded targets against a newer device observation.
  ///
  /// The adoption facts in a target are durable; only the route is live. This
  /// lets a workspace answer an unplug from the shared observation alone,
  /// without re-reading the target store to learn something the target store
  /// does not know.
  static func rejoin(
    targets: [UIDumpTargetPresentation], with observation: DeviceListPresentation
  ) -> [UIDumpTargetPresentation] {
    // Not yet observed is not observed-unavailable. Overriding during the
    // first poll would flap every picker to Unavailable and back, and would
    // report an absence of measurement as a measurement.
    guard case .available = observation.availability else { return targets }
    let routes = targetConnections(observation)
    return targets.map { target in
      UIDumpTargetPresentation(
        id: target.id,
        bindingRevision: target.bindingRevision,
        toolVersion: target.toolVersion,
        adoptedAtUTC: target.adoptedAtUTC,
        connection: routes.connections[target.id] ?? .unavailable(
          reason: routes.failure ?? "No current HDC route was reported for this target"))
    }
  }

  static func targetConnection(for candidate: DeviceCandidatePresentation) -> UIDumpTargetConnection {
    guard candidate.isAuthorized else {
      let reason: String
      if candidate.stateObservationHealth == .stale {
        reason = "HDC reported \(candidate.state), but that observation is stale"
      } else {
        reason = "HDC reported \(candidate.state)"
      }
      return .unavailable(reason: reason)
    }
    return .connected
  }

  private static func targetConnections(
    _ presentation: DeviceListPresentation
  ) -> ViewerTargetConnections {
      guard case .available = presentation.availability else {
        let reason: String
        if case .unavailable(let value) = presentation.availability { reason = value }
        else { reason = "Runtime is still checking device state" }
        return ViewerTargetConnections(
          connections: [:], failure: "Could not read current device state: \(reason)")
      }

      var connections: [String: UIDumpTargetConnection] = [:]
      for candidate in presentation.candidates {
        guard let targetID = candidate.adoptedTargetID else { continue }
        guard connections[targetID] == nil else {
          return ViewerTargetConnections(
            connections: [:],
            failure: "Runtime reported more than one current route for target \(targetID)")
        }
        connections[targetID] = targetConnection(for: candidate)
      }
      return ViewerTargetConnections(connections: connections, failure: nil)
  }

  private static func decodeJobs(
    _ response: Result<Data, ViewerTransportFailure>
  ) -> ViewerDecodedList<UIDumpJobPresentation> {
    do {
      let entries = try RuntimeAppReadResources.recentJobSummaries(response.get())
      var jobs: [UIDumpJobPresentation] = []
      for entry in entries {
        guard entry["operation"] as? String == UIDumpApplicationFacade.operationReference else { continue }
        guard let id = entry["jobId"] as? String,
          let targetID = entry["targetId"] as? String,
          let state = entry["state"] as? String,
          let waitingForHuman = entry["waitingForHuman"] as? Bool,
          let outcomeUnknown = entry["outcomeUnknown"] as? Bool,
          let residue = entry["outstandingResidueCount"] as? Int
        else { return ViewerDecodedList(failure: "Runtime returned an incomplete Viewer Job") }
        jobs.append(UIDumpJobPresentation(
          id: id, targetID: targetID, state: state, waitingForHuman: waitingForHuman,
          outcomeUnknown: outcomeUnknown, outstandingResidueCount: residue,
          finishedAtUTC: entry["finishedAtUtc"] as? String))
      }
      return ViewerDecodedList(value: jobs)
    } catch let failure as ViewerTransportFailure {
      return ViewerDecodedList(failure: failure.message)
    } catch let failure as ViewerArtifactFailure {
      return ViewerDecodedList(failure: failure.message)
    } catch {
      return ViewerDecodedList(failure: "Runtime returned an unreadable Job list")
    }
  }
}

private struct ViewerTargetConnections {
  let connections: [String: UIDumpTargetConnection]
  let failure: String?
}

private struct ViewerDecodedList<Value> {
  let value: [Value]?
  let failure: String?
  init(value: [Value]) { self.value = value; failure = nil }
  init(failure: String) { value = nil; self.failure = failure }
}

private enum ViewerTransportFailure: Error, Sendable, Equatable {
  case transport(String)
  var message: String {
    switch self {
    case .transport(let value): value
    }
  }
}


private func resultObject(
  _ response: Result<Data, ViewerTransportFailure>, label: String
) throws -> [String: Any] {
  let data = try response.get()
  guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    throw ViewerArtifactFailure(message: "\(label) response was unreadable")
  }
  if let error = object["error"] as? [String: Any] {
    let code = error["code"] as? String ?? "unknown"
    let message = error["message"] as? String ?? "no message"
    throw ViewerArtifactFailure(message: "\(label) was refused: \(code) — \(message)")
  }
  guard object["ok"] as? Bool == true, let result = object["result"] as? [String: Any] else {
    throw ViewerArtifactFailure(message: "\(label) response was incomplete")
  }
  return result
}

private func resultArray(_ data: Data, label: String) throws -> [[String: Any]] {
  guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    throw ViewerArtifactFailure(message: "\(label) response was unreadable")
  }
  if let error = object["error"] as? [String: Any] {
    let code = error["code"] as? String ?? "unknown"
    let message = error["message"] as? String ?? "no message"
    throw ViewerArtifactFailure(message: "\(label) was refused: \(code) — \(message)")
  }
  guard object["ok"] as? Bool == true, let result = object["result"] as? [[String: Any]] else {
    throw ViewerArtifactFailure(message: "\(label) response was incomplete")
  }
  return result
}

private func terminalFacts(
  _ values: [String: Any], jobID: String, target: UIDumpTargetPresentation
) throws -> ViewerTerminalFacts {
  guard values["jobId"] as? String == jobID,
    values["targetId"] as? String == target.id,
    values["operation"] as? String == UIDumpApplicationFacade.operationReference,
    let state = values["state"] as? String,
    let waitingForHuman = values["waitingForHuman"] as? Bool,
    let outcomeUnknown = values["outcomeUnknown"] as? Bool,
    let residue = values["outstandingResidueCount"] as? Int
  else { throw ViewerArtifactFailure(message: "Runtime returned incomplete terminal Viewer Job facts") }
  return ViewerTerminalFacts(
    jobID: jobID, state: state, waitingForHuman: waitingForHuman,
    outcomeUnknown: outcomeUnknown, outstandingResidueCount: residue,
    finishedAtUTC: values["finishedAtUtc"] as? String)
}

private func artifactChunk(
  _ response: Result<Data, ViewerTransportFailure>,
  artifact: ViewerArtifactMetadata,
  expectedOffset: Int64
) throws -> (data: Data, nextOffset: Int64, eof: Bool) {
  let chunk = try ArtifactReadProjection(RuntimeAppReadResources.result(response.get()))
  guard chunk.artifactID == artifact.id, chunk.digest == artifact.sha256,
    Int64(chunk.offset) == expectedOffset, Int64(chunk.totalByteCount) == artifact.byteCount else {
    throw ViewerArtifactFailure(message: "Runtime returned drifting Viewer Artifact chunk facts")
  }
  return (chunk.bytes, Int64(chunk.nextOffset), chunk.nextOffset == chunk.totalByteCount)
}

private func int64(_ value: Any?) -> Int64? {
  if let value = value as? Int64 { return value }
  if let value = value as? Int { return Int64(value) }
  if let value = value as? NSNumber { return value.int64Value }
  return nil
}

private func isSHA256(_ value: String) -> Bool {
  value.range(of: #"^[0-9a-f]{64}$"#, options: .regularExpression) != nil
}

private func sha256(_ digest: SHA256.Digest) -> String {
  digest.map { String(format: "%02x", $0) }.joined()
}
