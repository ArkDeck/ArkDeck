import Foundation

/// Single owner for device-scoped HDC target binding (`-t <connectKey>`).
///
/// Centralizing target-flag construction here turns the prose rule
/// ("every device-scoped HDC command must bind `-t <connectKey>` via one helper")
/// into a typed API enforced structurally by `ArchitectureBoundaryContractTests`.
package enum HDCDeviceArguments {
  package enum ValidationError: Error, Sendable, Equatable {
    case emptyConnectKey
    case emptyCommand
  }

  /// Prepends `["-t", connectKey]` to a device-scoped HDC subcommand.
  package static func targeting(connectKey: String, command: [String]) -> [String] {
    precondition(!connectKey.isEmpty, "device-scoped HDC command requires a non-empty connectKey")
    precondition(!command.isEmpty, "device-scoped HDC command requires a non-empty command")
    return ["-t", connectKey] + command
  }

  /// Throwing variant for optional or untrusted target routing state.
  package static func targetingValidated(
    connectKey: String?,
    command: [String]
  ) throws -> [String] {
    guard let connectKey,
      !connectKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      throw ValidationError.emptyConnectKey
    }
    guard !command.isEmpty else {
      throw ValidationError.emptyCommand
    }
    return ["-t", connectKey] + command
  }

  /// Replaces the target connect key with a fixed sentinel before disclosing argv.
  package static func redactedForDisclosure(_ arguments: [String]) -> [String] {
    var disclosed = arguments
    if disclosed.count >= 2, disclosed[0] == "-t" {
      disclosed[1] = "<redacted-connect-key>"
    }
    return disclosed
  }
}
