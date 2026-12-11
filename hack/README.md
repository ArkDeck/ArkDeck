# hack/ 边界地图（framework vs 产品工具）

`hack/` 下每个一级条目属于**自动化框架**（仓库契约 Lint、CI 规划、发布链路）还是**产品工具**，以及各自的参数来源。新增或删除一级条目时须同步更新本文件——`hack/check_repo.py` 与 `tests/test_agent_pr_identity.py::ScriptsBoundaryMapTests` 自动核对，遗漏即红。

## 自动化框架（framework）

| 条目 | 职责 | 实例参数所在 |
| --- | --- | --- |
| `tests/` | 根目录契约套件：仓库 Lint、仓库卫生、Agent PR 身份与 GitHub Actions 工作流契约 | 无（纯测试） |
| `agent_pr_identity.py` | Agent PR workflow 的身份 helper：选出唯一 open PR、按仓库/编号/base/head/OID/作者核验读回、提取 commit Task token 供 PR 追溯 | 期望值由 workflow 参数传入 |
| `check_repo.py` | 仓库级只读契约、生成物零漂移、退役 SDD 目录防回潮与源码卫生统一 Lint 检查器（内部联动 `check_repo_hygiene.py`） | 规则封闭在模块内 |
| `check_repo_hygiene.py` | 只读仓库卫生 linter（stdlib）：活跃 Markdown 相对链接完整性、非测试文件主机路径/私钥防泄漏、根指令退役词条禁回流；契约套件在 `tests/test_check_repo_hygiene.py` | 规则封闭在模块内 |
| `check-repo.sh` | `check_repo.py` 只读入口：解释器解析（`ARKDECK_PYTHON` → 本 checkout `.venv-repo` → 主 checkout 共享 `.venv-repo` → `PATH`）与依赖 preflight | 解释器覆盖 = `ARKDECK_PYTHON` |
| `bootstrap-repo.sh` | 共享 `.venv-repo` 的一次性人工初始化（`check-repo.sh` 永不自动调用它） | base 解释器覆盖 = `ARKDECK_BOOTSTRAP_PYTHON` |
| `requirements-repo.txt` | 仓库 Lint 与 Catalog 生成器的 Python 依赖 pin（仅 `guard` job 安装） | 本文件即 pin |
| `ci/` | 本地与 GitHub 共用的变更分类器（`plan.py`）、Xcode 稳定镜像入口（`run-xcodebuild.sh`）与手动 UI 测试入口（`run-ui-tests.sh`） | 分类与缓存规则封闭在目录内；消费侧为 `swift-ci.yml` |
| `release/` | macOS 发布候选版入口：`build_macos_release.py`（签名公证 DMG / 无凭据结构检查）与 `release_version.py` 单一版本源 | 版本正本 = `release/release-version.json`；安装说明 = `docs/release/macos-install.md` |
| `catalog_gen/` | Operation Catalog 校验与生成器：校验 `catalog/`、生成 `RuntimeOperationCatalogGenerated.swift` 与授权矩阵；`check_repo.py` 调用其零写漂移检查 | 数据正本 = 仓库顶层 `catalog/` |
| `README.md` | 本文件 | — |

框架消费侧位于 `.github/workflows/agent-pr.yml`、`repo-guard.yml` 与 `swift-ci.yml`。

## 产品工具（product）

当前无常驻产品工具目录；产品工具的实例参数（如有）一律钉在各自目录内，不进框架面。
