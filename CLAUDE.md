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

# Model-layer tests (Foundation-only, plain swiftc — no simulator or test target)
Tools/ModelTests/run.sh            # optionally: run.sh <dir of saved /query/boxdata JSON>

# Assistant tests: wire formats, SSE parsing, Markdown parser (plain swiftc, no simulator)
Tools/AssistantTests/run.sh

# iCloud store: backup layout, per-device settings merge (plain swiftc, temp folder)
Tools/CloudTests/run.sh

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

Native macOS 26 shell over the same models and `BoxJsViewModel`. Files under `RelayMac/` are picked up automatically (synchronized group); shared iOS files reach the target through explicit entries in its Sources phase.

- `Stores/AppServices.swift` — the one `BoxJsViewModel`, `AppCatalog` (apps grouped by subscription, rebuilt on every `boxData` change), `MacNavigator` (sidebar + detail path) shared by the window, menu commands and quick panel. `run(_:)` runs apps' scripts one at a time and records them.
- `Stores/RunHistory.swift` — Relay's own record of `/api/runScript` runs (BoxJS keeps none), in Application Support. A run inserts its record (succeeded `nil`) before the request; apps waiting their turn in an `AppServices.run` batch are in `queuedAppIDs`, and `isBusy(appId:)` covers both. Run buttons show it with `RunButtonLabel` (spinner + 运行中…) and guard their action rather than `.disabled` (a gray primary button reads as unavailable); `AppServices.run` skips busy apps.
- `Theme/AccentPalette.swift` — every accent colour derives from the BoxJS theme colour in OKLCH (contrast-checked fill / text / soft). Primary buttons use `.prominentAccentButton()`, accent glyphs `.accentText`; never a hard-coded blue.
- `Views/RootWindow/` — `NavigationSplitView` + `NavigationStack`; `RelayMenuCommands` owns every shortcut and acts on what pages publish via `FocusedValues` (`appCommands`, `editorCommands`, `runsCommands`). Toolbar buttons only mention their shortcut in `.help`.
- Pages: `Apps/AppsListView` (sectioned `Table`, J/K, space quick look), `AppDetail/MacAppDetailView` (segmented tabs, grouped `Form`, inspector, undoable drafts saved with ⌘S), `Runs/`, `Backup/`, plus the older scripts / data / logs tools.
- `Stores/HotKeyCenter.swift` (Carbon global hotkeys, conflict checks against other apps and macOS shortcuts) and `Views/QuickPanel/` (⌥Space non-activating panel, also ⌘K).
- AI 助手: the shared assistant core (models, `Services/Assistant/`, `AssistantViewModel`, `AssistantSettings`) is in the Mac Sources phase; `AppServices.assistant` is the one view model. Mac UI lives in `Views/Assistant/` — the ⌘4 page (history + transcript + NSTextView composer), the run detail's ⌘J panel (`AssistantRunPanel`, sends the run as an attached text file), Settings › AI 助手, and the quick panel's ⇥ 问 AI. Shared files stay UIKit-free on macOS behind `#if canImport(UIKit)`.
- Use stock materials and controls; don't simulate glass. Debug builds take `-RelaySnapshotDir <dir>` to write each page to a PNG (`Stores/SnapshotDriver.swift`).
- Responsiveness: a view that re-renders also re-feeds its toolbar, and the toolbar re-tile is the main cost of every update (~30 ms). So keep fast-changing state out of the views that own toolbars: pages reach `MacNavigator` through `AppServices.shared.nav` (publish root-only commands with `rootFocusedSceneValue`), the app page's tab and drafts live in objects only the picker / form observe, the assistant page watches `AssistantChrome` rather than the per-token view model. The app page keeps one `Form` and swaps sections per tab (a new scroll view costs ~130 ms). Icons decode their first frame only (an animated GIF redraws the page every frame). Measure with the Debug driver `-RelayPerf <file.tsv>` (main-thread CPU and longest stall per sidebar switch, segment, J/K, push/pop; add `-ApplePersistenceIgnoreState YES`), built with `SWIFT_OPTIMIZATION_LEVEL=-O`, and attach `xcrun xctrace record --template 'Time Profiler' --attach <pid>` for where the time goes.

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
