# 283Chat iOS port workspace

This is a **cloud macOS build workspace** for evaluating the 1.3.2.3A Web/Capacitor UI on iOS. It is not yet a complete feature-parity iPhone app.

## Current scope

- Web assets: official 1.3.2.3A bundle copied into `www/`.
- Native shell: official Capacitor 9.2.0 iOS template generated on Windows; Xcode project under `ios/App`.
- Target: iOS 16+.
- CI: `.github/workflows/ios-simulator.yml` runs on GitHub-hosted macOS, compiles with `xcodebuild`, boots an iPhone simulator, installs the app, launches it, captures a screenshot and app log, then uploads artifacts.

## Cloud simulator results

- First run `51361063312`: Xcode build and simulator launch succeeded; app displayed missing `NativeCore` plugin.
- After adding `ios/App/App/NativeCorePlugin.swift` and registering it in `NativeBridgeViewController`, run `51364106992` passed all steps and the real iPhone simulator screenshot shows the 3A character list (29 characters, search, avatars, bottom navigation). Evidence: `evidence/ios-simulator-nativecore.png`.
- Implemented Swift bridge stage 1: UserDefaults config, Keychain key status/save/clear, Application Support SQLite load/save. Chat streaming, embeddings/rerank and Wake remain to be ported; tapping chat will still report unimplemented until `startChat` is implemented.

## Important incomplete native work

The Android release uses custom native `NativeCore` and Wake implementations. They are not present in the generic Capacitor iOS template. Next work is to port the NativeCore API (database persistence, secure API-key configuration, chat streaming) in Swift, then Wake/notifications and iPhone verification. Do not describe this workspace as a finished iOS release.

## Build trigger

Run the `iOS Simulator smoke` workflow from the GitHub Actions tab, or push to `main`.
