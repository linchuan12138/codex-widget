# Codex Quota

Codex Quota 是一个原生 macOS 菜单栏应用 + 桌面小组件，用来在桌面上查看 Codex 的本地额度消耗情况。

它通过 Codex 自带的 `account/usage/read` 接口读取官方每日 token 汇总，同时从本机 `~/.codex` rollout 日志读取最新额度窗口，然后把脱敏后的快照写入本地缓存。桌面小组件只读取这个缓存并展示数据，不直接扫描日志。

## 常显 Codex 工作状态灯

菜单栏应用还包含一个极简置顶状态灯，用来显示 Codex 当前工作进度。它不读取额度、不读取账号信息。状态灯会周期性扫描本机 Codex 原始会话日志，重新计算是否存在未完成的真实线程，并把结果写入本地状态文件：

```text
~/.codex-status/state.json
```

最终只保留三种状态：

- 绿灯：`idle`，表示没有任务运行，或本轮已经完成并等待下一条指令
- 黄灯：`working`，表示至少有一个项目/服务/长任务正在跑，且 Codex 仍可继续处理
- 红灯：`waiting`，表示至少有一个任务尚未结束，并且存在未完成的授权、计划选择或确认操作

状态同步脚本：

```sh
./scripts/codex-status-sync.command
```

同步脚本以结构化事件为准：`task_started` 开始任务，`task_complete` 或 `turn_aborted` 结束任务；`request_user_input` 和 `request_permissions` 只有在对应 `call_id` 尚未产生 output 时才显示红灯。普通 `PermissionRequest` 还会结合 turn 的 `approvals_reviewer` 判断：由 `auto_review` 自主审查时保持黄灯，只有需要人工审批的模式才显示红灯。回答正文、关键词和页面文字不参与判断。它会忽略子代理/诊断副本和 `auto-compact-*` 内部标记，并清理没有新活动、没有未完成工具调用的陈旧孤儿任务。

Hook 的即时事件会追加到：

```text
~/.codex-status/observations.jsonl
```

`state.json` 只保存 reducer 计算出的最终状态，不再作为下一轮状态判断输入。同步引擎会随 App 一起打包，安装后的 App 不依赖源码目录才能正常刷新。

手动写入状态可以使用脚本：

```sh
./scripts/codex-status.command working "有项目正在运行"
./scripts/codex-status.command waiting "需要审批"
./scripts/codex-status.command approval "等待你批准操作"
./scripts/codex-status.command done "当前项目已结束"
./scripts/codex-status.command clear "没有项目在运行"
```

手动写入脚本也会生成结构化开始、等待和完成事件，并由同一个 reducer 统一计算状态。`codex-status-run.command` 会在命令运行期间定时刷新运行心跳，并在命令正常结束、失败或被中断时自动写入完成事件，避免长命令中途误绿或结束后留下黄灯。没有项目在跑时不能保留黄灯或红灯；只有“任务仍未结束且存在未解决用户操作”时才显示红灯。

为了避免每个 Codex 会话手动写状态，可以安装用户级 Codex 钩子：

```text
~/.codex/hooks.json
```

推荐的钩子会调用：

```sh
./scripts/codex-status-hook.command
```

钩子行为：

- `UserPromptSubmit`：用户提交任务后，把当前 Codex 线程登记为运行中，显示黄灯
- `PermissionRequest`：记录权限请求；自动审查模式保持黄灯，人工审批模式显示红灯
- `PreToolUse`：用户批准后工具开始执行，关闭等待状态并恢复黄灯
- `Stop`：本轮回复结束后，移除当前线程；若没有其它线程运行，显示绿灯

钩子只负责即时事件。最终状态由同一个 reducer 合并 hook、turn 审批模式与 rollout 生命周期后计算；同一 turn 的 `task_complete` 会覆盖旧 waiting，Stop 事件即使早于日志中的 `task_complete` 到达，也不会被旧活动事件重新覆盖成黄灯。

Codex 会把新命令型钩子标记为 `untrusted`。这是安全保护，不是故障；需要在 Codex 的 `/hooks` 页面里信任一次，之后才会自动运行。

需要系统审批或授权时，先写红灯：

```sh
./scripts/codex-status.command approval "等待你批准安装"
```

如果某个手动脚本不经过 Codex hooks，审批通过后执行的命令可以通过包装脚本启动，包装脚本会先自动切回黄灯再运行实际命令：

```sh
./scripts/codex-status-run.command "正在执行已批准操作" -- ./scripts/install-local.command
```

状态灯默认显示在屏幕右上角，普通置顶，可拖动。悬停时可以点关闭按钮隐藏，也可以从菜单栏里的「显示状态灯」「隐藏」「退出」控制。

## 项目简介和桌面小组件效果说明

小组件主要展示：

- `5小时` 额度剩余百分比
- `周限额` 剩余百分比
- 每个额度窗口的重置时间
- 最近刷新时间
- 最近 5 个已结束自然日的 token 消耗趋势
- 日均 token 消耗

小组件支持小号和中号两种尺寸：

- 小号：展示 Codex 标题、刷新时间、两个额度进度条、剩余百分比和重置时间
- 中号：在小号信息基础上增加近 5 天 token 消耗趋势图和日均 token 消耗

菜单栏应用负责刷新数据，小组件负责展示数据。界面会自适应浅色 / 深色模式，并在没有数据、数据过期或解析出错时显示对应提示。

## 安装步骤

目前项目采用源码安装方式。用户需要在自己的 Mac 上本地构建、本地签名、本地安装。

### 环境要求

- macOS 14 或更高版本
- 已安装完整 Xcode
- 本机已经运行过 Codex，确保 `~/.codex` 下存在日志

如果只安装了 Command Line Tools，需要先从 Mac App Store 安装完整 Xcode。

### 安装

1. 克隆项目：

   ```sh
   git clone https://github.com/Zaki362/codex-widget.git
   cd codex-widget
   ```

   也可以在 GitHub 页面点击 `Code` -> `Download ZIP` 下载源码。

2. 确认系统使用完整 Xcode：

   ```sh
   sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
   ```

3. 如果是第一次安装 Xcode，先完成 Xcode 组件初始化：

   ```sh
   ./scripts/install-xcode-components.command
   ```

4. 执行本地安装脚本：

   ```sh
   ./scripts/install-local.command
   ```

   脚本会自动完成：

  - Release 构建
  - 本地 ad-hoc 签名
  - 安装到 `~/Applications/CodexQuota.app`
  - 移除 `/Applications/CodexQuota.app` 中可能存在的旧版本，避免 WidgetKit 加载旧扩展
  - 刷新 Launch Services 与 WidgetKit 注册，减少旧小组件卡住的概率
  - 启动菜单栏应用

### 更新到最新版

如果已经安装过旧版本，可以进入之前 clone 的项目目录后执行：

```sh
git pull
./scripts/install-local.command
```

如果之前是下载 ZIP 安装的，直接重新下载 GitHub 最新源码，解压后运行：

```sh
./scripts/install-local.command
```

更新完成后，一般不需要重新添加桌面小组件。等待 30-60 秒，小组件会读取新版本菜单栏应用写入的缓存。

如果你的电脑里同时存在下面两个 App：

```text
/Applications/CodexQuota.app
~/Applications/CodexQuota.app
```

建议只保留一个，避免 macOS WidgetKit 继续加载旧扩展。通常保留 `~/Applications/CodexQuota.app` 即可。

### 让 Codex 帮你更新

也可以直接把这个 GitHub 链接发给 Codex，让 Codex 按下面提示操作：

```text
请帮我更新 Codex Quota macOS 桌面小组件到 GitHub 最新版：
https://github.com/Zaki362/codex-widget

我电脑上可能已经安装过旧版 CodexQuota。请你：
1. 找到我本机已有的 codex-widget 项目目录；如果找不到，就重新 git clone 这个仓库
2. 拉取 GitHub 最新代码
3. 按 README 的“更新到最新版”步骤运行 ./scripts/install-local.command
4. 检查是否同时存在 /Applications/CodexQuota.app 和 ~/Applications/CodexQuota.app；如果有重复，请提示我只保留一个
5. 打开最新的 CodexQuota.app，并确认菜单栏应用已经运行
6. 告诉我是否需要重新添加桌面小组件
```

## 如何添加 macOS 桌面小组件

安装完成后，先确认菜单栏里已经出现 Codex Quota 应用，然后添加小组件：

1. 右键点击 macOS 桌面
2. 选择「编辑小组件」
3. 搜索 `Codex Quota` 或 `Codex 额度`
4. 选择小号或中号尺寸
5. 点击添加到桌面
6. 等待 30-60 秒，小组件会显示第一次刷新后的额度数据

如果小组件列表里暂时搜不到，先打开一次 `~/Applications/CodexQuota.app`，再重新进入「编辑小组件」搜索。

## Codex 额度数据怎么读取、怎么计算

额度百分比和重置时间只扫描以下本地文件：

```text
~/.codex/sessions/**/rollout-*.jsonl
~/.codex/archived_sessions/*.jsonl
```

它不会读取：

```text
~/.codex/auth.json
```

解析逻辑只关注 rollout 日志里的 token 统计事件：

```text
event_msg.payload.type == "token_count"
```

字段映射：

```text
约 300 分钟的 rate_limits 窗口       -> 5小时额度已用百分比
约 10080 分钟的 rate_limits 窗口     -> 周限额已用百分比
rate_limits.*.resets_at                -> 额度重置时间
last_token_usage.total_tokens          -> 官方用量接口不可用时的兼容回退
```

小组件展示的是剩余额度：

```text
remaining = 100 - used_percent
```

趋势图优先调用 Codex 自带 App Server 的 `account/usage/read`，直接复用 Codex 账户页使用的 `dailyUsageBuckets` 每日汇总，因此不会把不同模型额度通道重复相加。由于该数据通常在 T+1 稳定，图表只展示从昨天开始向前数的 5 个完整自然日，当天数据不进入曲线和日均计算。

如果本机 Codex 版本暂不支持该接口或网络查询暂时失败，应用会保留上一次成功取得的官方趋势；首次安装且尚无官方趋势时，才使用 rollout 日志中的 `last_token_usage.total_tokens` 作为兼容回退。应用不会自行读取 `auth.json`，登录状态由 Codex 自带程序管理。

解析后的展示快照优先写入 App Group 共享缓存：

```text
~/Library/Group Containers/group.com.guohuaz.CodexQuota/Library/Application Support/CodexQuota/quota-snapshot.json
```

为兼容已经安装的旧版本，还会同步写入：

```text
~/Library/Group Containers/group.com.guohuaz.CodexQuota/quota-snapshot.json
~/Library/Containers/com.guohuaz.CodexQuota.Widget/Data/Library/Application Support/CodexQuota/quota-snapshot.json
```

缓存只包含小组件展示需要的数据，不包含账号认证信息，也不会保存用户主目录的绝对路径。

## 刷新机制、WidgetKit 延迟说明

菜单栏应用运行时会负责刷新数据：

- 启动后自动刷新一次
- 最近 5 分钟有 Codex token 事件时，每 60 秒做一次保底刷新
- Codex 空闲时降频为每 15 分钟做一次保底检查，避免长时间耗电
- 递归监听 Codex session 目录变化，发现深层 rollout 日志更新后自动刷新；自动刷新最短间隔为 30 秒，避免连续日志写入放大 CPU 消耗
- 每分钟做一次轻量日志修改时间探测；如果发现 rollout 文件在上次快照后更新，会立即刷新
- 点击桌面小组件会唤醒菜单栏应用并触发一次手动刷新
- token 趋势在检测到 Codex 活动后最多每 60 秒查询一次官方汇总；空闲时降频为每 5 分钟，查询失败不会覆盖上一次正确趋势
- 只扫描近 5 天趋势相关日志，以及最近 7 天写入过的长会话日志；这样旧会话里的近 5 日数据不会在 24 小时后从趋势中消失
- 日志文件未变化时直接复用缓存；文件增长时只解析新增字节，遇到未写完的 JSONL 尾行会等待补全，文件被替换或截断时自动回退全量解析
- 写入新快照后只请求刷新 `CodexQuotaWidget` 对应 timeline，避免重复刷新无关 Widget

桌面小组件本身不会直接扫描 `~/.codex`，它只读取菜单栏应用生成的本地缓存。

需要注意：WidgetKit 的实际刷新由 macOS 系统调度。应用会主动请求刷新，但系统可能会延迟桌面小组件的更新时间，所以它是接近实时，不保证每次日志变化都立刻显示。

一般情况下等待 30-60 秒即可看到更新。如果小组件看起来卡住，可以点击小组件触发一次手动刷新；如果仍然没有变化，可以移除小组件后重新添加。

## 更新日志

### v1.0.28

- 修复 Codex 只提供周额度时，周额度被错误显示在“5小时”一行的问题
- 改为根据额度窗口时长识别 5 小时与周额度，不再依赖 `primary` / `secondary` 的位置
- 没有 5 小时限制时显示 `--`；后续该限制恢复后会自动重新显示

### v1.0.27

- 修复安装或更新后 WidgetKit 偶发白屏，并在日志中出现 `Unknown extension process` 的问题
- 调整安装顺序：先重启 timeline 服务，再登记 App 与 Widget 扩展，避免 `chronod` 丢失刚写入的注册状态
- 显式移除构建目录中的临时 Widget 登记，只保留 `~/Applications/CodexQuota.app` 内的正式扩展

### v1.0.26

- 趋势图改为最近 5 个已结束的自然日，当天 token 不再展示或计入日均
- 日期窗口每天自动平移并以昨天结尾，适配 Codex 官方用量 T+1 更新节奏
- 官方接口暂时失败时仅保留重叠的已完成日期，避免旧缓存把当天重新带回图表

### v1.0.25

- 趋势图纵轴改为自适应亿级网格，常见范围按每 1 亿一条参考线显示
- 移除原先叠加的固定实线和 1 亿虚线，统一为更轻的单套网格
- 高用量时自动增大网格步长，将参考线控制在约 5 条以内，避免小组件画面拥挤

### v1.0.24

- token 趋势改为直接复用 Codex 自带 `account/usage/read` 的官方 `dailyUsageBuckets`，修复多通道日志累加造成的数值偏大
- 官方用量暂时不可用时保留上一次正确趋势，首次安装才回退到 rollout 日志，避免图表来回跳动
- 活跃时最多每 60 秒查询一次账户用量，空闲时每 5 分钟，兼顾更新速度与能耗
- 新增官方响应解析、5 日日期对齐和趋势不回退测试

### v1.0.23

- 为长期会话日志增加增量解析：文件追加时只读取新增字节，显著降低大日志重复扫描的 CPU 和能耗
- 修复读取到未写完 JSONL 尾行时可能漏掉后续 token 事件的问题，并正确处理文件替换或截断
- 去重键加入会话身份，避免多个并行 Codex 任务在相同时间产生相同 token 数时被误判为重复
- 文件监听触发的自动刷新增加 30 秒最短间隔，目录结构未变化时不再重建全部 watcher
- 共享快照优先使用 App Group，自动同步早期版本使用过的缓存路径，并从多个缓存镜像中读取更新时间最新的一份
- 快照不再保存用户目录绝对路径；同时修正趋势曲线控制点顺序

### v1.0.22

- 将旧长会话的日志保留窗口从 24 小时扩展到 7 天，完整覆盖近 5 天趋势
- 修复长会话停止写入一天后，历史日期 token 数值回落或从图中丢失的问题
- 新增长会话历史保留测试，过期日志仍会按时间窗口自动排除

### v1.0.21

- 修正 token 趋势聚合口径：优先统计与主额度一致的 `codex` 通道，避免将 `codex_bengalfox` 等模型专属通道叠加到主趋势
- 兼容旧版无 `limit_id` 日志，并在某天只有其他通道数据时自动回退，避免趋势无故显示为 0
- 新增多额度通道回归测试，确保趋势值和主额度记录保持同一口径

### v1.0.20

- 加固小组件点击刷新：整块小组件同时使用 `Link` 和 `widgetURL` 打开 `codexquota://refresh`
- 菜单栏 App 被重新打开时也会触发刷新，避免 URL 回调未送达时点击无效
- 安装脚本会清理废纸篓和构建目录中的旧注册，并重启 WidgetKit timeline 服务，修复桌面小组件卡在旧状态的问题

### v1.0.19

- 新增小组件点击手动刷新：点击桌面小组件会通过 `codexquota://refresh` 唤醒菜单栏应用并立即刷新本地快照
- 小组件刷新时间旁新增轻量刷新图标，提示可以点击触发刷新

### v1.0.18

- 修复额度窗口真实重置后，小组件可能继续保留旧百分比的问题
- 优化额度稳定保护逻辑：只保留疑似异常的单个额度项，不再回滚整份快照
- 当上一个 reset 时间已经过期，或新的 reset 已进入未来窗口时，接受最新日志中的额度数据
- 安装脚本会清理 `/Applications/CodexQuota.app` 中的旧副本，避免系统继续加载旧 Widget 扩展

### v1.0.17

- 修复长时间未使用后重新打开 Codex 时，小组件可能因深层 rollout 日志文件变化未被监听而延迟刷新的问题
- 扩展文件监听范围：递归监听 `~/.codex/sessions/**` 下的会话目录
- 增加每分钟轻量日志修改时间探测；即使文件监听漏掉深层变化，也会在发现 rollout 文件更新后刷新快照

### v1.0.16

- 优化后台能耗：Codex 空闲时不再每分钟重扫日志，降频为每 15 分钟保底检查
- 保留活跃刷新：最近 5 分钟有 token 事件时，仍然每 60 秒做一次保底刷新
- 增加日志文件解析缓存：文件大小和修改时间没变时，不重复解析同一个 rollout 日志
- 收窄扫描范围：只扫描近 5 天趋势相关日志，以及最近 24 小时仍在写入的长会话日志
- 优化 token 日志解析速度，避免对超大 jsonl 文件做不必要的完整 JSON 解码
- 改善额度显示稳定性：当一次刷新拿不到可靠额度时，优先保留上一份稳定快照，避免误回到 100%

### v1.0.0

- 初始版本：支持 macOS 菜单栏应用、本地额度快照、桌面小组件、小号 / 中号布局、5 小时额度、周限额和近 5 天 token 趋势

## 常见问题排查

### 小组件列表里搜不到 Codex Quota

可以按下面顺序处理：

1. 打开一次 `~/Applications/CodexQuota.app`
2. 等待 30-60 秒
3. 重新打开「编辑小组件」
4. 搜索 `Codex Quota` 或 `Codex 额度`
5. 如果仍然没有出现，尝试退出登录后重新登录，或重启 Mac

### 小组件出现了，但是没有数据

通常是本机还没有 Codex token 日志，或者菜单栏应用还没完成第一次刷新。

可以检查这个目录是否存在：

```text
~/.codex/sessions
```

如果目录不存在，先运行一次 Codex。之后打开 Codex Quota 菜单栏应用，点击刷新，再等待小组件更新。

### 安装脚本打不开

如果 macOS 阻止打开 `.command` 脚本，可以右键点击：

```text
scripts/install-local.command
```

选择「打开」，再确认执行。

也可以直接在终端中运行：

```sh
./scripts/install-local.command
```

### 构建失败，提示 Xcode 未配置

先执行：

```sh
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
./scripts/install-xcode-components.command
```

再重新运行：

```sh
./scripts/install-local.command
```

### 小组件显示为空白或白屏

这通常是 macOS 在源码更新后丢失了 Widget 扩展注册，而不是额度快照损坏。进入项目目录重新运行：

```sh
./scripts/install-local.command
```

v1.0.27 及以上版本会清除构建目录的临时扩展记录、重启 timeline 服务、显式登记正式扩展，并在启动前验证登记结果。安装成功后等待约 30 秒；一般不需要删除并重新添加桌面小组件。

### 数据没有立刻刷新

这是 WidgetKit 的系统调度限制。菜单栏应用会尽快写入新数据，并请求小组件刷新，但 macOS 可能会延迟实际更新时间。

可以先点击小组件触发一次手动刷新。一般等待 30-60 秒即可。如果仍然不变，可以移除桌面小组件后重新添加。
