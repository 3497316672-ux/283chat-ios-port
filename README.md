# 283Chat iOS port workspace

This is a GitHub-hosted macOS / iPhone Simulator build workspace for 283Chat 1.3.2.3B.2.1. It is not yet a verified feature-complete iPhone release.

## Current scope

- Web assets: latest Android 3B.2.1 `app.groupchat.3B21.js` (SHA-256 `50ba5e32…`), including final nativePromise message-order guard.
- Native shell: Capacitor 9.2.0, iOS 16+, Xcode project under `ios/App`.
- CI: `.github/workflows/ios-simulator.yml` runs on GitHub macOS, installs dependencies, syncs assets, builds with xcodebuild, boots an iPhone simulator, installs/launches the app, screenshots and uploads the xcodebuild/app logs.

## Implemented Swift native plugins

- `NativeCore`: UserDefaults config, Keychain key save/status/clear, Application Support SQLite load/save, URLSession SSE chat `startChat` / `abortChat`, SiliconFlow embed/rerank.
- `ReplyNotify`: local notification for finished replies; iOS notification delegate handles foreground display and tap navigation into character/conversation.
- `BackupFile`: UIDocumentPicker import/export of `.283backup` JSON.
- `MemoryFile`: UIDocumentPicker import/export of `.283mem`.
- `LoreCore`: `.283lore` picker, gzip decode, SQLite package validation/import, status/remove, character/global scoped cosine search over stored float32 vectors. Returned fields match the Web search/rerank contract.
- `WakeBridge`: persisted settings/context/outbox/unread API, notification permission and test notification. iOS now has `WakeProactiveEngine`: it uses the real context snapshot (persona/relationship/romancePrompt/recent messages/memories/life anchors), calls the configured DeepSeek-compatible non-stream endpoint with the saved chat key, requires valid `<ja>/<zh>` output, creates a real persisted outbox message (`id/characterId/conversationId/storylineId/createdAt/text/ja/zh`), increments unread and schedules a local notification. It respects enabled, daily target/hard cap, quiet hours, next-due and running locks. Foreground `ensureDailyPlan` and BGAppRefreshTask both invoke this engine. BGAppRefresh is only opportunistic (~15min earliest) and cannot guarantee Android-style exact background delivery; real billable API keys and an actual system-granted BG launch are not yet verified.

## Evidence and status

- **JS-driven runtime bridge probe succeeded** on run `51507932200` (commit `e8f41a5f`): all six custom plugins were present from WKWebView; NativeCore.getConfig/keyStatus, LoreCore.status, WakeBridge settings round-trip/getStatus/unread/drainOutbox, and ReplyNotify.consumeNavigation returned valid results with `ok:true`. Evidence: `artifacts-selftest-success/artifacts/ios-runtime-selftest.json`. The probe is simulator-build only (`IOSTestReporter`), writes through a registered Capacitor plugin, and its JSON is asserted by CI.
- Build `51508891241` (commit `15146151`): all steps success after adding BGAppRefreshTask scaffolding; JS-driven runtime self-test still passed.
- **Real LoreCore runtime flow passed** on run `51514385480` (commit `19d3b351`): simulator fixture `.283lore` (gzip SQLite) imported via GzipSwift/system zlib, status `ios-selftest-v1` with 3 chunks, scoped cosine search returned scores 1.0 / 0.8 / -1 in order, then remove reset state; overall probe `ok:true`. Evidence: `artifacts-lore-success/artifacts/ios-runtime-selftest.json`.
- **Real iOS Keychain + SSE networking passed** on run `51516693727` (commit `ae0dd173`): simulator ad-hoc signing (do not disable code signing for simulator Keychain), dummy Keychain save/read/clear round-trip passed; a local mock OpenAI-compatible SSE server received correct `Authorization: Bearer ...`, model, `stream:true`, user message; real NativeCore URLSession emitted two delta events and one done event; `ok:true`. Evidence: `artifacts-sse-success/artifacts/ios-runtime-selftest.json` and `mock-last-chat-request.json`. This validates the real Swift transport with dummy credentials, not a live DeepSeek billing/API request.
- **Real iOS embed/rerank networking passed** on run `51517925567` (commit `158e7e1c`): simulator-only test endpoint override made NativeCore call local mock; mock verified SiliconFlow dummy Bearer, Qwen embedding/rerank models and input/top_n; Swift returned `vectors=[[1,0],[0,1]]` and `results=[{index:1,score:0.92}]`, overall `ok:true`. Evidence: `artifacts-embed-success/artifacts/ios-runtime-selftest.json`, `mock-last-embed-request.json`, `mock-last-rerank-request.json`.
- **Real proactive generation + outbox passed** on run `51590706483` (commit `6975bfbf`): with a synthetic full context snapshot, dummy Keychain key and localhost endpoint, iOS WakeProactiveEngine sent non-stream system/user request (dummy Bearer verified), parsed Japanese/Chinese proactive message, wrote correct persisted outbox fields, unread for `mano` = 1, acknowledged and drained to empty, restored settings, overall `ok:true`. Evidence: `artifacts-wakegen-success/artifacts/ios-runtime-selftest.json` and `mock-last-chat-request.json`. This was foreground `ensureDailyPlan`; system-granted BGAppRefresh execution remains unverified.
- **Wake guards + real notification queue passed** on run `51593738042` (commit `28f1889d`): quiet hours returned `quiet_hours`, a second call returned `daily_target_reached`, and the generated message registered a real iOS pending local notification `wake-message-<id>` with title `櫻木真乃`, Chinese body, and userInfo characterId/conversationId/messageId. Simulator uses silent provisional authorization (status 3) so CI can verify the queue without tapping; test clears the notification. `ok:true`. Evidence: `artifacts-wakeguards-success/artifacts/ios-runtime-selftest.json`.
- **SSE abort/cancellation passed** on run `51594827193` (commit `9855dca8`): local slow stream emitted 2 events before abort; after `NativeCore.abortChat` and a further 1.4s wait the event count stayed unchanged with no done/error, `abortCancelled:true`; Wake guards/notification queue regressions still passed. Evidence: `artifacts-abort-success/artifacts/ios-runtime-selftest.json` and `mock-last-abort-request.json`.
- **Full 43MB production lore benchmark passed** on run `51596631491` (commit `3da3eff0`): original private release package `SCTranslationData-156426a4-bilingual-v2` downloaded to simulator; iOS gzip import took `220 ms`, decompressed SQLite status `133,328,896 bytes / 5,625 documents / 11,176 chunks / 29 characters / 1024 dims`; real 1024-d cosine search took `129 ms`, returned 5 finite descending scores (top 0.115730…); remove reset all state; overall `ok:true`. Evidence: `artifacts-prodlore-success/artifacts/ios-runtime-selftest.json`. Release asset id `934705137` on private repo.
- **Final comprehensive runtime pass** on run `51597586327` (commit `a78b104a`): HTTP500 mock produced exactly one `error` event containing `HTTP 500` and upstream detail, no done; abort still stopped at the same event count; production lore import/search repeated in `251 ms / 176 ms`; Wake generation, quiet/cap guards and notification queue all still passed; overall `ok:true`. Evidence: `artifacts-final-all/artifacts/ios-runtime-selftest.json` and all mock request JSONs.
- **True React UI end-to-end chat passed** on run `51598918563` (commit `cfe86ac3`): test script found and clicked the real 三峰結華 character button, found the actual composer textarea, typed `iOS界面端到端测试：请回我一句。`, clicked the real send button, and the actual DOM then displayed both Japanese mock reply segments and Chinese subtitles. `uiChatSuccess:true`, `uiChatErrorSeen:false`, overall `ok:true`. Evidence: `artifacts-ui-e2e-success/artifacts/ios-runtime-selftest.json` (`uiChatTail`) and mock-server.log. This exercises the real React UI → Capacitor NativeCore → Swift URLSession SSE → React rendering path, not just a direct plugin call.
- Build `51390913842` (commit `f86ef42b`): all steps success after adding LoreCore and WakeBridge adapter; screenshot and log downloaded locally under `artifacts-wake-lore/`.
- Earlier successful runs: `51387443945` (LoreCore, latest 3B.1 assets), `51369823763` (NativeCore embed/rerank), `51366595626` (streaming chat), `51364106992` (first real 3A UI load).
- Earliest failure `51361063312` showed `NativeCore plugin is not implemented on ios`; fixed by registering the Swift bridge.
- All Swift changes compile on GitHub Xcode. Real cloud artfacts are screenshots/logs, not proof that API keys or notification permissions were configured.

## Remaining verification / work

1. Runtime plugin presence/config/Wake settings round-trip are now proven on simulator. Real API-key requests still require entering the user's own keys in iOS settings; keys must never be committed.
2. End-to-end SSE/embed/rerank real API requests and notification tap need interactive or mock-server test evidence; Lore import/search is now proven with a CI fixture (not yet the 43 MB production package).
3. BGAppRefresh system-granted background execution and real notification permission/click interaction remain unverified; Android-style exact daily/sleep alarm parity is not claimed.
4. Real iPhone background/ATS/keychain/Keychain-access and App Store release signing have not been tested.

## Build trigger

Run the `iOS Simulator smoke` workflow from GitHub Actions, or push to `main`.
