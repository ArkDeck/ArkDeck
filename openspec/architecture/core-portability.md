# Core Portability Model

> Decision：pure macOS native Swift runtime + SwiftUI app + language-neutral contract/vector suite（CHG-2026-089，取代 CHG-2026-074 / CHG-2026-078）
> Status：CHG-2026-089 proposed for maintainer PR review
> Baseline：CORE-3.0.0

## Decision

[CHG-2026-089](../changes/chg-2026-089-macos-pure-swift-convergence/proposal.md) 废止并取代
[CHG-2026-074](../changes/chg-2026-074-shared-rust-runtime-core/proposal.md)（共享 Rust Runtime）与
[CHG-2026-078](../changes/chg-2026-078-windows-hdc-registration/proposal.md)（Windows HDC 注册）：
ArkDeck 不再支持 Windows 或 Linux，唯一目标平台收敛为 macOS，并彻底移除仓内 Rust 层与 Cargo 工具链。

物理形态收敛为纯 macOS + 纯 Swift 架构：

- **独立 Swift Runtime 进程（`arkdeck-agentd`）与 CLI（`arkdeck`）**：承载 Core 语义（admission、job engine、journal、storage、three-phase `RuntimeCapability`、recovery proof、provider lowering）；
- **原生 SwiftUI 桌面应用（`ArkDeck.app`）**：仅链接 `ArkDeckClientKit`、`ArkDeckCore` 与 `ArkDeckTraceAdapter`，经签名 XPC（`com.arkdeck.agentd`）与 `arkdeck-agentd` 通信，不直接链接 `ArkDeckWorkflows` 或其他 Runtime 层；
- **无进程内决策平面（`CHG-2026-064`）**：`ArkDeckHarness` 与任何模型网关面继续永久禁止。

language-neutral 的 SDD、JSON/YAML contracts、closed registries、状态转换表、canonical
fixtures 和 Conformance cases 继续定义可观察行为，由纯 Swift 实现与生成脚本直接消费并校验：

- Requirement/AC、Job transition/effect/cancellation/binding tables；
- `workflow-step`、journal、manifest、Task/evidence schemas；
- `catalog/` operation/catalog IDs 和 Core minimum-risk registry；
- parser golden fixtures 与 deterministic scenario vectors；
- Core conformance acceptance index/cases 和 property-invariant seeds。

## Conformance rule

macOS 平台实现必须满足全部 `openspec/constitution.md` Safety invariants（`POL-*`）与
`CORE-CONFORMANCE` 套件，不得放宽任何 Core Requirement 或 Acceptance Scenario。
生成代码的输入 hash、schema ID/version、fixture ID/hash 和 Test ID 必须进入验证记录。

`PLATFORM-MACOS` 恢复采用 `native-conforming-shared-contract-vector-suite` 策略。
平台 lock（`openspec/platforms/PLATFORM-PROFILES.lock.yaml`）仅保留 `macos`，其
`conformance_status` 保持 `needsReverification`，直至纯 Swift Runtime 上重新完成真机验收。
开发基线、fixture 和 hosted CI 均不能替代真实硬件验收。
