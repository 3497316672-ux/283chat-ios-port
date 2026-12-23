# 283Chat iOS port workspace

This is a **cloud macOS build workspace** for evaluating the 1.3.2.3A Web/Capacitor UI on iOS. It is not yet a complete feature-parity iPhone app.

## Current scope

- Web assets: official 1.3.2.3A bundle copied into `www/`.
- Native shell: official Capacitor 9.2.0 iOS template generated on Windows; Xcode project under `ios/App`.
- Target: iOS 16+.
- CI: `.github/workflows/ios-simulator.yml` runs on GitHub-hosted macOS, compiles with `xcodebuild`, boots an iPhone simulator, installs the app, launches it, captures a screenshot and app log, then uploads artifacts.

## Important incomplete native work

The Android release uses custom native `NativeCore` and Wake implementations. They are not present in the generic Capacitor iOS template. Therefore the first simulator run is a smoke/build test of the shared Web UI only; real encrypted API-key configuration, chat streaming, persistence, notifications and background Wake require Swift implementations and iPhone verification. Do not describe this workspace as a finished iOS release.

## Build trigger

Run the `iOS Simulator smoke` workflow from the GitHub Actions tab, or push to `main`.
