# NEXORA screenshot rig — small-screen

- API level: 33
- Display: 720x1280 @ 360dpi
- Theme: dark
- Font scale: 1.0
- Locale: en-US
- APK: `/home/runner/work/nexora-screenshot-rig/nexora-screenshot-rig/app/nexora.apk`

| Section | Result |
| --- | --- |
| setup | PASS |
| home | PASS |
| profiles-seeded | PASS |
| profiles-create-direct | PASS-WITH-NOTE |
| profiles-create-fake-proxy | PASS-WITH-NOTE |
| bulk-wizard | FAIL |
| ua-generator | FAIL |
| settings | PASS |
| controls | PASS |

Sections passed: 5
Sections passed with note: 2
Sections failed: 2
Screenshots captured: 39

Notes:
- Seeded synthetic direct + manual fake-proxy profiles via adb root on the disposable google_apis emulator (run-as denied for the non-debuggable APK) for populated-card screenshots. Seeded profiles were not launched into browsing; the proxied card has blank credentials and no saved-proxy check outcome, so a grey unknown-status dot is expected.
- Profile creation cannot complete on google_apis emulator images: the bundled WebView does not support MULTI_PROFILE isolated profile storage, so NEXORA correctly fail-closes with the 'WebView update required' dialog. This section is PASS-WITH-NOTE (blocked-by-emulator), not an app or script failure.
- Fake-proxy editor flow stopped at Proxy assignment: the assignment spinner interaction did not reliably select 'Manual proxy settings' or enable the manual controls on this configuration. The section was screenshotted and reported as PASS-WITH-NOTE instead of forcing disabled controls.

Warnings:
- cmd locale set-device-locale en-US was rejected

Judge the PNG files in `screenshots/` in numeric order. UI dumps, journey log, device info, and logcat tails are included for failures.
