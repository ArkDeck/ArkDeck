// swift-tools-version: 6.4

import PackageDescription
import Foundation

// The native product is available only with a matching staged ArkTrace SDK.
let nativeTraceSDK = ProcessInfo.processInfo.environment["ARKTRACE_RUST_XCFRAMEWORK"] != nil
let nativeTraceDependencies: [Target.Dependency] = nativeTraceSDK
  ? [.product(name: "ArkTraceRustRuntime", package: "ArkTrace")] : []
let nativeTraceSettings: [SwiftSetting] = nativeTraceSDK
  ? [.define("ARKTRACE_NATIVE_RUNTIME")] : []

// Pure macOS + pure Swift architecture (CHG-2026-089): the App side
// (ArkDeckClientKit, ArkDeckCore, ArkDeckTraceAdapter) and the Runtime /
// Daemon / CLI layers live here under strict dependency rules enforced by
// ArchitectureBoundaryContractTests. ArkDeck.app links only ClientKit, Core,
// and TraceAdapter and communicates with arkdeck-agentd over signed XPC.

// What Xcode 27 turns on for new Swift code, for every target. Approachable
// concurrency: a nonisolated async function runs on its caller's actor unless
// it is marked @concurrent, and a conformance takes the isolation of its type.
// It changes how those functions are called, so every target that links them
// compiles with it. Member import visibility: a file sees only the members of
// modules it imports itself.
let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
  .enableUpcomingFeature("InferIsolatedConformances"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "ArkDeckKit",
  platforms: [.macOS(.v27)],
  products: [
    .library(name: "ArkDeckClientKit", targets: ["ArkDeckClientKit"]),
    .library(name: "ArkDeckCore", targets: ["ArkDeckCore"]),
    .library(name: "ArkDeckProcess", targets: ["ArkDeckProcess"]),
    .library(name: "ArkDeckRuntime", targets: ["ArkDeckRuntime"]),
    .library(name: "ArkDeckOpenHarmony", targets: ["ArkDeckOpenHarmony"]),
    .library(name: "ArkDeckWorkflows", targets: ["ArkDeckWorkflows"]),
    .library(name: "ArkDeckStorage", targets: ["ArkDeckStorage"]),
    .library(name: "ArkDeckTraceAdapter", targets: ["ArkDeckTraceAdapter"]),
    .executable(name: "arkdeck", targets: ["ArkDeckCLI"]),
    .library(name: "ArkDeckAgentDaemon", targets: ["ArkDeckAgentDaemon"]),
    .library(name: "ArkDeckAgentClient", targets: ["ArkDeckAgentClient"]),
    .library(name: "ArkDeckBootstrap", targets: ["ArkDeckBootstrap"]),
    .library(name: "ArkDeckLaunchAgent", targets: ["ArkDeckLaunchAgent"]),
    .executable(name: "arkdeck-agentd", targets: ["ArkDeckAgentDaemonMain"]),
    .executable(name: "ArkDeckJournalCrashFixture", targets: ["ArkDeckJournalCrashFixture"]),
    .executable(name: "ArkDeckRuntimePortFixture", targets: ["ArkDeckRuntimePortFixture"]),
    .executable(name: "ArkDeckFakeHDCFixture", targets: ["ArkDeckFakeHDCFixture"]),
    .executable(name: "ArkDeckEngineCrashFixture", targets: ["ArkDeckEngineCrashFixture"]),
    .executable(name: "ArkDeckRuntimeSoakFixture", targets: ["ArkDeckRuntimeSoakFixture"]),
    .executable(name: "ArkDeckFakeHapSignerFixture", targets: ["ArkDeckFakeHapSignerFixture"]),
  ],
  dependencies: [
    .package(
      url: "https://github.com/orlandos-nl/Citadel.git",
      exact: "0.12.1"),
    .package(
      url: "https://github.com/Wellz26/swift-nio-ssh.git",
      exact: "0.3.4"),
    .package(
      url: "https://github.com/apple/swift-nio.git",
      exact: "2.101.3"),
    .package(
      url: "https://github.com/apple/swift-crypto.git",
      exact: "3.15.1"),
    .package(
      url: "https://github.com/apple/swift-log.git",
      exact: "1.15.0"),
    .package(
      url: "https://github.com/ArkDeck/ArkForge.git",
      revision: "7acffa36dee527e9b2679b93d922cde54c369971"),
    .package(
      url: "https://github.com/ArkDeck/ArkTrace.git",
      revision: "1d0e02fbe571fe5af6a99b6fe2b3c764fc488400"),
  ],
  targets: [
    // The App's client library. It carries the App-side SSH remote build
    // source, so the SSH stack is linked here.
    .target(
      name: "ArkDeckClientKit",
      dependencies: [
        "ArkDeckCore",
        .product(name: "Citadel", package: "Citadel"),
        .product(name: "Crypto", package: "swift-crypto"),
        .product(name: "NIOCore", package: "swift-nio"),
        .product(name: "NIOSSH", package: "swift-nio-ssh"),
        .product(name: "Logging", package: "swift-log"),
      ],
      swiftSettings: swiftSettings),
    .target(
      name: "ArkDeckCore",
      swiftSettings: swiftSettings + [.strictMemorySafety()]),
    .target(
      name: "ArkDeckProcess",
      dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings + [.strictMemorySafety()]),
    .target(
      name: "ArkDeckRuntime",
      dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings),
    .target(
      name: "ArkDeckOpenHarmony",
      dependencies: ["ArkDeckCore", "ArkDeckProcess"],
      swiftSettings: swiftSettings),
    // The runtime control plane and providers. The harness plane was removed
    // by CHG-2026-064: decisions come from external agents through the
    // published caller surface, so no target may reintroduce an in-process
    // decision plane (see ArchitectureBoundaryContractTests).
    .target(
      name: "ArkDeckWorkflows",
      dependencies: [
        "ArkDeckClientKit",
        "ArkDeckCore", "ArkDeckProcess", "ArkDeckRuntime", "ArkDeckOpenHarmony",
        "ArkDeckStorage",
        .product(name: "ArkForgeProtocol", package: "ArkForge"),
        .product(name: "ArkForgeClient", package: "ArkForge"),
      ],
      exclude: ["AgentComposition"],
      resources: [
        .copy("../../Resources/OpenHarmonyNativeCodeSign")
      ],
      swiftSettings: swiftSettings,
      linkerSettings: [
        .linkedFramework("Security"),
        .linkedFramework("LocalAuthentication"),
      ]),
    // Product composition above the runtime plane: the runtime-owned isolated
    // workspace machinery, the flash evolution campaign host, and the native
    // agent-chat composition. This target lives under
    // Sources/ArkDeckWorkflows/AgentComposition as a carve-out so
    // ArkDeckWorkflows itself never gains a composition edge.
    .target(
      name: "ArkDeckAgentComposition",
      dependencies: [
        "ArkDeckCore", "ArkDeckProcess", "ArkDeckRuntime", "ArkDeckStorage",
        "ArkDeckWorkflows", "ArkDeckAgentClient",
      ],
      path: "Sources/ArkDeckWorkflows/AgentComposition",
      swiftSettings: swiftSettings),
    .target(
      name: "ArkDeckStorage",
      dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings,
      linkerSettings: [.linkedLibrary("sqlite3")]),
    // ArkTrace owns every shared engine source. ArkDeck keeps only its fixed
    // product profile and app-bundle adapter in this target.
    .target(
      name: "ArkDeckTraceAdapter",
      dependencies: [
        .product(name: "ArkTraceAppSupport", package: "ArkTrace"),
        .product(name: "ArkTraceCore", package: "ArkTrace"),
        .product(name: "ArkTraceRuntime", package: "ArkTrace"),
      ] + nativeTraceDependencies,
      swiftSettings: swiftSettings + nativeTraceSettings),
    .executableTarget(
      name: "ArkDeckCLI",
      dependencies: [
        "ArkDeckClientKit", "ArkDeckCore", "ArkDeckRuntime", "ArkDeckWorkflows",
        "ArkDeckAgentComposition", "ArkDeckAgentClient", "ArkDeckBootstrap",
        "ArkDeckLaunchAgent",
      ],
      swiftSettings: swiftSettings),
    .target(
      name: "ArkDeckAgentDaemon",
      dependencies: ["ArkDeckClientKit", "ArkDeckCore", "ArkDeckStorage", "ArkDeckWorkflows"],
      swiftSettings: swiftSettings),
    .target(
      name: "ArkDeckAgentClient",
      dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings),
    // Current-user, pre-daemon typed bundle/tool registry shared by both
    // executable composition roots. It owns no launchd command surface and
    // grants no Runtime execution authority.
    .target(
      name: "ArkDeckBootstrap",
      dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings,
      linkerSettings: [.linkedFramework("Security")]),
    .target(
      name: "ArkDeckLaunchAgent",
      dependencies: [
        "ArkDeckCore",
        .product(name: "ArkForgeClient", package: "ArkForge"),
      ],
      path: "LaunchAgents",
      exclude: ["README.md"],
      resources: [.copy("com.arkdeck.agentd.plist")],
      swiftSettings: swiftSettings,
      linkerSettings: [.linkedFramework("Security")]),
    .executableTarget(
      name: "ArkDeckAgentDaemonMain",
      dependencies: [
        "ArkDeckAgentDaemon", "ArkDeckAgentComposition", "ArkDeckClientKit", "ArkDeckCore",
        "ArkDeckBootstrap", "ArkDeckLaunchAgent", "ArkDeckRuntime", "ArkDeckStorage",
        "ArkDeckTraceAdapter", "ArkDeckWorkflows",
      ],
      swiftSettings: swiftSettings),
    .executableTarget(
      name: "ArkDeckJournalCrashFixture",
      dependencies: ["ArkDeckCore", "ArkDeckStorage"],
      path: "Tests/ArkDeckJournalCrashFixture",
      swiftSettings: swiftSettings),
    .executableTarget(
      name: "ArkDeckRuntimePortFixture",
      dependencies: ["ArkDeckRuntime"],
      path: "Tests/ArkDeckRuntimePortFixture",
      swiftSettings: swiftSettings),
    // The fake HDC the App UI tests point the App at.
    .executableTarget(
      name: "ArkDeckFakeHDCFixture",
      path: "Tests/ArkDeckFakeHDCFixture",
      swiftSettings: swiftSettings),
    .executableTarget(
      name: "ArkDeckEngineCrashFixture",
      dependencies: [
        "ArkDeckBootstrap", "ArkDeckCore", "ArkDeckOpenHarmony", "ArkDeckStorage",
        "ArkDeckWorkflows", "ArkDeckLaunchAgent",
      ],
      path: "Tests/ArkDeckEngineCrashFixture",
      swiftSettings: swiftSettings),
    .executableTarget(
      name: "ArkDeckRuntimeSoakFixture",
      dependencies: [
        "ArkDeckAgentClient", "ArkDeckAgentDaemon", "ArkDeckCore", "ArkDeckOpenHarmony",
        "ArkDeckStorage", "ArkDeckWorkflows",
      ],
      path: "Tests/ArkDeckRuntimeSoakFixture",
      swiftSettings: swiftSettings),
    .executableTarget(
      name: "ArkDeckFakeHapSignerFixture",
      path: "Tests/ArkDeckFakeHapSignerFixture",
      swiftSettings: swiftSettings),
    .testTarget(
      name: "ArkDeckClientKitTests", dependencies: ["ArkDeckClientKit", "ArkDeckCore"],
      swiftSettings: swiftSettings),
    .testTarget(
      name: "ArkDeckCoreTests", dependencies: ["ArkDeckCore"],
      swiftSettings: swiftSettings),
    .testTarget(
      name: "ArkDeckTraceAdapterTests",
      dependencies: [
        "ArkDeckTraceAdapter",
        .product(name: "ArkTraceAppSupport", package: "ArkTrace"),
        .product(name: "ArkTraceCore", package: "ArkTrace"),
        .product(name: "ArkTraceRuntime", package: "ArkTrace"),
      ] + nativeTraceDependencies,
      swiftSettings: swiftSettings + nativeTraceSettings),
    .testTarget(
      name: "ArkDeckContractTests",
      dependencies: [
        "ArkDeckClientKit",
        "ArkDeckCore",
        "ArkDeckProcess",
        .product(name: "ArkForgeProtocol", package: "ArkForge"),
        .product(name: "ArkForgeClient", package: "ArkForge"),
        "ArkDeckRuntime",
        "ArkDeckOpenHarmony",
        "ArkDeckWorkflows",
        "ArkDeckAgentComposition",
        "ArkDeckStorage",
        "ArkDeckAgentDaemon",
        "ArkDeckAgentClient",
        "ArkDeckBootstrap",
        "ArkDeckLaunchAgent",
        "ArkDeckCLI",
        "ArkDeckFakeHDCFixture",
        "ArkDeckFakeHapSignerFixture",
      ],
      exclude: [
        "Fixtures/CLI",
        "Fixtures/ControlFrames",
        "Fixtures/RetiredDurableFormats",
        "Fixtures/SessionStorage",
        "Fixtures/Unicode",
      ],
      resources: [
        // Golden resource declaration is owned by TASK-I5-001 (CHG-2026-005). `.copy` preserves
        // the versioned `Golden/<version>/...` directory tree inside Bundle.module so registry
        // paths stay valid and future pack versions cannot collide.
        .copy("Fixtures/HDC/Golden"),
        .copy("Fixtures/HDC/Probes"),
      ],
      swiftSettings: swiftSettings),
  ]
)
