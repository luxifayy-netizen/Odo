# Odo

[English](README.md) | 简体中文

Odo 是一个原生 macOS 14+ 菜单栏应用，随包附带命令行工具 `odo-cli`，用来统一查看 AI 编程工具的订阅额度、统计本机 Token 消耗，并在不同编程 Agent 之间接力会话。整个项目用纯 Swift（`AppKit` 和 `SwiftUI`）编写，不套 Electron，也不依赖外部 `agyx` 或 `ccx` 可执行文件。

![Odo 订阅配额主窗口](docs/screenshots/zh/quotas-light.png)

## 安装

前往 [GitHub Releases](https://github.com/pintaste/Odo/releases/latest) 下载最新版的 `Odo-v*-macOS.zip`，解压后将 `Odo.app` 移入 `/Applications` 或 `~/Applications` 即可运行。

```bash
open ~/Applications/Odo.app
```

发布包目前针对 Apple Silicon 与 macOS 14 及以上版本做了 ad-hoc 签名。如果首次打开遇到系统拦截，清除隔离属性后再启动：

```bash
xattr -dr com.apple.quarantine ~/Applications/Odo.app
open ~/Applications/Odo.app
```

## 菜单栏与弹窗

点击菜单栏图标会展开宽 `316pt` 的紧凑面板，支持平铺展开与标签分页两种布局。设置里提供 5 种菜单栏展示样式：双行紧凑、迷你进度条、最紧缺单项、今日消耗和仅图标。

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/zh/popover-light.png" width="320" alt="Odo 菜单栏弹窗浅色模式" /></td>
    <td align="center"><img src="docs/screenshots/zh/popover-dark.png" width="320" alt="Odo 菜单栏弹窗深色模式" /></td>
  </tr>
</table>

应用内置 10 套主题和 4 档强调色，涵盖浅色、深色、跟随系统、Solarized 浅/深、Nord 浅/深、Catppuccin Latte/Mocha 与 True Black，强调色可选主题原色、跟随系统、原生蓝或石墨灰。界面语言支持中英文实时切换，无需重启。

## 订阅配额与服务商管理

Odo 原生监控 Claude、ChatGPT / Codex 和 Antigravity 的 5 小时与 7 天滚动窗口、重置倒计时和消耗节奏，临近限额时在右上角弹出提醒。

针对 Antigravity，应用内置了多账号池，支持浏览器 Google PKCE 登录和钥匙串槽位一键切换。后台守卫通过 POSIX `stat()` 监听 `login.keychain-db` 变化，空闲时不拉起子进程；写入钥匙串时通过 `/usr/bin/security -i` 的标准输入传递令牌，避免凭据出现在进程参数里。

除了三个原生 Agent，Odo 还内置了 21 种服务商适配器：

- 浏览器 OAuth 或设备码登录：ChatGPT / Codex、Claude、GitHub Copilot（含企业版 GHE）和 OpenRouter。
- 带滚动周期窗口的套餐：Kimi Code、智谱 GLM、Z.ai、MiniMax、火山方舟 Ark、腾讯云 Token Plan、Ollama Cloud、OpenCode Go、ClinePass 和 Command Code，其中火山方舟与腾讯云直接通过本地 HMAC-SHA256 / TC3 签名请求控制面接口。
- 按量余额与中转面板：DeepSeek、Moonshot、阶跃星辰 StepFun、硅基流动 SiliconFlow、AiHubMix、New-API / One-API、Sub2API、OpenAI 账单接口、本机 `~/.config/magpie/quotas.json` 同步，以及兼容 `balancePath` 表达式的自定义 HTTP 接口。

暂时不看的服务商可以折叠进底部的已隐藏分组，需要时随时恢复，不会删除已保存的配置。所有 API 密钥和 OAuth 令牌均保存在 macOS 钥匙串（`com.odo.app.providerKey`）中。

![Odo 添加服务商目录](docs/screenshots/zh/providers-dark.png)

## 本机 Token 消耗账本

Odo 直接扫描硬盘上的本地 JSONL 日志，不上传任何数据：

- Claude Code：扫描 `~/.claude/projects`，按 `message.id` 去重，并跳过标记为 `ccxImported: true` 的导入记录。
- Codex：扫描 `~/.codex/sessions` 下的 `.jsonl` 与 `.jsonl.zst`，对 `total_token_usage` 计算单调增量。
- Antigravity：扫描 `~/.gemini/antigravity/brain`，按 `step_index` 去重，将未命中输入与缓存读取分开记账，并以只读方式查询 `conversation_summaries.db` 还原所属项目。

增量索引以带 64 位 FNV-1a 校验的二进制格式缓存在本地。用量面板支持按今天、7 天、30 天和全部时间查看曲线与 53 周热力图，点选任意一天可展开当日模型与项目明细，并支持切换仅看云端计费模型和美元/人民币汇率显示。

![Odo 用量面板与 53 周热力图](docs/screenshots/zh/usage-dark.png)

## 跨端会话接力

某个订阅额度快用完时，可以直接在接力页面或右上角提醒卡片里把当前会话转交给 Claude Code、Codex 或 Antigravity 继续。

![Odo 跨端会话接力](docs/screenshots/zh/relay-light.png)

关联关系以 POSIX `flock` 文件锁（`sync.lock`）写入 `~/.ccx/pairs.json`，自动维护多端传递关联，并在取消关联时级联清理失效的间接边。遇到较长会话时，会在转交前对比完整导入与新开压缩对话的 Token 成本。

应用包内自带原生命令行工具 `Odo.app/Contents/MacOS/odo-cli`：

```bash
odo-cli hook [--antigravity]                       # 在 Agent Hook 中拉取对端未同步的新进展
odo-cli mcp --host <claude|codex|antigravity>      # 启动 stdio JSON-RPC 2.0 MCP 服务（提供 5 个接力工具）
odo-cli agy <ls|usage|use|add|import|alias|rm>     # 在终端查看额度与管理 Antigravity 多账号
odo-cli plugins status                             # 检查 Claude、Codex、Antigravity 的 Hook 安装状态
```

## 从源码构建

需要 macOS 14.0 及以上系统与 Swift 5.10+（可通过 `xcode-select --install` 安装）。

```bash
# 运行单元测试与属性测试（共 91 项）
swift test

# 运行 Release 模式核心热路径基准测试
ODO_BENCH=1 swift test -c release --filter PerformanceBenchmarkTests

# 编译、ad-hoc 签名并安装至 ~/Applications/Odo.app
./Scripts/build_app.sh

# 运行无界面实机自检
./dist/Odo.app/Contents/MacOS/TokenMonitor --selftest
```

## 致谢

Odo 的全部代码使用 Swift 独立编写，部分界面思路与本地文件格式兼容参考了以下项目：

- [agyx](https://github.com/missuo/agyx)：Antigravity 多账号钥匙串槽位与 `~/.config/agyx/accounts.json` 格式兼容
- [ccx](https://github.com/AaronWong1999/ccx)：跨端会话接力思路与 `~/.ccx/pairs.json`、`sync.lock` 协议兼容
- [magpie](https://github.com/yetone/magpie)：`~/.config/magpie/quotas.json` 同步、`balancePath` 表达式语法及各家服务商额度接口参考
- [Clocker](https://github.com/n0shake/clocker) 与 [Stocker](https://github.com/pintaste/Stocker)：菜单栏与紧凑卡片界面布局参考
