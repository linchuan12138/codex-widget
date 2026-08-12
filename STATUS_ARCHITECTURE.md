# Codex 工作状态灯架构

本文只描述当前已经落地的实现。用户侧安装和操作说明以 `README.md` 为准，状态归并行为以 `scripts/codex_status_engine.py` 和自动化测试为准。

## 1. 已实施决策

状态灯只有三种结果：

| 全局状态 | 灯色 | 含义 |
|---|---|---|
| `idle` | 绿 | 没有可确认的活动任务 |
| `working` | 黄 | 至少一个任务正在自主运行 |
| `waiting` | 红 | 至少一个未结束任务存在未解决的用户操作 |

当前实现没有灰灯、`UNKNOWN` 或独立错误灯。状态文件缺失、损坏或无法解码时，Swift 存储层回退为 `idle`。这是当前产品决策，不应在文档中混入未实施的四态方案。

全局优先级固定为：

```text
waiting > working > idle
```

回答正文、问句、关键词、页面文字和模型语气不参与状态判断。

## 2. 数据流

```text
Codex hooks -------------------> observations.jsonl
Codex rollout JSONL -----------> codex_status_engine.py
手动状态命令 ------------------> observations.jsonl
                                      |
                                      v
                              确定性状态归并
                                      |
                                      v
                                  state.json
                                      |
                                      v
                        Swift Store -> 悬浮灯和菜单栏
```

- Hook 提供低延迟的临时观察事件。
- Rollout 日志提供 `task_started`、terminal、工具调用和审批模式等结构化证据。
- Python 引擎每次重新从结构化来源计算结果。
- `state.json` 只保存派生快照，不作为下一次归并的输入。
- App 每 3 秒最多启动一次同步，界面每秒加载最新快照。

## 3. 输入与过滤

### 3.1 Rollout 生命周期

- `task_started` 创建活动 turn。
- `task_complete` 或 `turn_aborted` 结束 turn。
- `function_call`、`custom_tool_call` 和 `local_shell_call` 通过 `call_id` 与对应 output 配对。
- `request_user_input` 和 `request_permissions` 在没有对应 output 时属于待处理用户操作。
- 普通工具调用没有 output 时只代表仍在运行，不代表需要用户回来。

引擎会忽略不能代表用户主任务的子代理、诊断副本和 `auto-compact-*` 内部记录。任务身份以 session/turn 为核心，不用正文或目录名推断生命周期。

### 3.2 Hook 事件

`codex-status-hook.command` 将 Codex hook 转成统一观察事件：

| Hook | 观察事件 |
|---|---|
| `UserPromptSubmit` | `task_started` |
| `PermissionRequest` | `user_action_opened` |
| `PreToolUse` / `PostToolUse` | `user_action_resolved` |
| `Stop` | `task_completed` |

Hook 不能单独成为长期状态来源。Rollout 已出现后，以 rollout 中同一 session/turn 的结构化事实为准。

### 3.3 审批模式

`PermissionRequest` 还要结合 turn 的 `approvals_reviewer`：

- `auto_review`：属于 Codex 自主审查，保持黄灯。
- 需要人工处理的模式：未解决时显示红灯。
- 对应工具 output、`PreToolUse`、`PostToolUse` 或 terminal 会关闭旧等待状态。

## 4. Reducer 规则

每个未结束 turn 只能派生为以下结果之一：

1. 存在新鲜的未解决 `request_user_input` 或人工 `request_permissions`：`waiting`。
2. 存在新鲜的普通 pending tool：`running`。
3. 最近活动仍在有效期内：`running`。
4. 已有 terminal、明确 Stop，或活动证据过期且没有 pending action：不保留项目。

项目聚合时，只要有一个 `waiting` 就输出全局 `waiting`；否则只要还有项目就输出 `working`；项目集合为空时输出 `idle`。

默认有效期由 `EngineConfig` 定义：

| 证据 | 默认值 |
|---|---:|
| rollout 与 observation 扫描范围 | 3 天 |
| 普通活动 | 120 秒 |
| 只有 hook 的临时开始事件 | 30 秒 |
| 普通 pending tool | 1800 秒 |
| 待用户操作 | 43200 秒 |

这些值都可通过 `CODEX_STATUS_*` 环境变量覆盖。过期规则用于清理缺少 terminal 的孤儿状态；当前实现不会把过期状态转成第四种灯色。

## 5. 持久化

默认目录为 `~/.codex-status/`：

- `observations.jsonl`：追加式、短期保留的标准化观察事件。
- `state.json`：schema v2 的当前派生快照。
- `state.lock`：同步和记录事件共用的文件锁。

`state.json` 的核心结构：

```json
{
  "schemaVersion": 2,
  "state": "idle | working | waiting",
  "message": "状态说明",
  "updatedAt": "ISO-8601",
  "projects": [
    {
      "id": "session:turn",
      "sessionId": "...",
      "turnId": "...",
      "name": "项目名",
      "state": "running | waiting",
      "message": "项目状态",
      "updatedAt": "ISO-8601"
    }
  ]
}
```

写入采用临时文件加原子替换；事件记录和同步共用文件锁，避免并发覆盖。

## 6. 代码职责

| 文件 | 责任 |
|---|---|
| `scripts/codex_status_engine.py` | 扫描、配对、过期清理、归并和快照写入 |
| `scripts/codex-status-sync.command` | 调用引擎同步 rollout 与 hook 观察 |
| `scripts/codex-status-hook.command` | 将 Codex hooks 标准化为观察事件 |
| `scripts/codex-status.command` | 写入手动开始、等待、完成和清空事件 |
| `scripts/codex-status-run.command` | 包装外部命令，并在退出或中断时自动结束手动状态 |
| `Sources/CodexQuotaCore/CodexWorkStatus.swift` | Swift 状态模型、灯色映射和快照存储 |
| `CodexQuota/App/WorkStatusController.swift` | 定时同步、加载快照和控制悬浮窗口 |

安装脚本把同步引擎和命令资源打包进 App，安装后的状态刷新不依赖源码目录。

## 7. 验证标准

自动化测试至少覆盖：

- 无任务为绿灯，活动任务为黄灯。
- 未解决的结构化用户输入或人工审批为红灯。
- `auto_review` 权限审查保持黄灯。
- 匹配 output、Stop、`task_complete` 和 `turn_aborted` 能清除活动或等待状态。
- 完成回复中的普通问句不会触发红灯。
- 陈旧开始事件、普通工具和等待操作按各自期限清理。
- 多任务聚合遵守红 > 黄 > 绿。
- Swift 模型只接受三种状态，并在快照缺失或损坏时回退绿灯。

源码级检查不能代替现场验收。安装后的 App、真实 Codex hooks、并行会话和系统授权流程仍应在取得用户当次批准后做端到端验证。
