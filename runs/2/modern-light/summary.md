# NEXORA screenshot rig — modern-light

- API level: 34
- Display: 1080x2400 @ 420dpi
- Theme: light
- Font scale: 1.0
- Locale: en-US
- APK: `/home/runner/work/nexora-screenshot-rig/nexora-screenshot-rig/app/nexora.apk`

| Section | Result |
| --- | --- |
| setup | PASS |
| home | PASS |
| profiles-seeded | PASS |
| profiles-create-direct | PASS-WITH-NOTE |
| profiles-create-fake-proxy | PASS |
| bulk-wizard | PASS |
| ua-generator | FAIL |
| settings | PASS |
| controls | PASS |

Sections passed: 7
Sections passed with note: 1
Sections failed: 1
Screenshots captured: 51

Notes:
- Seeded synthetic direct + manual fake-proxy profiles via adb root on the disposable google_apis emulator (run-as denied for the non-debuggable APK) for populated-card screenshots. Seeded profiles were not launched into browsing; the proxied card has blank credentials and no saved-proxy check outcome, so a grey unknown-status dot is expected.
- Profile creation cannot complete on google_apis emulator images: the bundled WebView does not support MULTI_PROFILE isolated profile storage, so NEXORA correctly fail-closes with the 'WebView update required' dialog. This section is PASS-WITH-NOTE (blocked-by-emulator), not an app or script failure.

Warnings:
- cmd locale set-device-locale en-US was rejected

Judge the PNG files in `screenshots/` in numeric order. UI dumps, journey log, device info, and logcat tails are included for failures.
