# NEXORA free screenshot rig

A zero-cost, scripted Android screenshot rig for NEXORA.

It installs an exact APK on GitHub-hosted Android emulators, walks key user
routes with ADB and UIAutomator, screenshots every important step, and uploads
the screenshots plus diagnostics as workflow artifacts for review.

This is deliberately **not** AI-agent testing. There is no model, API key,
paid device cloud, or secret involved.

## Zero-cost design

- Public GitHub repository, so standard GitHub-hosted Linux runners are used.
- Linux runners only; no macOS or Windows runner minutes.
- `reactivecircus/android-emulator-runner@v2` boots the emulator.
- No repository secrets.
- No Claude, OpenAI, Anthropic, or other model credential.
- No paid device-testing service.
- Screenshots and diagnostics are stored as workflow artifacts for 14 days.

GitHub's free-runner terms and limits can change. The design avoids paid
features, but the repository owner should still keep the repo public and watch
Actions usage if GitHub changes its billing rules.

## What it checks

Each selected configuration runs the same journey:

1. Install the APK and launch NEXORA.
2. Home screen, top and scrolled.
3. Profiles empty state, then seed two synthetic profiles from
   `scripts/seed/profiles.json` (one direct, one manual fake-proxy with blank
   credentials) and screenshot the populated Profiles page and Proxied
   filter. Seeded profiles are never launched into browsing.
4. Try to create a synthetic direct profile named `Rig Profile`. On
   `google_apis` emulator images the bundled WebView lacks `MULTI_PROFILE`
   isolated profile storage, so profile creation cannot complete there;
   NEXORA correctly fail-closes with “WebView update required”. The rig
   screenshots that dialog, taps OK, and marks the section
   **PASS-WITH-NOTE (blocked-by-emulator)**.
5. Open a second synthetic profile editor named `Rig Proxy`. In the
   Connection section, first set **Proxy assignment** to
   **Manual proxy settings** (new profiles start at No Proxy, which disables
   the manual controls), then select SOCKS5 and enter a clearly fake,
   non-routable proxy:
   - Host: `10.255.255.1`
   - Port: `1080`
   - Username: `rig-fake-user`
   - Password: `rig-fake-pass`
6. Wait, with a bounded timeout, for the automatic proxy check to report
   `Dead / unreachable`. That is the expected result for the fake proxy.
   The journey then backs out without saving.
7. Reach the bulk-create wizard the way a user does:
   **Controls → Bulk Profile Creation → Open bulk profile creation**.
8. Screenshot all four bulk-wizard steps. The journey does **not** create the
   batch; it closes the wizard and discards the draft.
9. Open the User-Agent Generator, generate 3 Android + 1 iOS records, and
   screenshot the results. The keyboard is dismissed with Back after every
   text entry before scrolling/searching.
10. Screenshot Settings.
11. Screenshot Controls / Anti-detect Center, including lower modules.

Every important action has before/after screenshots where that helps judging.
If a wait times out, the rig saves a screenshot, the UIAutomator XML dump, and
a logcat tail, marks that section failed, and continues with later sections
where possible. The job still exits non-zero if any section failed, after
artifacts are captured.

## Configuration matrix

All configurations use API 33 or newer. Older emulator images can ship a
WebView too old for NEXORA profile creation; the app fail-closes when WebView
`MULTI_PROFILE` is unsupported, so API levels below 33 are intentionally not
used.

| Config | API | Display override | Density | Theme | Font scale | Locale |
| --- | ---: | --- | ---: | --- | ---: | --- |
| `modern-dark` | 34 | 1080×2400 | 420 | Dark | 1.0 | en-US |
| `modern-light` | 34 | 1080×2400 | 420 | Light | 1.0 | en-US |
| `small-screen` | 33 | 720×1280 | 360 | Dark | 1.0 | en-US |
| `big-font` | 34 | 1080×2400 | 420 | Dark | 2.0 | en-US |
| `rtl-arabic` | 33 | 1080×2400 | 420 | Dark | 1.0 | ar-EG |

The emulator profile is `pixel_7`, target `google_apis`, architecture
`x86_64`, with 2 cores and 4096M RAM. Exact display size and density are then
applied inside the journey with `adb shell wm size` and `adb shell wm density`,
so the matrix values above are the values being judged.

Theme is applied with `cmd uimode night yes/no`. NEXORA's default appearance
is system-following, so this exercises the app's real light/dark rendering.
Font scale is applied with `settings put system font_scale`.

Locale is applied on API 33+ with:

```bash
adb shell cmd locale set-device-locale ar-EG
adb shell cmd locale set-app-locales com.nexora.browser --locales ar-EG
```

The rig deliberately avoids `persist.sys.locale` plus a zygote restart.
NEXORA currently ships English UI strings and declares RTL support, so the
Arabic run is expected to keep English labels while exercising RTL layout
mirroring. The first real run must confirm the locale commands behave as
expected on the GitHub emulator image; any rejection is recorded as a warning
in `summary.md` and `journey.log`.

## APK source decision

**Pilot decision: commit the APK at `app/nexora.apk`.**

The workflow uses the checked-out file by default and prints its size and
SHA-256 before starting an emulator. This is the simplest pilot route: the
exact binary is in the repo, there is no release-management step, and a run
cannot accidentally test a different build.

Trade-off: the APK is public and every APK replacement adds binary history to
Git. For a small pilot APK that is acceptable. If APK updates become frequent
or the binary grows, move to GitHub Release assets and dispatch with the
release-asset URL in `apk_url`; that keeps Git history cleaner but adds a
release/upload step and a URL that must be kept correct.

The optional `apk_url` workflow input overrides the committed APK for one run.
The workflow downloads it with `curl`, validates that it is a non-empty
ZIP/APK archive, and logs its SHA-256. Only use URLs you trust; the downloaded
APK is installed on the emulator.

See [`app/README.md`](app/README.md) for the pilot APK placeholder details.

## How to dispatch

1. Make sure `app/nexora.apk` has been uploaded, or have an APK URL ready.
2. Open the repository on GitHub.
3. Go to **Actions → NEXORA screenshot rig → Run workflow**.
4. Choose a config subset:
   - `all` — all five configurations.
   - `modern` — `modern-dark` and `modern-light`.
   - `layout` — `small-screen` and `big-font`.
   - `rtl` — `rtl-arabic` only.
   - Or choose one individual configuration.
5. Leave `apk_url` blank to test `app/nexora.apk`, or paste a trusted APK URL
   to override it for that run.
6. Start the workflow.

For the first proof run, `modern-dark` alone is the cheapest useful check. Run
`all` after the single-config journey is known to work.

## How to read artifacts

When the run finishes, open the workflow run page and download the artifact
for each configuration:

```text
screenshot-rig-<config>-<run-number>
```

Inside each artifact:

```text
summary.md          Section pass/fail table, warnings, screenshot count
device-info.txt     SDK, model, display, theme, font, locale, package, WebView
journey.log         Timestamped journey steps and selector waits
screenshots/        Numbered PNG files in journey order
ui-dumps/           UIAutomator XML for timeouts and failures
logs/               Logcat tails for failures and the final state
```

Judge the PNG files in numeric order. Start with `summary.md` to see which
sections passed or failed, then inspect the screenshots around any failure.
The workflow also copies each `summary.md` into the GitHub run summary page.

Artifacts from a public repository are public to anyone who can access the
run. The journey uses only synthetic profile names and a fake proxy, and it
does not sign in to any account, so artifacts should not contain personal
data. Do not add real credentials, real proxies, or private URLs to the
journey.

## Permissions choice

The APK is installed **without** `adb install -g`. Runtime permissions are not
pre-granted.

NEXORA's only dangerous runtime permission is `POST_NOTIFICATIONS`, requested
only when download notifications are enabled. This journey does not enable
that setting, so no permission dialog is expected. If a future journey enables
download notifications, it must handle the permission prompt explicitly rather
than silently pre-granting everything.

## Known limits

- An emulator is not Karn's Poco F3. Real-device WebView behaviour, Xiaomi
  quirks, GPU rendering, and performance still need phone confirmation.
- The journey is scripted, not exploratory. It catches regressions on known
  screens; it does not invent new user behaviour.
- WebView version is tied to the emulator API level and Google APIs image.
  Run 1 proved the API 34 `google_apis` image ships WebView
  113.0.5672.136 without `MULTI_PROFILE`, so UI profile creation cannot
  complete on these emulator images. That expected block is
  PASS-WITH-NOTE; populated cards come from the synthetic seed fixture.
- The supplied APK is not debuggable, so `adb run-as` is expected to be
  denied for seeding. The journey tries `run-as` first, then `adb root`
  only on the disposable `google_apis` emulator, and reports
  PASS-WITH-NOTE if neither route is available.
- IP-based timezone/language will resolve to the GitHub runner's country.
  That is expected and is not, by itself, an app bug.
- The fake proxy must report dead/unreachable. A live result would mean the
  test data or network route is wrong and is treated as a failure.
- Display size/density overrides, locale commands, spinner behaviour, and
  text entry under big-font/RTL conditions need first-run confirmation.
- Public artifacts are visible publicly. Keep all journey data synthetic.

## Files

```text
.github/workflows/screenshot-rig.yml  Workflow, matrix, APK validation, artifacts
scripts/journey.sh                    ADB/UIAutomator journey and diagnostics
scripts/ui_query.py                   UIAutomator XML selector helper
scripts/seed/profiles.json            Synthetic direct + fake-proxy profile fixture
scripts/seed/README.md                Seed format and access-route notes
app/README.md                         APK placeholder and pilot binary details
app/nexora.apk                        Uploaded separately; default APK under test
```
