# Codex Quota

原生 macOS 额度小组件与 Codex 红黄绿工作状态灯；本文件只适用于 `codex-widget/`。

## 运行与验证

- Python 状态引擎：`python3 -m unittest discover -s Tests/StatusEngineTests -p 'test_*.py'`
- Swift 核心检查：`swift run CodexQuotaCoreChecks`
- 本地安装：`./scripts/install-local.command`，会构建、安装并启动 App，执行前先取得当次批准。

## 技术与目录

- 技术栈：Swift、SwiftUI、WidgetKit、Python 3、zsh。
- `Sources/CodexQuotaCore/` 是共享模型；`CodexQuota/` 与 `CodexQuotaWidget/` 是 App 和组件；`scripts/` 是刷新、安装和状态事件工具；`Tests/` 是自动化检查。

## 项目约定

- 状态灯只有 `idle/working/waiting`，对应绿/黄/红；不要恢复灰灯或用正文关键词判定状态。
- `scripts/codex_status_engine.py` 是状态归并事实来源，`state.json` 只保存派生结果。
- 保持额度快照脱敏，不读取或输出 `~/.codex/auth.json`。
- 不覆盖当前未提交改动，不在未确认时安装或操作工作区外的 App、hooks 和容器。

## 当前状态

- 状态灯 reducer、App 集成和测试已在源码中实现；现场安装与真实 Codex 会话联调需要另行批准后验收。
