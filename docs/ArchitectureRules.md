# ArkDeck Architecture Rules

> Status: current（CHG-2026-089 收敛为纯 macOS + 纯 Swift 架构，取代 CHG-2026-074 / CHG-2026-078；
> 2026-08-19 CHG-2026-064 起进程内决策平面永久移除；ADR-0008 typed-only agent surface 同一世界观）。
> 执法点：`apple/Packages/ArkDeckKit/Package.swift` 的依赖声明（编译器强制）+
> `apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/ArchitectureBoundaryContractTests.swift`（结构测试）。
> 本文只描述**模块边界**；设备安全边界、三阶段 `RuntimeCapability` 与恢复证明见 Constitution 与 ADR。

ArkDeck 的长期形态不是 Agent Framework，而是被外部 agent 与 macOS App 调用的权威执行层
（CHG-2026-064 移除了进程内决策平面）：

```text
External agent / macOS App decides   (Claude Code / Codex / ArkDeck.app)
    ↓  (typed request over XPC / CLI)
Pure Swift Runtime executes          (arkdeck-agentd: admission / job / journal / capability)
    ↓
Provider operates                    (hdc / build.sh / git / analyzer / ArkForge IPC lowering)
    ↓
Artifact proves
```

## 1. 模块分层（纯 macOS + 纯 Swift）

ArkDeck 收敛为纯 macOS + 纯 Swift 架构（CHG-2026-089）：GUI App 与 Runtime/Daemon/CLI
同在 `apple/Packages/ArkDeckKit/` 下按严格分层组织，但**进程与链接边界绝不跨越**：

```mermaid
graph TD
    APP[ArkDeck.app<br/>Xcode App + UI 测试] --> CLIENTKIT
    APP --> TRACE[ArkDeckTraceAdapter<br/>纯 Swift ArkTrace 产品配置]
    CLIENTKIT[ArkDeckClientKit<br/>App XPC/IPC transport + 展示/读模型 + facade] --> CORE
    CORE[ArkDeckCore<br/>catalog/JobState/Capability/Target<br/>single-v1 请求 DTO]
    CLIENTKIT -. XPC com.arkdeck.agentd .-> AGENTD[Swift arkdeck-agentd]
    AGENTD --> DAEMON[ArkDeckAgentDaemon]
    AGENTD --> COMP[ArkDeckAgentComposition]
    AGENTD --> LAUNCH[ArkDeckLaunchAgent]
    AGENTD --> BOOT[ArkDeckBootstrap]
    DAEMON --> WF[ArkDeckWorkflows]
    COMP --> WF
    WF --> RT[ArkDeckRuntime]
    WF --> OH[ArkDeckOpenHarmony]
    WF --> STO[ArkDeckStorage]
    WF --> PROC[ArkDeckProcess]
    WF --> AF[ArkForgeProtocol / ArkForgeClient]
    OH --> PROC
    CLI[arkdeck CLI / ArkDeckCLI] --> WF
    CLI --> COMP
    CLI --> AGENTCLIENT[ArkDeckAgentClient]
    CLI --> LAUNCH
    CLI --> BOOT
```

要点：

- **不存在进程内决策平面**（CHG-2026-064）。`ArkDeckHarness` target 永久禁止；
  任何调用方（人、App、外部 agent）进入执行的唯一门是「已发布 operation reference +
  typed inputs 经 admission」。
- **App 与 Runtime 严格分离**：`ArkDeck.app` 只链接并 import `ArkDeckClientKit`、`ArkDeckCore`、
  `ArkDeckTraceAdapter`（UI 测试 target 仅 `ArkDeckClientKit`、`ArkDeckCore`），只认独立 daemon
  身份（`com.arkdeck.agentd`，版本与 build 号精确匹配）；禁止将 `ArkDeckWorkflows` 或任何
  Runtime/Storage/Daemon 模块直接链接进 GUI App；过渡期的 façade 身份（`com.arkdeck.agentd.facade`）
  继续禁止。
- **单向适配原则**：共享协议 DTO 下沉在 `ArkDeckCore`；`ArkDeckClientKit` 对 `ArkDeck.app` 的公开契约保持稳定。
- **外部 ArkForge 协议边界**：Rockchip USB/Loader lowering 仍完全归外部 `ArkForge.bundle`（`arkforged`）所有；
  Swift Runtime 仅通过 pinned SwiftPM SDK（`ArkForgeProtocol` / `ArkForgeClient`）消费协议，不在仓内引入 Rust/Cargo，
  也不在产品 Swift 代码中构造厂商 Rockchip argv。

## 2. Dependency Rules（允许的 import 上限）

一个 target 可以少 import，不可多 import。完整矩阵以
`ArchitectureBoundaryContractTests.allowedImports` 为准本：

```text
Core              → (nothing)
ClientKit         → Core
TraceAdapter      → (nothing in ArkDeckKit; 纯 Swift ArkTrace 外部包)
Process           → Core
Runtime           → Core
OpenHarmony       → Core, Process
Storage           → Core
AgentClient       → Core
Bootstrap         → Core
LaunchAgent       → Core (+ ArkForgeClient)
Workflows         → ClientKit, Core, Process, Runtime, OpenHarmony, Storage (+ ArkForgeProtocol/Client)
AgentComposition  → Core, Process, Runtime, Storage, Workflows, AgentClient
AgentDaemon       → ClientKit, Core, Storage, Workflows
CLI               → ClientKit, Core, Runtime, Workflows, AgentComposition, AgentClient, Bootstrap, LaunchAgent
AgentDaemonMain   → AgentDaemon, AgentComposition, ClientKit, Core, Bootstrap, LaunchAgent, Runtime, Storage, TraceAdapter, Workflows
App (apple/ArkDeck.xcodeproj) → ClientKit, Core, TraceAdapter (UI 测试 target: ClientKit, Core)
```

## 3. Ownership Rules（事实源唯一）

| 事实 | Owner | 载体 |
|---|---|---|
| Runtime Job 状态与时间线 | Runtime (`RuntimeJobEngine`) | `jobs/<jobID>/journal.jsonl` + `record.json` 快照 |
| Artifact 字节与元数据 | `RuntimeArtifactStore` | `artifacts/<jobID>/index.json`；调用方只经 lease/ID 引用 |
| Capability (`RuntimeCapability`) | Runtime | `RuntimeCapabilityStore`（唯一 enforcement：engine 三相 preauthorize/consume/recordOutcome） |
| Recovery (runtime job) | Runtime | engine 的 `recoverPersistedJobs`/`reconcile`（Storage 只出机制原语） |
| Evolution 隔离工作区 | `EvolutionWorkspaceManager`（组合层） | `evolution-workspaces/<id>`，按值拷贝、路径必须窄于源 profile |

引用链：`jobID → journal/artifacts`。外部 agent 对 job/artifact 只持引用，
补丁向主树的晋升走维护者 review PR。历史 `harness/` SQLite 目录为只读遗留，
不再有 owner（CHG-2026-064）。

## 4. Forbidden Rules（结构测试逐条钉死）

```text
ArkDeckHarness target 或 Sources/ArkDeckHarness 回归（CHG-2026-064）
Package.swift 声明 §2 矩阵之外的未知 target 或任意跨层依赖边
任何模块公开 API -> command: String / shell script     (typed argv-only)
任何模型面（模型网关符号/ARKDECK_HARNESS_MODEL_/厂商端点/Bearer 凭据）
App 的代码要求接受 façade 身份 com.arkdeck.agentd.facade
App 链接或 import ClientKit、Core、TraceAdapter 之外的 ArkDeckKit 产品（禁止直连 Workflows/Runtime/Daemon/Storage）
产品 Swift 代码直接构造 Rockchip 写/读命令词（归 arkforged 所有，CHG-2026-059）
```

文件级 import 扫描不是 manifest 检查的冗余：SwiftPM 允许同包未声明依赖的 import
通过编译，测试是那个洞的唯一护栏。

## 5. Evolution 边界

Evolution 可以：隔离工作区内 patch/build/test/deploy/verify（全部走
catalog typed operation + `RuntimeJobEngine` admission）。

Evolution 不能：碰 primary tree 的 ref（派生 profile `sourceControlPreset: nil`，
git 面只有 status/diff/stash-create + 只读 plumbing）、自动 merge/push、
绕过 review（晋升 = 维护者 review PR）、扩权
（`EvolutionWorkspacePolicy` 拒绝可破坏操作，scope 必须窄于源 profile）。

## 6. 判例（遇到边界问题先查这里）

1. **一个类型被 App 与 Runtime/CLI 同时需要** → 下沉到 `ArkDeckCore`（全局模型），
   不要制造反向 import 或让 App 链接 Runtime。
2. **想给 ArkDeck 加“决策能力”** → 不加。决策属于外部 agent；ArkDeck 提供
   已发布 operation、admission 与证据（CHG-2026-064 判例）。
3. **Provider 想读调用方上下文** → 不读。provider 只见 Operation/Input/
   Target/Effect/Policy。
4. **想让 GUI App 直接调用 `ArkDeckWorkflows` 或 `RuntimeJobEngine`** → 不允许。
   App 必须经 `ArkDeckClientKit` + 签名 XPC 调用 `arkdeck-agentd`。
5. **矩阵需要放宽** → 那是架构决策：与需要它的代码同 PR，由维护者 review；
   先自问是否其实该走 1/2/3/4。
