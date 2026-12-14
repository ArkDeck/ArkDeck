// HDC server endpoint selection (source, selection, selector).
//
// Pure move out of HDCProduction.swift (CHG-2026-047 T06): bytes are
// unchanged apart from this header and the shared import block. The
// dispatch-security core (semantic bindings, prepared commands, dispatch
// permits, lifecycle executor) deliberately stays in HDCProduction.swift:
// its private/fileprivate web is a load-bearing anti-forgery boundary.

import ArkDeckProcess
import CryptoKit
import Darwin
import Foundation

public enum HDCServerEndpointSource: String, Sendable, Equatable {
  case explicit
  case inheritedEnvironment
  case `default`
}

public enum HDCServerEndpointSelectionError: Error, Sendable, Equatable {
  case invalidExplicitEndpoint(String)
  case invalidInheritedPort(String)
}

package struct HDCServerEndpointSelection: Sendable, Equatable {
  package static let defaultPort = 8710

  public let endpoint: HDCServerEndpoint
  public let source: HDCServerEndpointSource
  package let childEnvironment: [String: String]

  public init(
    endpoint: HDCServerEndpoint,
    source: HDCServerEndpointSource,
    childEnvironment: [String: String]
  ) {
    self.endpoint = endpoint
    self.source = source
    self.childEnvironment = childEnvironment
  }

  /// `OHOS_HDC_SERVER_PORT` selects only a port. Preserve an explicitly
  /// selected host as well by binding endpoint-sensitive read-only probes to
  /// the registered `-s <endpoint>` form.
  func argumentsForEndpointSensitiveProbe(_ arguments: [String]) -> [String] {
    guard source == .explicit else { return arguments }
    return ["-s", endpoint.rawValue] + arguments
  }
}

package enum HDCServerEndpointSelector {
  /// Explicit endpoint wins, followed by the inherited HDC port, then the
  /// documented default.  The inherited environment is an input snapshot, not
  /// a global process mutation.
  public static func select(
    explicitEndpoint: String? = nil,
    inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> HDCServerEndpointSelection {
    if let explicitEndpoint {
      guard let port = port(in: explicitEndpoint) else {
        throw HDCServerEndpointSelectionError.invalidExplicitEndpoint(explicitEndpoint)
      }
      return HDCServerEndpointSelection(
        endpoint: HDCServerEndpoint(explicitEndpoint),
        source: .explicit,
        childEnvironment: ["OHOS_HDC_SERVER_PORT": String(port)]
      )
    }

    if let inheritedPort = inheritedEnvironment["OHOS_HDC_SERVER_PORT"] {
      guard let port = validPort(inheritedPort) else {
        throw HDCServerEndpointSelectionError.invalidInheritedPort(inheritedPort)
      }
      return HDCServerEndpointSelection(
        endpoint: HDCServerEndpoint("127.0.0.1:\(port)"),
        source: .inheritedEnvironment,
        childEnvironment: ["OHOS_HDC_SERVER_PORT": String(port)]
      )
    }

    return HDCServerEndpointSelection(
      endpoint: HDCServerEndpoint("127.0.0.1:\(HDCServerEndpointSelection.defaultPort)"),
      source: .default,
      childEnvironment: ["OHOS_HDC_SERVER_PORT": String(HDCServerEndpointSelection.defaultPort)]
    )
  }

  /// Explicit pass-through of an inherited `OHOS_HDC_SERVER_PORT` for hdc
  /// dispatch that runs outside a selected endpoint (runtime actions, flash
  /// loader transitions). The spawn base environment is a closed allowlist,
  /// so the port has to be named here or the child would silently address
  /// the default server. An invalid inherited value is dropped, not
  /// forwarded: these callers must keep dispatching against the documented
  /// default rather than exporting a value the selector would reject.
  package static func inheritedPortChildEnvironment(
    inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment
  ) -> [String: String] {
    #if DEBUG && ARKDECK_ARKSIM
    if let lab = ArkSimHDCSelection.current { return lab.server.childEnvironment }
    #endif
    guard let inherited = inheritedEnvironment["OHOS_HDC_SERVER_PORT"],
      let port = validPort(inherited)
    else { return [:] }
    return ["OHOS_HDC_SERVER_PORT": String(port)]
  }

  private static func port(in endpoint: String) -> Int? {
    guard !endpoint.contains("\0"),
      let separator = endpoint.lastIndex(of: ":"),
      separator != endpoint.startIndex,
      separator < endpoint.index(before: endpoint.endIndex)
    else { return nil }
    return validPort(String(endpoint[endpoint.index(after: separator)...]))
  }

  private static func validPort(_ value: String) -> Int? {
    guard let port = Int(value), (1...65_535).contains(port) else { return nil }
    return port
  }
}

/// Module-internal process request. The public HDC surface never exposes an
/// argv-bearing command: production callers use only registered probes with
/// their required identity preconditions, while lifecycle argv is assembled
/// only by the confirmed executor. Legacy `checkserver`/`-v` entry points stay
/// internal for package compatibility contracts.
/// It intentionally has no fallback to PATH or a settings object.

#if DEBUG && ARKDECK_ARKSIM
/// Local headless integration build only. The Lab marker selects a mode,
/// never a device identity. Authentication may not have happened yet.
package struct ArkSimHDCSelection: Sendable {
  package static let current = Self(environment: ProcessInfo.processInfo.environment)
  package let server: HDCServerEndpointSelection
  private let registryRoot: URL

  init?(environment: [String: String]) {
    guard let home = environment["HOME"], home.hasPrefix("/"), home != "/",
      environment["CFFIXED_USER_HOME"] == home, environment["TMPDIR"] == home,
      environment["ARKSIM_HOME"] == home + "/sim",
      environment["ARKDECK_ARKSIM_SESSION"] == home + "/sim/instances/dayu200/hdc-session.json",
      let path = environment["ARKDECK_HDC_PATH"], path.hasPrefix("/"),
      path == URL(filePath: path).resolvingSymlinksInPath().standardizedFileURL.path,
      let raw = environment["OHOS_HDC_SERVER_PORT"], let port = UInt16(raw),
      port >= 1024, port != HDCServerEndpointSelection.defaultPort, String(port) == raw,
      let selection = try? HDCServerEndpointSelector.select(inheritedEnvironment: environment)
    else { return nil }
    server = selection
    registryRoot = URL(filePath: home).resolvingSymlinksInPath().standardizedFileURL
      .appending(path: "Library/Application Support/ArkDeck/Bootstrap/v1")
  }

  package func permits(endpoint: HDCServerEndpoint, path: String, sha256: String) -> Bool {
    // Bootstrap verifies and relocates the SDK into its content-addressed
    // directory. The retained launch and both scans bind that exact copy.
    let file = URL(filePath: path)
    return endpoint == server.endpoint && file.lastPathComponent == "hdc"
      && file.resolvingSymlinksInPath().standardizedFileURL.path == path
      && file.deletingLastPathComponent().deletingLastPathComponent().path == registryRoot.path
      && sha256 == HDCSupervisorObservationProbeCatalog.openAtomTargetExecutableSHA256
  }
}
#endif
