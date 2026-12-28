# Odo

English | [简体中文](README.zh-CN.md)

Odo is a native macOS 14+ menu bar app and companion CLI (`odo-cli`) for tracking AI coding agent quotas, local token spend, and cross-agent session handoffs. It runs in Swift (`AppKit` and `SwiftUI`) with no Electron wrapper and no external `agyx` or `ccx` binaries.

![Odo Quotas Window](docs/screenshots/quotas-light.png)

## Install

Download the latest `Odo-v*-macOS.zip` from [GitHub Releases](https://github.com/pintaste/Odo/releases/latest), unzip it, and drag `Odo.app` into `/Applications` or `~/Applications`.

```bash
open ~/Applications/Odo.app
```

Release builds are ad-hoc signed for Apple Silicon Macs on macOS 14 or newer. If Gatekeeper blocks the first launch, clear the quarantine flag and open the app again:

```bash
xattr -dr com.apple.quarantine ~/Applications/Odo.app
open ~/Applications/Odo.app
```

## Menu Bar and Popover

Click the menu bar item to open a `316pt` popover (stacked or tabbed). Five menu bar styles are available in Settings: compact two-line pills, mini progress bars, tightest quota, today's token total, and icon only.

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/popover-light.png" width="320" alt="Odo Menu Bar Popover (Light)" /></td>
    <td align="center"><img src="docs/screenshots/popover-dark.png" width="320" alt="Odo Menu Bar Popover (Dark)" /></td>
  </tr>
</table>

Ten built-in themes (Light, Dark, System, Solarized Light/Dark, Nord Light/Dark, Catppuccin Latte/Mocha, and True Black) pair with four accent modes (Theme, System, Blue, Graphite). Switching between English and Simplified Chinese takes effect without restarting.

## Subscription Quotas and Providers

Odo reads live 5-hour and 7-day rolling windows, reset countdowns, and burn-rate pace indicators for Claude, ChatGPT / Codex, and Antigravity.

For Antigravity, Odo manages multiple Google accounts directly through browser PKCE login and macOS Keychain slot switching. A background guard checks `login.keychain-db` with POSIX `stat()` rather than spawning polling subprocesses, and secrets are written through `/usr/bin/security -i` stdin so tokens stay out of process argument lists.

Beyond the three native agents, Odo ships with 21 provider adapters:

- Browser OAuth or device flow: ChatGPT / Codex, Claude, GitHub Copilot (including GitHub Enterprise), and OpenRouter.
- Coding plans with rolling windows: Kimi Code, Zhipu GLM, Z.ai, MiniMax, Volcengine Ark (HMAC-SHA256), Tencent Cloud Token Plan (TC3-HMAC-SHA256), Ollama Cloud, OpenCode Go, ClinePass, and Command Code.
- Prepaid balances and relay panels: DeepSeek, Moonshot, StepFun, SiliconFlow, AiHubMix, New-API / One-API, Sub2API, OpenAI Billing, local `~/.config/magpie/quotas.json` sync, and custom HTTP endpoints with `balancePath` expressions.

You can hide providers you are not actively tracking and expand the hidden section at the bottom of the Quotas view to restore them later. API keys and OAuth bundles live in macOS Keychain (`com.odo.app.providerKey`).

![Odo Add Provider Catalog](docs/screenshots/providers-dark.png)

## Local Token Ledger

Odo scans local JSONL logs on disk with no cloud sync and no telemetry:

- Claude Code logs under `~/.claude/projects` (deduplicated by `message.id`, ignoring `ccxImported: true` entries)
- Codex rollouts under `~/.codex/sessions` (`.jsonl` and `.jsonl.zst`, computing monotonic deltas across `total_token_usage`)
- Antigravity transcripts under `~/.gemini/antigravity/brain` (deduplicated by `step_index`, keeping `input_tokens` separate from `cache_read_tokens`, with read-only SQLite lookup for workspace paths)

Parsed session metadata is cached in a compact binary index protected by a 64-bit FNV-1a checksum. The Usage view breaks down spend across Today, 7D, 30D, and All Time with a 53-week activity heatmap, daily token/cost breakdown, top models, top projects, Cloud-Only vs All (+Local) filtering, and USD or CNY display.

![Odo Usage Dashboard and 53-Week Skyline](docs/screenshots/usage-dark.png)

## Cross-Agent Session Relay

When one subscription nears its limit, you can hand off an active conversation across Claude Code, Codex, and Antigravity from the Relay tab or the floating alert card.

![Odo Cross-Agent Session Relay](docs/screenshots/relay-light.png)

Odo writes link metadata to `~/.ccx/pairs.json` under a POSIX `flock` lock (`sync.lock`), maintaining transitive links across agents and pruning borrowed edges when you unlink a pair. Before moving a long conversation, it compares full-import token cost against starting a condensed linked session.

The app bundle includes a native CLI at `Odo.app/Contents/MacOS/odo-cli`:

```bash
odo-cli hook [--antigravity]                       # Pull unsynced partner progress in agent hooks
odo-cli mcp --host <claude|codex|antigravity>      # Run stdio JSON-RPC 2.0 MCP server (5 relay tools)
odo-cli agy <ls|usage|use|add|import|alias|rm>     # Manage Antigravity accounts from the terminal
odo-cli plugins status                             # Inspect active Claude, Codex, and Antigravity hooks
```

## Build From Source

Requires macOS 14.0+ and Swift 5.10+ (`xcode-select --install`).

```bash
# Run unit and property-based tests (91 tests)
swift test

# Run Release hot-path micro-benchmarks
ODO_BENCH=1 swift test -c release --filter PerformanceBenchmarkTests

# Build, ad-hoc sign, and install to ~/Applications/Odo.app
./Scripts/build_app.sh

# Run headless live self-test
./dist/Odo.app/Contents/MacOS/TokenMonitor --selftest
```

## Acknowledgments

Odo is written from scratch in Swift, with design inspiration and file-format compatibility drawn from these projects:

- [agyx](https://github.com/missuo/agyx) for the Antigravity multi-account Keychain slot and `~/.config/agyx/accounts.json` layout
- [ccx](https://github.com/AaronWong1999/ccx) for cross-agent session relay design and `~/.ccx/pairs.json` / `sync.lock` compatibility
- [magpie](https://github.com/yetone/magpie) for `~/.config/magpie/quotas.json` sync, `balancePath` expressions, and provider quota endpoints
- [Clocker](https://github.com/n0shake/clocker) and [Stocker](https://github.com/pintaste/Stocker) for the menu bar and compact card layout
