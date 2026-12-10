# OpenHarmony Tool Integration Profile

> ID：OPENHARMONY-TOOLS  
> Version：0.9.0
> Status：in baseline CORE-2.0.0（ratification 状态见 `openspec/baselines/CORE-2.0.0.yaml`） / version-probed at runtime  
> Core baseline：CORE-2.0.0

本文件记录当前 OpenHarmony/HDC 工具语义和 Adapter 输入。它不是平台 Profile，也不得覆盖 Core；任何具体命令都必须经当前 tool/device probe 证实。每个执行 Task SHALL 固定本文件的 version 与 SHA-256；parser family、命令映射或 capability 判断变化必须走 integration change。

## HDC host topology

- HDC 是 client/server/daemon；默认 host server 端口通常为 8710；
- `OHOS_HDC_SERVER_PORT` 和显式 `-s` 影响 endpoint，显式参数优先级由当前 HDC 指南/探测确认；
- 设备命令使用当前 durable binding 的 `hdc -t <connectKey>`；
- 只读环境诊断候选包括 version、checkserver、`list targets -v` 及等价命令；
- API 26.0.0+ subserver 能力只探测，不在 MVP 自动管理；
- macOS/Linux 当前实现常见 key 位于 `~/.harmony/hdckey(.pub)`，但 Core 不硬编码，Adapter 只报告当前工具证据；
- Unauthorized parser 覆盖 E000002/E000003 等已验证输出 family，未知输出保留 raw；
- `OHOS_HDC_ENCRYPT_CHANNEL` 当前文档默认关闭；设置值不等于已成功协商，仍需 connection evidence。

## HiDumper

窗口 inventory 样本：

```text
hidumper -s WindowManagerService -a '-a'
```

Recipe 数据位于 `api/contracts/catalogs/dump-recipes.yaml`。Adapter 必须处理 stdout、sidecar、固定旧文件名和 unknown output family，禁止全局 `/data` cleanup。

## Trace tools

- 分别 probe hitrace/bytrace 的存在、help/list、duration、buffer、output、begin/finish 和 tag；
- logical preset 位于 `api/contracts/catalogs/trace-presets.yaml`；
- remote path 使用 Job UUID 隔离，推荐 `/data/local/tmp/arkdeck/<jobUUID>/`，但设备权限/Profile 可选择等价 owned path；
- raw ftrace 由 host 后处理；固定删除前两行被禁止，除非 parser 证明是 chatter。

### Registered trace probe/golden family（pack 1.0.0，TASK-TR-001）

结构化 registry：
`openspec/integrations/openharmony/trace-probes/1.0.0/registry.yaml`
（`OPENHARMONY-TRACE-PROBES@1.0.0`，SHA-256
`5825db47f97dea3bddaede95b7c6401fa898bf9dd2c6c5c783628d9a89ffcde3`）；逐文件
resource closure：同目录 `resources.json`（SHA-256
`6b77b020b50921ef419720a434a186aba48c13e7284fa66598d4efd0c4f14879`）。
来源是维护者 `lvye` 于 2026-07-22 在 DAYU200/OpenHarmony 7.0.0.34、USB、HDC
`Ver: 3.2.0d`/binary SHA-256
`48395ba8d87115dffca47df2a640a6c868bc9a2bd4eb49611e4138ff88d8d260`
上的受控人工 discover/probe/minimal-capture；完整 raw trace 与 serial-bearing inventory
保留在仓库外，仓内只保留无 data row 的 ftrace header 与经过敏感自检的 help/tag/
capture marker bytes。

| Tool/family | Registered conclusion | Authority boundary |
| --- | --- | --- |
| `hitrace.dayu200-oh7.text` | `--help`/`-h` 为同一 registered help family；`-l` 登记 81 个 tag；`-t 5 -b 2048 sched -o <owned-path>` 的最小 capture 产生非空 text ftrace，`-b` 单位按该 help 原文登记为 KB | 仅 exact durable target、pinned HDC、同窗口 help/tag receipt 与 UUID-owned path 可用；exit 0 单独不构成成功，须 ordered marker + exact output path + remote/local byte-size match + registered ftrace header；cleanup 仅在这些 receipt 后；不构成其他固件或硬件支持声明 |
| `bytrace.dayu200-oh7.text` | help/tag family registered；所报 duration/buffer/output/begin-finish surface 可用于 configuration probe | 本窗口未执行 bytrace capture，因此 `probeOnlyNotCaptureEligible`；不得从与 hitrace 形似、工具名或 exit 0 推断 capture support |

未知/漂移 family 一律 `unsupported`/raw detail。当前 registry 的 adapter adoption 属
TASK-TR-003；本登记自身不实现 parser，不改变 capability/support/conformance/release
状态。0.3.0 consumer 不得局部借用本 registry；采用须固定完整 0.4.0 profile、registry
与 resource hash closure。

### Exact CRLF transport representations (additive descriptor 1.0.0)

`OPENHARMONY-TOOLS@0.8.0` and `INTEGRATION-PROFILES-0.9.0` additionally pin
`OPENHARMONY-TRACE-REPRESENTATIONS@1.0.0` at
`openspec/integrations/openharmony/trace-probes/representations/1.0.0/registry.json`
(SHA-256 `e0fe28bd62f0f725d8c24b3e8acd488ddd42c3f8c61af42c717049fa54ecde62`).
The existing 1.0.0 registry, resource manifest and all original LF resources and
hashes above remain immutable.

The descriptor permits only the exact homogeneous CRLF spelling of the same
hitrace/bytrace help and tag-list families. Complete stdout must match the
declared raw size and suffix SHA, have no bare CR or bare LF, and after
temporary CRLF-to-LF conversion match the original exact LF size and suffix
SHA. Stderr, mixed endings, truncation, extra bytes, wrong tool, changed text or
unknown family remain unsupported. Original raw receipts and hashes are never
rewritten. Hitrace still needs its own complete help and tag receipts; bytrace
remains probe-only. No flags, tags, argv, capture-success, cleanup or Runtime
authority are added.

Provenance is a 2026-10-06 `repoReadOnlyDiagnostic` on the separately registered
Windows c2 HDC tuple and DAYU200/OpenHarmony 7.0.0.37. Root verified raw whole
hashes and byte equality to the original LF suffixes. It is not
`controlledHumanCapture`, formal acceptance or a hardware-pass declaration.
The current platform HDC native identity/tuple, endpoint, durable binding and
all Runtime safety gates remain required; the historical macOS registry's HDC
identity is never borrowed. This representation delta is reviewed with the
implementation under CHG-2026-074/TASK-XPA-011.

## Parameters

附件 Debug Profile 位于 `api/contracts/catalogs/debug-parameters.yaml`。Adapter 逐项 probe、读写、read-back，并遵守 missing/unreadable/value 与恢复 contract。

## HiLog

- 以当前 `hilog --help` 和权限 probe 选择等级、domain/tag、PID、buffer 和 device-side logging options；
- `hilog -r` 等清 buffer 命令在常见版本中是全局破坏性操作，只能作为显式危险 action；
- 参数语义未知时只使用 host stream/rotation，不猜测 device buffer mutation。

## HDC/flashd

首个 Provider 的研究路径包括：进入 updater/flashd、`hdc flash <partition> <image>`、`hdc update <package>` 以及显式选择的 erase/format。所有命令都必须由目标 toolchain/device probe 和 Profile 验证；它们不适用于 fastboot/厂商协议，也不证明 production user build 可 root/unlock。

## Golden fixture families（pack 1.0.0，registered by CHG-2026-005/TASK-I5-001）

Fixture pack：`apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/Fixtures/HDC/Golden/1.0.0/`
（registry：`registry.json`；逐 fixture ID/stream/exit/classification/lineage/SHA-256 与
`INTEGRATION-PROFILES.lock.yaml`、`core-conformance.yaml` 三方一致登记）。观测来源：
hdc client/server `Ver: 3.2.0d`（binary SHA-256
`48395ba8d87115dffca47df2a640a6c868bc9a2bd4eb49611e4138ff88d8d260`，macOS 26.5.2 受控人工
capture 2026-07-18；failure 字节为 M0A 候选原样提取）。

| Family | Fixture ID | Probe/来源命令 | 真实输出形态（3.2.0d） | Semantic mapping |
| --- | --- | --- | --- | --- |
| failure（unauthorized） | `hdc-golden-failure-unauthorized` | 命令结果（M0A 候选） | `[Fail] ErrorCode: E000003 Unauthorized device` | `failure.unauthorized` |
| failure（offline） | `hdc-golden-failure-offline` | 命令结果（M0A 候选） | `[Fail] Offline after transfer` | `failure.offline` |
| success | `hdc-golden-success-uninstall` | `hdc uninstall <bundle>`（exit 0） | `[Info]... msg:uninstall bundle successfully.` + `AppMod finish`（CRLF） | `success` |
| healthy | `hdc-golden-healthy-checkserver` | `hdc checkserver`（exit 0） | `Client version:Ver: X, server version:Ver: X` | `healthy` |
| version | `hdc-golden-version` | `hdc -v`（exit 0） | `Ver: X` | `version` |

**Success-marker 实测披露**：3.2.0d 的 install/uninstall 成功输出**不含** M0A parser 假设的
`[success]` 标记；真实成功语义由 `msg:... successfully.` + `AppMod finish` 承载。当前 parser
对该 fixture 判 `unknownOutput`（由 `HDCGoldenResourceContractTests` 钉死）。按登记形态接线
parser 属于 TASK-M1-006，不得以放宽正则或静默改标记的方式提前采用；未登记 output family
一律维持 unknown/unsupported，exit 0 单独不构成 success。

## Supported family rule

Parser/Adapter 只支持声明并有 golden fixture 或真实 evidence 的 output family。未知 family 显示 unsupported/raw detail。增加 family 属于 integration change，不得通过宽松正则把未知错误判为成功。

## Production read-only probe registry（pack 1.0.0，registered by CHG-2026-015/TASK-I15-001）

结构化允许列表（`json-compatible-yaml-1.2`：文件使用 JSON object syntax，属于合法
YAML 1.2；Swift contract tests 以 `JSONDecoder` 读取）：
`openspec/integrations/openharmony/readonly-probes.yaml`
（registry `OPENHARMONY-HDC-READONLY-PROBES@1.0.0`，SHA-256
`b0ac1564109b8138c7a73cbb83684400967633f6e6b04701175a22d314d88da6`）。SwiftPM
资源包：`apple/Packages/ArkDeckKit/Tests/ArkDeckContractTests/Fixtures/HDC/Probes/1.0.0/`
（manifest `resources.json`，SHA-256
`e91e38dfa9a01132062865837844cf77494644488fba9527ce52c5a68c593bf6`）。registry、资源
manifest、逐 receipt/control resource 与 `INTEGRATION-PROFILES-0.4.0` 形成 hash closure；
resource 内的 `registry.yaml` 与 integration registry 字节相同。

| Family | 3.2.0d / macOS conclusion | Probe contract | Authority boundary |
| --- | --- | --- | --- |
| `serverIdentityGeneration` | `supported` | commandless `platformProcessObservation`；要求已存在且唯一的 server process/start identity、选定 executable identity 与 exact listener endpoint；同一 recipe 用于 post-dispatch observation | `checkserver`、PID 形状、endpoint reuse、caller generation 均不能建立 identity/ownership；server absent 时 `unavailable` 且 command/server-start dispatch 为 0 |
| `selectedDeviceAuthorizationBinding` | `supported` | exact argv `list targets -v`；仅在有效 server-identity receipt、exact endpoint 与既有 durable binding identity/revision 全部存在时运行 | 只比较登记 row 与既有 binding；不得选 default target、创建/递增 binding 或推断 channel protection；unknown/stale/mismatch/timeout/cancel fail closed |
| `keyAccessDiagnostics` | `unsupported` | 不登记 argv 或 file-access dispatch | 受控记录仅证明 key material 缺席，未识别 configured/user-approved HDC key locator；传统默认路径不能授予 path authority。私钥 read/hash/copy/delete/chmod/upload 与 raw key/path logging 均禁止 |
| `subserverCapability` | `unsupported` | 不登记 argv 或 dispatch | 上游文档复核未定位 exact 3.2.0d revision 的零 lifecycle/device-migration client-local probe；不得从 version、`spawn-sub`、`killall-sub` 或 mutation alias 推断 support |

每个 entry 必须作为整体消费：tool/profile/registry version、executable identity、exact argv、
existing-server/endpoint precondition、effect、raw/receipt family、semantic mapping、authority、timeout、
cancellation、cleanup 与 provenance 任一不匹配即 `unsupported`/`unknown`。Agent-authored control vectors
仅验证 negative behavior，不构成 production provenance。登记本身不修改或授权 M1-006 production
adapter，不改变任何 `AC-HDC-*`、platform conformance、hardware/support/release 状态。

0.2.0 consumer 不认识本 registry，也不得从 0.3.0 文档局部借用 argv 或 authority。采用
`OPENHARMONY-TOOLS@0.3.0` 必须由 consumer 的独立 approved task 固定完整 registry/hash closure。

## Device-observation registry（CHG-2026-024 / TASK-I24-001，2026-07-27）

`OPENHARMONY-HDC-DEVICE-OBSERVATION-PROBES@1.0.0` 登记于
`openspec/integrations/openharmony/device-observation-probes.yaml`（SHA-256 `79814e45901ab7e4d9f9a271645cad62b0053a50534cba884cdff0c2e50b9d49`），profile `OPENHARMONY-TOOLS@0.5.0`、
lock `INTEGRATION-PROFILES-0.6.0`。

**工具版本差异声明（必读）**：本 family 观测自 hdc **`3.2.0f`**（executable
SHA-256 `05b2bf7ad30201c082da336db28f8856952a2b2f49ac3404b96fdb4bf1a68f83`）。本文件上方登记的 readonly-probes、
`trace-probes/1.0.0` 与 `openspec/verification/hardware-matrix.md` 记的是 hdc
**`3.2.0d`**——**不是同一个工具**。条目 id 显式携带 `3.2.0f`；两个工具版本的
条目不得混编，跨版本推断不成立。

registered family = `deviceObservationSnapshot`：argv 恒为 `list targets -v`，
existing-server-only（exact endpoint `127.0.0.1:8710`）、`readOnly`，
serverStart/Stop/Restart/Adoption、subserverLifecycle、deviceMigration、
deviceMutation、destructive 全部 forbidden。

**语义（实测导出；来源 evidence PR #656 与 #658）**

- `observedEmpty` = **零 `Connected` 行**，两种已登记成功形态均满足：CRLF 终止的
  `[Empty]` 标记行（只出现在从未见过设备的 server），以及 N 行状态全 `Offline`。
  标记**充分不必要**——见过设备的 server 不再输出它。
- 设备离场**不删行**，只在行内把状态翻为 `Offline`（还原后与在场快照逐字节相等）。
  presence 一律由 state 列判定，**禁止**以行的出现/消失作判据。
- 设备行 = 制表分隔 **5 列**（connectKey / deviceName / transport / state /
  hostTag），**LF** 终止；`Offline` 行 56 B、`Connected` 行 58 B（key 32 字符时）。
- 解析器必须**同时接受 LF 与 CRLF**，且任何字段**不得残留 `CR`**——
  `[Empty]` 后带残留 `CR` 不得读作空。
- **零字节 stdout 不是空**，判 `unknown`（与截断读不可区分）。
- 未知 state/transport/hostTag 字面量、列数不符、重复 connectKey、stderr 非空、
  非零 exit、截断 → 整个快照 `unknown`；timeout、cancellation、server 缺席、
  endpoint 漂移 → `unavailable`。绝不产生部分集合，也绝不制造消失事件。

## Commandless supervisor-observation registry（CHG-2026-043 / TASK-HSO-001，2026-07-28）

`OPENHARMONY-HDC-SUPERVISOR-OBSERVATION-PROBES@1.0.0` 登记于
`openspec/integrations/openharmony/supervisor-observation-probes.yaml`（SHA-256
`f1691f748da10f1bb7753167d71ff3b764a347676f97d5ec70a1e97ac35c9763`）；
resource manifest SHA-256 =
`6bf09cabfc762b1e632d6dba2528b04b33173f6e53f2f1669d26ef8d72a4ab3d`，
profile `OPENHARMONY-TOOLS@0.6.0`、lock `INTEGRATION-PROFILES-0.7.0`。

唯一 registered family = `serverIdentityGeneration`，只接受 exact macOS / hdc
`3.2.0f` / executable SHA-256
`05b2bf7ad30201c082da336db28f8856952a2b2f49ac3404b96fdb4bf1a68f83` /
endpoint `127.0.0.1:8710`。它是 `platformProcessObservation`，`exactArgv = []`、
`invocationAllowed = false`：不运行 HDC，只在 selected executable bytes 前后复核、
exactly-one existing process-owned listener 与 PID/start/path/hash/endpoint/listener
bounded pre/post equality 全部成立时生成 current observation receipt。

任一 tool/path/hash/endpoint mismatch 先返回 `unsupported`；server/listener 缺失返回
`unavailable`；multiple/ambiguous owner、pre/post drift、scan error 或 caller-supplied
receipt/generation 返回 `unknown`；timeout/cancellation 保持 typed result。所有 HDC child、
server lifecycle/adoption、subserver、device/binding mutation 与 destructive effect
恒为 0，且失败不得 fallback 到 3.2.0d registry。

provenance 只按维护者已受理的 CHG-2026-024 PR #656/#658 run 登记 exact tuple、OS
process/listener field shape、normalization 与稳定性条件，并显式保留 `DEV-1`：
per-command brackets 不完整，因此不复用任何 command output/semantics。该 family
不证明 capture 中 server 的 pre-existing/external origin，不登记 `checkserver`、
health 或 client/server/daemon version；external ownership 仍必须由 consumer 后续
独立 approved task 使用既有 four-evidence classifier 判断。

3.2.0d readonly、3.2.0f device-observation 与本 registry 是三个独立 authority。
本登记只发布 integration input 与 macOS mapping；不接 production composition root，
不改变 Core/platform conformance、hardware/support/release 状态。

## Windows HDC registry（CHG-2026-078 / TASK-WHR-002，2026-10-04）

`OPENHARMONY-HDC-WINDOWS-PROBES@1.1.0` is registered in
`openspec/integrations/openharmony/windows-probes.yaml` (SHA-256
`cad5444a7c78b39d3c466929fb30407cad0f51ffa14e1721e6f13906f18089c1`). Its resource manifest is
`rust/tests/fixtures/hdc-windows/resources.json` (SHA-256
`400345520e299d18478ff32d1763d2fd521737b4c321ff99f90d5ed24ec48ed2`). Profile `OPENHARMONY-TOOLS@0.7.1`, lock
`INTEGRATION-PROFILES-0.8.1` (r3 amendment; registered first as `@1.0.0` in
`OPENHARMONY-TOOLS@0.7.0`, lock `INTEGRATION-PROFILES-0.8.0`).

**Tool identity (read first).** A Windows tuple is the `hdc.exe` executable SHA-256 plus the
`hdc -v` stdout bytes observed with it.

| Candidate | Source | SHA-256 | `-v` bytes | Registered |
| --- | --- | --- | --- | --- |
| c1 | hand-placed tools directory | `f6d6c47551d976f33b0f22b17a74f345c0788e59131873aa5f75d356f5141d9b` | `Ver: 3.2.0b` CR LF | **no** (maintainer ruling 2026-10-04) |
| c2 | DevEco Studio 26.0.0.43 toolchains (MotW `ZoneId=3`) | `c79518498aaf4e719733961216444e70c3eb53c8ba7006b933e6d7f2e1c6101e` | `Ver: 3.2.0g` CR LF | **yes** |

Path, file version, timestamp and signature are not identity:

- the only version resource is the bundled winpthread's;
- the timestamp is normalised;
- both builds are unsigned.

Tool selection must resolve to the registered DevEco executable. Any other `hdc.exe` is
`unsupported`, including one found first on `PATH`, and so is a DevEco update with a new hash
until it is registered.

These are not the macOS 3.2.0d or 3.2.0f tools. No macOS entry, fixture, endpoint or fact
applies to Windows, or the other way round, even when the version text matches.

| Family | Windows conclusion (as sampled) | Differences from macOS, stated as found |
| --- | --- | --- |
| `version` | `supported`: `Ver: 3.2.0g` CR LF (13 B), stderr empty, exit 0, starts no server | the terminator is CR LF (macOS golden: LF) |
| `healthyCheckserver` | `unsupported`; never dispatched as a probe. Server health is `serverIdentityGeneration` | with no server, `checkserver` **starts one**, then prints the healthy form (CR LF, 56 B) |
| `deviceObservationSnapshot` | `supported`, existing server on `127.0.0.1:8710` only. 6 TAB columns, CR LF rows. Only `USB` rows are devices (`Connected`/`Offline`, hostTag `localhost`, sixth column `hdc`). The sampled `COM<n>`/`UART`/`Ready`/`unknown...`/`hdc` rows are excluded non-device rows, so UART rows alone mean no device. Any other form is `unknown` | 6 columns, not 5; CR LF rows, not LF; UART rows in every phase once the server has enumerated. A server that has just started answers `[Empty]` CR TAB `hdc` CR LF (14 B, exit 0) until it has enumerated (at most 1.26 s after its start): that exact form is `notYetObservable` (unknown, retryable; r3), never no device; a managed start settles past it for at most 3 s. Every other `[Empty]` form and zero-byte stdout are `unknown`. Unchanged: the removed row is kept and flipped to `Offline` |
| `serverIdentityGeneration` | `supported`: exactly one listener on `127.0.0.1:8710`, owned by the registered hash, with a stable PID and creation time | per-command brackets exist (closing `DEV-1` for this tuple); the server is started by `checkserver`, never by `-v` |

The registered Windows fixtures under `rust/tests/fixtures/hdc-windows/c2/` are the capture of
2026-10-04, redacted by `rust/scripts/windows_sample_process.py`:

- connect keys are same-length `a` runs, and `COM<n>` port names are kept;
- no hash of key-bearing bytes is kept;
- user paths are relative, and account and machine names are removed.

The run records are CHG-2026-074 `evidence/runs/TASK-XPA-002/hdc-windows-sample-20261004-run.md`
and `evidence/runs/TASK-XPA-004/dayu200-usb-properties-20261004-run.md`. The server-startup
listing (`c2/server-startup/`, r3) is from
`evidence/runs/TASK-XPA-002/hdc-windows-empty-form-20261004-run.md`.

The Rust table `arkdeck_provider_hdc::WINDOWS_HDC_TUPLES` holds exactly the registered tuple, and
`parse_registered_windows_presence` is the registered `deviceObservationSnapshot` grammar;
`rust/crates/arkdeck-provider-hdc/tests/windows_hdc_registration.rs` closes both on this registry
and its resources.

This registration publishes integration input only:

- no consumer is wired;
- no Core, platform-conformance, hardware, support or release status changes;
- the Windows daemon adopts the registry in CHG-2026-074 TASK-XPA-004/005.

## OpenHarmony 7.0-Release OpenAtom macOS HDC 3.2.0f（CHG-2026-090 / TASK-OAH-001，2026-12-10）

Profile `OPENHARMONY-TOOLS@0.9.0`、lock `INTEGRATION-PROFILES-0.10.0` 以纯增量方式登记官方 OpenHarmony `7.0-Release` macOS arm64 SDK 随附的 OpenAtom 签名 `hdc 3.2.0f`，原有 `0.3.0`（`3.2.0d`）与 `0.5.0`/`0.6.0`（DevEco `3.2.0f`）全部 pin 与资源闭环保持逐字节不变：

- **上游来源**：`repo.huaweicloud.com/openharmony/os/7.0-Release/L2-SDK-MAC-M1-PUBLIC.tar.gz`（SHA-256 `df46e398b391d3406d1eb05e7322c5874f6bf6821e93b1211b36cfcf7a0bbf6f`），工具包 `toolchains-darwin-arm64-26.0.0.38-Beta.zip`。
- **可执行文件与签名**：`hdc`（`arm64`，6,466,048 字节，`Developer ID Application: OpenAtom Foundation (RVSQZNHQM5)`，Hardened Runtime `0x10000`，SHA-256 `0a37c94164e305dd7ea62ffe395dc4f5a336210d00a3e7f9c97d8f1cc92878c3`）；同级 `@rpath/libusb_shared.dylib`（192,016 字节，SHA-256 `4268da1480ee6950696fd102cedb5627bcdbb6a2928233133460a3dbe6a254c1`）。
- **只读实测输出**（`127.0.0.1:8710`，自启前台 `-m` server 后即停，`repoReadOnlyDiagnostic`、`hardwarePass: false`）：
  - `hdc -v`：`Ver: 3.2.0f\n`（12 B，SHA-256 `baa9ba964655552c91af6af899d137d1472fe6adad853cd05602f968b0b00f93`）；
  - `hdc -s 127.0.0.1:8710 checkserver`：`Client version:Ver: 3.2.0f, server version:Ver: 3.2.0f\n`（55 B，SHA-256 `d01952a5bcf4d4c536ce828b3a06c42364153ba6131fa13dea043ae9e1aa0a52`）；
  - `hdc -s 127.0.0.1:8710 list targets -v`（空托管 server）：精确 13 字节 `[Empty]\r\thdc\n`（SHA-256 `b07f8d89ad84621cc882ee4cea92223653c26e20f5110fac35e014bca1df821e`）。
- **语义边界**：仅该精确 13 字节哨兵与既有 `[Empty]\r\n` / `[Empty]\n` 同等判为空目标列表；孤立 `\r`、双 `\r\r\n`、转义字面量、多余列或尾随字节仍严格 fail closed。未登记摘要继续拒绝，不修改 Rockchip Loader pin，不构成真机验收。
