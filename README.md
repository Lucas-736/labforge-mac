# LabForge

> **Track your lab hours, hold your streak, and let 365 days of effort speak for you.**
> 记录实验室打卡与研究时长，用 365 天可视化进度与学术仪式感，为科研续航。

**LabForge** is a pure native macOS desktop & menu bar app — **SwiftUI + AppKit**, built with **Swift Package Manager (Swift 6)**. No Xcode project, no `.xcworkspace`, no `xcodebuild`. Everything works with plain `swift build -c release` under Apple Command Line Tools, on Apple Silicon and Intel alike.

---

## Highlights ✦

- **巅峰 4 小时 & 15 分钟低阻力起步** — 默认每日 4 小时深度专注（4 格能量进度）与每周 5 个专注日节奏；支持 `15m 起步 / 25m 番茄 / 45m 深度 / 自由` 模式、顶部菜单栏实时倒计时、到点顺手继续或休息 5 分钟，以及 15 分钟空档微行动。
- **每日计划、艾森豪矩阵与长任务拆解** — 独立「计划与矩阵」视图，按 Q1–Q4 四象限记录与分流事项，支持 3 个自然时间盒子（清醒高峰 / 平稳执行 / 晚间轻缓）；长任务支持按总时长与单轮专注块一键拆解（如 `2h → 45m + 45m + 30m`，最多 6 轮）、逐轮开跑并实时累计任务进度；每天锁定最多 3 件核心正事，完成全部核心正事或达到每日目标（默认 4 小时）即触发「今日已赢，安心去玩」无负罪感收工态，并支持晚间写下「明天醒来第一件 15 分钟小事」。
- **日历 ≠ 待办：今日硬日程** — 组会、仪器预约、上课等不可挪动的时间锚点与待办分开管理：可手动添加，也可双向同步 Apple 日历（EventKit，支持在 LabForge 内直接新增、编辑、删除硬日程；不碰只读/订阅日历，也不写待办）。另支持 **ICS / webcal:// 课表订阅自动同步**：无需依赖 Apple 日历，可添加在线 `.ics` 课表/日历链接，定时只读同步并本地离线缓存，在「计划与矩阵」查看未来 7 天课表/近期安排。自动计算剩余空档，菜单栏与首页显示「下一场 14:00 组会（还有 52 分钟）· 刚好推 45m」并一键开跑。
- **单任务「四堵墙」 & 20 分钟午睡重启** — 专注进行中只显示当前这一件事，杂念按 `⌃⌥⌘N`「到时候再说」，可随时暂时展开；任何时候都能一键开始 20 分钟 Power Nap，到点温和唤醒（提示音 + 系统通知），不睡过头。
- **强制关机时间（收工仪式）** — 设定每晚下班时间（默认 22:30），到点温和提醒：一键把未完成的核心正事顺延到明天、结束进行中的计时、写下明早第一件 15 分钟小事，然后正式关机下班。
- **全局闪念便条 & 温和专注守卫** — 免辅助功能权限的双全局快捷键：`⌃⌥⌘L` 打卡/收工，`⌃⌥⌘N` 随时弹出暖色闪念速记浮窗；闪念可一键转入艾森豪矩阵、今日正事或科研日志。专注倒计时期间可选开启零权限「专注守卫」，切入自选分心 App 时温和提醒，绝不强杀进程。
- **自动开启 macOS 专注模式（勿扰）** — 可选：开始专注时自动打开系统「勿扰模式」屏蔽通知，收工、午睡、收工仪式或防忘关自动收工时立即恢复；连续开下一轮不闪断。基于 Apple 官方「快捷指令」，设置里一键添加两条指令即可，无需辅助功能权限。
- **菜单栏打卡与防忘关保护** — 一键开始或结束计时，可选完整、极简或纯图标模式。支持可选的 macOS 系统提示音与三层零权限「防忘关计时保护」（倒计时 15 分钟无人响应自动按到点时刻收工、休眠/熄屏/键鼠空闲恢复提示，以及跨午夜或超单段上限的自动兜底），菜单栏与首页均可一键按离开时刻收工或微调时间。
- **默认仅驻留菜单栏** — 应用以 `LSUIElement` 方式启动，默认隐藏程序坞（Dock）图标，只在顶部菜单栏常驻；关闭主窗口后安静留在菜单栏，随时从菜单栏打开主仪表盘。可在「设置 → 菜单栏、快捷键与提示音」中重新开启 Dock 图标。
- **研究者档案** — 在侧栏、首页或设置中编辑姓名、实验室与研究方向，用于个人问候和日报署名。填写目标时可复用近期目标。
- **科研分类与洞察** — 实验炼丹、文献研读、论文写作、代码分析和组会讨论共五类，支持按分类筛选历史记录。可设置周目标，查看近 28 天分类分布、常用时段和周进度。
- **365 天陶土热图** — 颜色相对个人每日目标动态着色，查看连续打卡和月度汇总，点击锁定日期并直接补卡。跨午夜的时长按日统计，历史记录可编辑。
- **科研段位与成就** — 5 个段位、11 枚成就徽章（含「十五分钟破冰」「巅峰四小时」）和打卡火花动画。
- **Claude Editorial Design System** — 暖奶油画布（`#FAF9F5`）、陶土珊瑚强调色和衬线标题，可切换暖炭黑（`#181715`）。支持导出浅色或深色的 2× PNG 每日报告卡。
- **本地数据与导出** — 支持 JSON 备份、合并或覆盖恢复（合并涵盖待办事项、每日复盘与闪念便条），以及适用于电子表格的 UTF‑8 CSV 导出。

## Architecture 🏛

Pure SwiftPM — zero Xcode dependency:

```
Package.swift (swift-tools-version: 6.0, platforms: [.macOS(.v14)])
├── LabForgeCore          — pure Foundation domain layer: Sendable models,
│                           focus models (`FocusModels`), engines (streak / rank / badge / heatmap /
│                           quotes / insights / `TaskPlanningEngine` / `RunawaySessionGuard` /
│                           `CalendarGapEngine`), `HardEvent` hard-schedule model,
│                           `CalendarSubscription` model, `ICSParser` (.ics → events),
│                           JSON persistence and CSV export.
├── LabForge              — SwiftUI + AppKit app: Window + MenuBarExtra,
│                           Claude Design System, Canvas spark animation,
│                           ImageRenderer report card, notifications,
│                           `PlanAndMatrixView` (plan & Eisenhower matrix),
│                           `FocusGuardService`, `IdleMonitorService`, `QuickCapturePanelController`,
│                           `SystemFocusService` (Do Not Disturb via Apple Shortcuts),
│                           bidirectional `CalendarSyncService` (EventKit),
│                           `ICSSubscriptionService` (read-only ICS / webcal:// sync), hard schedule /
│                           single-task wall / shutdown ritual views.
└── LabForgeCoreTests     — unit tests for every core engine (swift test).
```

The core target is deliberately free of UI so it stays fast to test; the app target consumes it and owns all `@MainActor` state.

## Requirements 📋

- **macOS 14.0+** (Apple Silicon & Intel)
- **Swift 6 Command Line Tools** (or Xcode's toolchain) — `xcode-select -p`
- That's it. No Xcode project file is ever created or needed.

## Build, Test, Package & Install 🛠

```bash
# Unit tests (full Xcode toolchain)
swift test

# Unit tests under Command Line Tools only (CLT ships Testing.framework
# outside the default search paths — pass it explicitly, else zero tests run):
swift test -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks

# Release build (pure SwiftPM)
swift build -c release
```

**One-shot build & package** (tests → release build → `.icns` → `dist/LabForge.app` → ad-hoc sign → `dist/LabForge.dmg`):

```bash
./scripts/build-app.sh                 # build + package (runs tests first)
./scripts/build-app.sh --install       # …and install to /Applications/LabForge.app
./scripts/build-app.sh --skip-tests    # skip the unit-test stage
./scripts/build-app.sh --version 1.3.0 --build-number 1
```

The pipeline packages the architecture of the machine running SwiftPM.

Artifacts land in `dist/`:

| Artifact | Description |
|---|---|
| `dist/LabForge.app` | Ad-hoc signed app bundle (`com.labforge.app`) |
| `dist/LabForge.dmg` | Installable disk image |
| `dist/AppIcon.icns` | The LabForge icon, generated by `scripts/generate-icon.swift` |

> **Note on the CLT Swift Testing command**: `swift test` under a Command Line Tools-only machine silently runs **zero** tests unless `Testing.framework` is passed via `-Xswiftc -F -Xswiftc …`. The linker flags in [`Package.swift`](./Package.swift) cover the test target, but SwiftPM's auto-generated test runner does not inherit them, so the command-line flag above (also built into `scripts/build-app.sh`) is mandatory on CLT-only machines.

## Data & Privacy 🔒

- **Storage path:** `~/Library/Application Support/LabForge/records.json`
- Everything is stored **locally on your Mac** — no accounts, no telemetry, and LabForge makes no network requests of its own, except the opt-in ICS subscriptions described below. (Only if you explicitly click one-click Shortcut installation in Settings does Apple's `/usr/bin/shortcuts sign` tool contact Apple's signing service to sign the blank 1-action Focus shortcut; you can also create the two shortcuts completely offline in Apple's Shortcuts app.)
- Apple Calendar sync is optional and **bidirectional for hard events only**: LabForge reads today's fixed appointments and, only when you explicitly add, edit or delete a hard event, writes that change straight to Apple Calendar via EventKit (recurring events let you choose “this event” or “this and future”). Read-only / subscribed calendars are never modified, to-do tasks are never written to the calendar, system events are never persisted in `records.json`, and nothing is uploaded to any third-party server; manual hard events saved “only in LabForge” stay in `records.json`.
- ICS / URL calendar subscriptions are strictly opt-in: LabForge sends HTTP(S) GET requests — with ETag/Last-Modified conditional caching, a 5 MB size limit, HTTPS-downgrade protection and safe HTTP(S) redirects (stripping cache-validation headers on cross-origin redirects) — only to the `.ics` / `webcal://` URLs you explicitly add. Raw snapshots and parsed events are cached locally under `~/Library/Application Support/LabForge/` (`ics-cache.json` and `ics-feeds/`) for offline use and timezone/window re-expansion, subscriptions are read-only, and no user data is ever uploaded.
- Auto Focus (Do Not Disturb) is optional and runs only your own two Shortcuts through Apple's documented `/usr/bin/shortcuts` CLI (launched directly, never via a shell) — no private APIs, no Accessibility permission, and no writes to system Focus files.
- Export a JSON backup from Settings (note: exported JSON includes configured ICS subscription URLs). Restore with Merge to keep local settings, or Overwrite to replace the records and settings (which restores backed-up ICS subscriptions and syncs enabled feeds). The macOS login item is managed separately on each Mac.
- Writes are atomic (`Data.write(to:options:.atomic)`) to protect against corruption.

## CI — Automated `.dmg` Build ☁️

[`.github/workflows/build-macos.yml`](./.github/workflows/build-macos.yml) runs on `macos-15` for pushes/PRs to `main` and `v*` tags:

1. `actions/checkout@v4`
2. Environment dump (`swift --version`, `sw_vers`, `uname -m`)
3. `./scripts/build-app.sh` — unit tests with a non-zero "tests actually ran" assertion, release build, `.icns` generation, bundle + ad-hoc signing, `dist/LabForge.dmg`
4. Zips the app (`dist/LabForge-app.zip`) and uploads both artifacts via `actions/upload-artifact@v4`
5. On `v*` tags, attaches `dist/LabForge.dmg` + `dist/LabForge-app.zip` to the GitHub Release (`softprops/action-gh-release@v2`)

## iOS 原生版与双端同步 📱

### iOS 原生版（0 元免开发者账号安装：SideStore / AltStore）

1. 从 GitHub Actions Artifacts（`LabForge-iOS-ipa`）或 GitHub Releases 下载 `LabForge-iOS.ipa`；也可在装有完整 Xcode 和 XcodeGen（`brew install xcodegen`）的 Mac 上运行 `./scripts/build-ios-ipa.sh`，产物在 `dist/LabForge-iOS.ipa`（未签名）。
2. 使用 **SideStore**（推荐，支持 Wi-Fi 下自动续签）或 **AltStore / Sideloadly**，用免费个人 Apple ID 重签并安装到 iPhone。

说明：仓库不提交任何 `.xcodeproj`，iOS 工程由 [`iOS/project.yml`](./iOS/project.yml)（XcodeGen）在构建时生成；macOS 版仍是纯 SwiftPM。应用不使用 iCloud 容器、推送等付费专属 entitlement，因此免费账号即可安装。CI 见 [`.github/workflows/build-ios.yml`](./.github/workflows/build-ios.yml)。

### macOS ↔ iPhone 双端自动同步（iCloud Drive 共享文件夹）

1. **Mac 端**：打开「设置 → iCloud Drive 双端同步」→ 一键开启（默认创建 `iCloud 云盘 / LabForge` 文件夹）。
2. **iPhone 端**：打开「设置 → iCloud Drive 双端同步」→ 选择 `iCloud 云盘` 中的同一个 `LabForge` 文件夹并点击「打开」。
3. **同步原理**：每台设备只写入自己独立的 `devices/<deviceID>.json`，避免单文件冲突；删除记录带 Tombstone（墓碑标记）防止“复活”；设备专属设置互不覆盖；完全离线优先，0 元、无需服务器。

## Design System Attribution 🎨

The interface, heatmap, report card and app icon strictly follow the **Claude Editorial Design System** captured in [`DESIGN.md`](./DESIGN.md), extracted from the [VoltAgent/awesome-design-md](https://github.com/VoltAgent/awesome-design-md) collection. Warm cream `#FAF9F5` canvas, terracotta coral `#CC785C` / active `#A9583E` accents, ink `#141413` text, hairline `#E6DFD8` borders — deliberately warm and humanist, never cool.

---

*Copyright © LabForge. All rights reserved.*
