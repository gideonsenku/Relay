# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Relay (formerly NEBox) is a native iOS client for BoxJS — a management tool for JavaScript automation scripts across proxy tools (Loon, Surge, Shadowrocket, Quantumult X). Built with SwiftUI + MVVM + Combine.

## Build & Run

```bash
# Open in Xcode (SPM dependencies resolve automatically)
open Relay.xcodeproj

# Build from command line
xcodebuild -project Relay.xcodeproj -scheme Relay -sdk iphonesimulator -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build
xcodebuild -project Relay.xcodeproj -scheme RelayMac -destination 'platform=macOS' build

# Relay for Mac DMG: Developer ID (team M3BZ2W43WM) + notarized + stapled → build/Relay.dmg
scripts/build-dmg.sh               # notarizes the app with Xcode's account; the DMG too with notarytool profile "relay" (saved with --keychain ~/Library/Keychains/login.keychain-db)
NOTARIZE=0 scripts/build-dmg.sh    # sign only, for a quick check
scripts/build-dmg.sh --app <Relay.app>   # package an app Xcode notarized (Archive › Distribute App › Direct Distribution; Release signs with Developer ID)

# Model-layer tests (Foundation-only, plain swiftc — no simulator or test target)
Tools/ModelTests/run.sh            # optionally: run.sh <dir of saved /query/boxdata JSON>

# Assistant tests: wire formats, SSE parsing, Markdown parser (plain swiftc, no simulator)
Tools/AssistantTests/run.sh

# iCloud store: backup layout, per-device settings merge (plain swiftc, temp folder)
Tools/CloudTests/run.sh

# Mac local mode: script runtime, local BoxJS (bundled chavy.boxjs.js), import (plain swiftc, mock network only)
Tools/ScriptRuntimeTests/run.sh    # RELAY_ENV_JS=<Env.js> also checks chavyleung's Env.js
Tools/ScriptRuntimeTests/fetch-corpus.py <dir>   # real BoxJS subscriptions' scripts (keep out of the repo)
Tools/ScriptRuntimeTests/run.sh --compat <dir>   # compatibility report; then fetch-corpus.py --deps <dir> and rerun

# End-to-end UI tests on an existing iPhone simulator, against the real BoxJS backend script
# (needs Node 18+ and chavyleung/scripts checked out next to this repo, or BOXJS_SCRIPT=…)
Tools/E2E/run.sh                   # RELAY_E2E_DEVICE=<udid> to pick the simulator
                                   # RELAY_E2E_ONLY=test80_…,test81_… to run only those tests
```

- **Xcode 15.4+**, **iOS 15.0+**, **Swift 5.0**
- Dependencies managed via Xcode SPM integration (no Package.swift or Podfile)

## Architecture

**MVVM + Combine** with a single shared ViewModel:

```
BoxJSAPI (Moya TargetType) → NetworkProvider (parse to JSONValue + envelope check) → models projected from JSON → BoxJsViewModel (@Published state) → Views (@EnvironmentObject)
```

### Key layers:

- **Models/** — The foundation; read it first. `JSONValue.swift` (dynamic JSON + JS-faithful coercions), `LenientDecoding.swift` (`JSONFields` reader, `DecodeReport`), then the projected models: `BoxDataModel.swift` (`BoxDataResp` + derived views, other responses), `AppModel.swift` (apps, scripts, settings), `SubscriptionModels.swift`, `UserConfig.swift`, `SessionModels.swift`.
- **Services/BoxJSAPI.swift** — Moya `TargetType` enum defining all API endpoints with paths, methods, and parameter encoding.
- **Services/NetworkProvider.swift** — Generic `request<T: JSONProjectable>()`; `mapBoxJS` checks HTTP status and, for `/api/*`, the `{ code, message }` envelope, then projects the body. Only a non-JSON body can fail.
- **Services/ApiRequest.swift** — High-level API helpers that compose ViewModel calls.
- **ViewModels/BoxJsViewModel.swift** — Single shared ViewModel holding all app state via `@Published` properties. Injected as `@EnvironmentObject`.
- **Managers/ApiManager.swift** — Singleton managing the BoxJS API base URL, persisted to UserDefaults.
- **Managers/ToastManager.swift** — Singleton for toast notifications.

### View hierarchy:

`ContentView` (welcome setup + TabView) routes to:

- `HomeView` — Favorite apps grid using UICollectionView wrapper, edit mode with jiggle animation
- `SubcribeView` — Subscription card management with drag-to-reorder
- `ProfileView` — User profile, global backup/restore, JSON import/export
- `AppDetailView` — App settings forms (radio/checkbox/text), session management, data viewer, script execution

### BoxJS API contract:

Errors from `/api/*` use the envelope `{ "code": -1, "message": "..." }`; successful responses are the payload itself (usually `/query/boxdata`). `/query/*` results are user data and are never treated as an envelope.

### BoxJS data is weakly typed — models are projections, not `Codable`

Subscriptions are hand-written by third parties, and stored values are written by the web UI, scripts and old BoxJS versions, so any field can arrive as a string, number, array or `null`. Rules:

- Parse with `JSONValue`, then project with `JSONFields` (`init(json:)` / `init(_:path:report:)`). Never add a strict `Decodable` model for BoxJS data: one odd field must not hide everything else.
- A missing or odd field falls back to the web UI's default; entries that are unusable (no `id`) are skipped and recorded in `DecodeReport`, which the view model logs once per change.
- Read values through the coercions (`wireText`, `boolValue`, `numberValue`, `listItems`, `displayText`), which mirror the web UI.
- Write setting values as text (`JSONValue.wireText`, lodash `_.toString`) via `BoxJsViewModel.saveSettings` — scripts expect what the web UI writes. Never send `null` to `/api/save` to clear a key (BoxJS ignores it); send `""`.
- Lists rewritten whole (sessions, `usercfgs.appsubs`) go back from the stored objects (`Session.jsonValue`, `UserConfig.appsubsJSON`), so fields and entries this client doesn't model survive.

## Relay for Mac (`RelayMac/`, scheme `RelayMac`, macOS 26.3+)

macOS 26 app over the same models and `BoxJsViewModel`, with its own drawn UI (design direction D: simple, keyboard-first, no toolbars). Files under `RelayMac/` are picked up automatically (synchronized group); shared iOS files reach the target through explicit entries in its Sources phase.

- `Stores/AppServices.swift` — the one `BoxJsViewModel`, `AppCatalog` (apps grouped by subscription, rebuilt on every `boxData` change), `MacNavigator` shared by the window, menu commands and quick panel. `run(_:)` runs apps' scripts one at a time, records them and reports progress through `Stores/RunActivity.swift` (the sidebar's activity card; no toasts for manual runs).
- `Stores/RunHistory.swift` — Relay's own record of `/api/runScript` runs (BoxJS keeps none), in Application Support. A run inserts its record (succeeded `nil`) before the request; apps waiting their turn in an `AppServices.run` batch are in `queuedAppIDs`, and `isBusy(appId:)` covers both. Run buttons show it with `RunButtonLabel` (spinner + 运行中…) and guard their action rather than `.disabled` (a gray primary button reads as unavailable); `AppServices.run` skips busy apps.
- `Theme/RelayStyle.swift` — the design tokens and controls every page uses: `RColor` (ground / panel / sunken / pop surfaces, hairlines, text, status), `RFont`, button styles (`.rPrimary`, `.rSecondary`, `.rGhost`, `.rDestructive`, `.rIcon`), `RChip`, `RTabBar`, `.rSwitch`, `.rCheckbox`, `RSegmented`, `RSelect`, `RTextField`, `RSearchField` (publishes `pageSearch` so ⌘F focuses it), `RPageHeader`, `RFloatingBar`. Use these rather than stock controls or materials; no gradients or glass. Focused inputs never glow or cast a shadow: only the hairline firms up (`RFieldChrome`); any stock `TextField` / `SecureField` / `TextEditor` gets `.focusEffectDisabled()` and AppKit text views `focusRingType = .none`.
- `Theme/AccentPalette.swift` — every accent colour derives from the BoxJS theme colour in OKLCH (contrast-checked fill / text / soft). The accent marks only primary buttons, selection (`RSelectionTint`) and running state; never a hard-coded blue.
- `Views/RootWindow/` — hidden title bar; `SidebarView` (connection, ⌘K search, 应用 / 运行记录 / AI 助手 / 定时任务, subscriptions, activity card, tools; ⌃⌘S collapses it to an icon rail, remembered in `MacNavigator.sidebarExpanded`; items show hover tips via `.sidebarTip`, drawn over the window by `SidebarTips`, not `.help`) on the window's ground and the page in one rounded panel (`MainWindowView`). There is no push navigation: `MacNavigator` (`@Observable`, read with `@Environment(MacNavigator.self)`) holds the sidebar item and the selection of each page (`selectedApp`, `selectedRun`, `selectedTask`, `selectedBackup`), and ⌘[ / ⌘] walk a history of those places. Menus can't follow `@Observable`, so what they show of it is mirrored in `nav.menu` (`NavigatorMenuState`). `RelayMenuCommands` owns every shortcut and acts on what pages publish via `FocusedValues` (`appCommands`, `editorCommands`, `runsCommands`, `pageSearch`, `assistantPanel`, `assistantComposer`); buttons only mention their shortcut in `.help`.
- Pages: `Apps/AppsPage` (grouped list, filter chips, ↑↓ / J/K, X or ⌘-click to check, batch bar) with `AppDetail/AppDetailPanel` beside it (tabs, setting rows, undoable drafts saved with ⌘S from the floating save bar), `Runs/RunsPage` (list + detail + ⌘J AI panel), `Tasks/TasksPage` (⌘4; list + detail, `ScheduleEditor`, `NewTaskSheet`, also an app's 更多 › 定时运行…), `Backup/` (list + detail), plus scripts / data / logs tools, each with an `RPageHeader`.
- `Stores/HotKeyCenter.swift` (Carbon global hotkeys, conflict checks against other apps and macOS shortcuts) and `Views/QuickPanel/` (⌥Space non-activating panel, also ⌘K).
- AI 助手: the shared assistant core (models, `Services/Assistant/`, `AssistantViewModel`, `AssistantSettings`) is in the Mac Sources phase; `AppServices.assistant` is the one view model. Mac UI lives in `Views/Assistant/` — the ⌘3 page (history + transcript + NSTextView composer), the run page's ⌘J panel (`AssistantRunPanel`, sends the run as an attached text file), Settings › AI 助手, and the quick panel's ⇥ 问 AI. Shared files stay UIKit-free on macOS behind `#if canImport(UIKit)`.
- Local mode (本机模式, beside the proxy-tool connection; JavaScriptCore only, no Node needed): the address is `ApiManager.localURL`, and `NetworkProvider.localBackend` (`Stores/LocalMode.swift`) answers those requests in-process. `Services/LocalBoxJS/LocalBoxJS.swift` runs the bundled `Resources/BoxJS/chavy.boxjs.js` per request with `$request`, as Surge would, one request at a time (the user maintains chavyleung/scripts and allows bundling it; update by copying the file). A prepended shim makes `syscfgs.env` "Relay". `/api/runScript` runs the script in a context of its own instead (output, `exception`, at least 30 s); `/api/surge` answers `{}`; there is no web UI (`AppActions.webURL` is nil). Data: `SQLiteScriptStore` (Application Support/Relay/Local/store.sqlite; DEBUG `-RelayLocalDirectory <dir>`); network: `URLSessionScriptTransport` (no cookie jar, honours `auto-redirect`). `LocalImport` copies a proxy tool's BoxJS in (only reads it; lands as a backup that is applied; local data with subscriptions or sessions is backed up first). Switch with `DataSource.useLocal()` / `useAddress(_:)` (flushes pending edits, resets the view model); Settings › 通用 and the onboarding sheet offer both.
- `Services/ScriptRuntime/ScriptRuntime.swift` runs scripts as Surge would — `$environment['surge-version']`, `$httpClient` (through a `ScriptHTTPTransport`), `$persistentStore` (a `ScriptStore`), `$notification`, `$utils` (Peng-YM's OpenAPI needs it to detect Surge), `$done` (its argument kept as JSON), `$argument`, `$script`, `$request` only when given, timers, TextEncoder / TextDecoder. Cookie-capturing rewrite scripts don't apply. One JSContext per run on its own queue; a run ends at `$done`, when nothing is pending, on a top-level throw, or at its time limit, when JavaScriptCore's watchdog also stops code that never yields (`JSContextGroupSetExecutionTimeLimit`, a private function looked up with `dlsym`: Relay for Mac ships as a DMG, not through the App Store).
- 定时任务 (local mode only; a proxy tool has its own cron): `Stores/TaskScheduler.swift` keeps `ScheduledTask`s (an app's script + cron) in `LocalMode.directory/tasks.json` and checks every 20 s (and on wake) what came due since it last looked; a run missed while asleep or closed is caught up once if it fell on the same day, otherwise skipped; paused or in proxy-tool mode nothing is owed. Due tasks run one at a time through `RunHistory` (trigger `.schedule`). `Services/Schedule/CronSchedule.swift` parses 5- or 6-field cron (Vixie day-of-month/day-of-week OR) and words it (每天 08:00). Times on screen go through `TaskTime` (always 24-hour). `ScriptNotifier` posts scripts' `$notification` and failed scheduled runs as macOS notifications (permission asked at the first one; Settings › 通用 switches); clicking opens the link or the run. `MenuBarItem` draws `Theme/MenuBarIcon.swift` (spins while anything runs) and a menu with the next task; with it shown, closing the last window leaves Relay in the menu bar without a Dock icon (no login item — the user doesn't want one), and quitting with enabled tasks asks first (not on logout / shutdown). DEBUG: `-RelayRunHistoryDir <dir>` keeps test runs out of the real history.
- Debug builds take `-RelaySnapshotDir <dir>` to write each page to a PNG (`Stores/SnapshotDriver.swift`; `-RelaySnapshotOnly` (adds `tasks`, `newtask`, and `focus` for each page again with its first field focused), `-RelaySnapshotAppearance dark`, `-RelaySampleRuns YES`, `-RelaySnapshotQuitTest YES` checks the menu-bar-only Dock state).
- Responsiveness: keep fast-changing state out of big views — the app panel's drafts live in `SettingDrafts` (seeded silently on first read, not in `onAppear`), observed only by the setting rows, save bar and editor commands; the assistant page watches `AssistantChrome` rather than the per-token view model. `RelayMacApp` holds the shared objects without observing them (a `@StateObject` there re-evaluates every scene on each change). Lists are `LazyVStack`s of light rows. Side panels slide in while the list beside them takes its new width at once (`.transaction(value:) { $0.animation = nil }`), never an animated list width. State derived from a size is stored as the result (a flag, the fitted column widths), not the size, so a window resize doesn't redraw the page each frame. highlight.js runs off the main thread (`CodeHighlighter`, the editor's `EditorHighlighter`). Icons decode their first frame only (an animated GIF redraws the page every frame). Measure with the Debug driver `-RelayPerf <file.tsv>` (main-thread CPU and longest stall per sidebar switch, J on the lists, panel open/close, the rail, ⌘J, ⌘K, resizes, ⌃⇥ tabs) or `-RelayPerfLoop <scenario>` (repeats one interaction for 40 s to `sample <pid>`), built with `SWIFT_OPTIMIZATION_LEVEL=-O`; add `-ApplePersistenceIgnoreState YES` and `-RelayAssistantKey <placeholder>` (a fresh build reading the Keychain shows a permission prompt and blocks launch). `xcrun xctrace record --template 'Time Profiler' --attach <pid>` shows where the time goes.

## AI assistant (the "AI" tab)

A tool-using chat agent over the user's own model endpoint. Layers:

- `Models/AssistantModels.swift` — provider-neutral transcript (`AssistantMessage` blocks + `AssistantToolCall`s). `AssistantReplay` keeps a reply's provider-native content (Anthropic thinking signatures, Responses output items, `reasoning_content`) so it is replayed verbatim while the conversation stays on that protocol, and rebuilt from the neutral blocks otherwise.
- `Services/Assistant/` — `LLMCore.swift` (endpoint/URL resolution, SSE transport, `LLMClient.stream`), one file per wire format (`OpenAIChatFormat`, `OpenAIResponsesFormat`, `AnthropicFormat`: request body, history conversion, stream accumulator), `AssistantTools.swift` (tool specs + implementations against `BoxJsViewModel`/`NetworkProvider`), `AssistantPrompt.swift`, `AssistantConversationStore.swift`. Everything except tools/prompt is Foundation-only and covered by `Tools/AssistantTests`.
- `ViewModels/AssistantViewModel.swift` — the agent loop: stream a turn → run tool calls (a tool whose `info(for:).requiresApproval` follows its permission in `AssistantSettings.toolPermissions` — ask on a card, always allow, or always deny; set from the card's 总是允许 or `AssistantPermissionsView`) → send results → repeat (max 24 steps). Every tool call sent to a provider must carry a result; unfinished calls are dropped on interruption.
- `Managers/AssistantSettings.swift` — config in UserDefaults, API keys in the Keychain (`Helpers/KeychainStore.swift`). The two OpenAI styles share one profile (base URL, key, model); Anthropic has its own.
- Views: `Views/Assistant/`, plus `Components/MarkdownView.swift` (renders `Helpers/MarkdownParser.swift` blocks; inline via `AttributedString(markdown:)`) and `Components/CodeBlockView.swift` (HighlighterSwift on a serial queue, cached).
- Files: `Services/Assistant/AssistantFileStore.swift` keeps attachments and exported files per conversation (`Application Support/Assistant/Files/<conversation>/<file>/<name>`, deleted with the conversation). `Helpers/AssistantAttachmentImport.swift` turns picks into attachments (photos → JPEG ≤1568 px, PDFs → extracted text, anything that decodes as text; other binaries are refused). Images go to the model natively; text is inlined in `<attachment>` tags up to 30 000 characters (`LLMAttachments`), the rest via the `read_attachment` tool. `export_file` writes a file (model text, BoxJS keys or a backup — the latter two never pass through the model) shown as a card; `Components/FilePresenter.swift` opens Quick Look and the share sheet.

Rules: Anthropic requests send `anthropic-version: 2026-10-21` and never `temperature`; `fallbacks`/`cache_control` only go to `api.anthropic.com` (compatible services may reject them). New tools that write data or execute code must set `requiresApproval`. The E2E server's `llm-mock.mjs` plays a scripted model for all three protocols — extend it with the tests.

## iCloud (Profile › iCloud 同步)

Plain files in the app's iCloud container (`iCloud.$(CFBundleIdentifier)`, iCloud Documents, `Relay/Relay.entitlements`); no CloudKit, no key-value store, no server.

- `Services/Cloud/CloudStore.swift` — Foundation-only layout and merge rules (covered by `Tools/CloudTests`): `Backups/<id>/content.json` + `info.json` (info written last, so listings never see half a backup), `Settings/<device id>.json` (+ `<device id>-avatar.png`). All access is coordinated (which also downloads items not on the device); call it off the main thread.
- `Managers/CloudSync.swift` — when to read and write: resolves the container off the main thread, watches it with `NSMetadataQuery`, refreshes on foreground and whenever `globalbaks` change (backups made in Relay, the web UI or by the assistant).
- Backups keep their BoxJS id and are imported with `/api/impGlobalBak` under it, so one backup is one entry everywhere. iCloud is an archive: deleting in BoxJS never deletes the copy; renames travel only from the device that uploaded it.
- Settings (assistant config, tool permissions, avatar, BoxJS address) are last-writer-wins per setting by change time; each device writes only its own document, so there are no file conflicts. The address is only offered on the welcome screen, never applied. API keys go through iCloud Keychain (`KeychainStore.migrate`), never these files.
- Reading iCloud needs no switch (a new device can offer restores); writing does. `-RelayCloudDirectory <path>` replaces the container with a folder (E2E test86).

## Code Patterns

- **Async/await** throughout the networking layer (no callbacks)
- **UICollectionView wrappers** (`CollectionViewWrapper`, `SubCollectionViewWrapper`) for high-performance grid layouts bridged into SwiftUI
- **Fire-and-forget vs explicit errors**: `updateData()` is fire-and-forget; `updateDataAsync()` returns `Result<Void, UpdateError>`
- **Proxy tool detection**: Reads `syscfgs.env` from BoxDataResp to identify the active proxy tool (Loon/Surge/etc.)
- **Subscription recovery**: when BoxJS cannot cache a subscription Relay can read (UTF-8 BOM, missing `id`), `ApiRequest` stores Relay's copy under the same URL on add and on refresh
- **NSAllowsArbitraryLoads** enabled in Info.plist (required — BoxJS runs on local HTTP)
- **JSON document support**: App is registered as a JSON file handler for import/export of app data and backups

## Source Layout

All source files live under `Relay/`:

```
Relay/
├── RelayApp.swift          # App entry point
├── Views/                  # SwiftUI views organized by feature
│   ├── Home/
│   ├── Subscribe/
│   ├── Profile/
│   ├── AppDetail/
│   └── Components/
├── ViewModels/
├── Models/
├── Services/
├── Managers/
├── Helpers/
└── Extension/
```

## Dependencies (SPM)

| Package           | Purpose                    |
| ----------------- | -------------------------- |
| Moya / Alamofire  | Network abstraction + HTTP |
| SDWebImageSwiftUI | Image loading & caching    |
| HighlighterSwift  | Code block syntax highlighting (highlight.js) |
