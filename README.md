# 283Chat iOS port workspace

This is a **cloud macOS build workspace** for evaluating the 1.3.2.3A Web/Capacitor UI on iOS. It is not yet a complete feature-parity iPhone app.

## Current scope

- Web assets: official 1.3.2.3A bundle copied into `www/`.
- Native shell: official Capacitor 9.2.0 iOS template generated on Windows; Xcode project under `ios/App`.
- Target: iOS 16+.
- CI: `.github/workflows/ios-simulator.yml` runs on GitHub-hosted macOS, compiles with `xcodebuild`, boots an iPhone simulator, installs the app, launches it, captures a screenshot and app log, then uploads artifacts.

## Actual first cloud simulator result

Run `51361063312` passed every workflow step (pnpm install, Capacitor sync, Xcode simulator build, simulator boot, install, launch, screenshot artifact). The real screenshot is in `artifacts-cloud-run/artifacts/ios-simulator-launch.png`.

The launched shell displays **“本地数据打不开 / NativeCore plugin is not implemented on ios”**. The Web app detects the native iOS Capacitor bridge and requires the custom Android NativeCore storage bridge before it will render. Therefore this milestone validates only the cloud build/simulator pipeline and diagnoses the first native porting blocker; it is not a usable iOS app.

## Important incomplete native work

The Android release uses custom native `NativeCore` and Wake implementations. They are not present in the generic Capacitor iOS template. Next work is to port the NativeCore API (database persistence, secure API-key configuration, chat streaming) in Swift, then Wake/notifications and iPhone verification. Do not describe this workspace as a finished iOS release.

## Build trigger

Run the `iOS Simulator smoke` workflow from the GitHub Actions tab, or push to `main`.
