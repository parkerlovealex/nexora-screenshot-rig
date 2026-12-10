# NEXORA screenshot rig — modern-dark

- API level: 34
- Display: 1080x2400 @ 420dpi
- Theme: dark
- Font scale: 1.0
- Locale: en-US
- APK: `/home/runner/work/nexora-screenshot-rig/nexora-screenshot-rig/app/nexora.apk`

| Section | Result |
| --- | --- |
| setup | PASS |
| home | PASS |
| profiles-create-direct | FAIL |
| profiles-create-fake-proxy | FAIL |
| bulk-wizard | FAIL |
| ua-generator | FAIL |
| settings | PASS |
| controls | PASS |

Sections passed: 4
Sections failed: 4
Screenshots captured: 37

Warnings:
- cmd locale set-device-locale en-US was rejected

Judge the PNG files in `screenshots/` in numeric order. UI dumps, journey log, device info, and logcat tails are included for failures.
