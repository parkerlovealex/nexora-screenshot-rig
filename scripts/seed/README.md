# Seeded profile fixture

`profiles.json` is a synthetic fixture for populated Profiles-page
screenshots. It is not user data and must never contain a real proxy or
credential.

Source-verified storage contract from the NEXORA app:

- `ProfileStore` reads a top-level JSON array from
  `files/profiles.json` in the app-private files directory.
- Each row is a `BrowserProfile` JSON object and must have a nonblank string
  `id`.
- `ProfileCredentialCodec.encode()` removes plaintext `proxyUser` and
  `proxyPass`. It writes Keystore-encrypted `proxyCredentialsEncrypted` only
  when the username or password is nonempty.
- This fixture therefore omits `proxyUser`, `proxyPass`,
  `proxyCredentialsEncrypted`, and the legacy encrypted-password field. The
  seeded manual SOCKS5 profile has a fake non-routable host/port and blank
  credentials, so no encrypted or Keystore-bound data is fabricated.
- Device IDs and OS/RAM/storage values come from the app's bundled
  `assets/devices.json`: `galaxy-s24` and `pixel-9`.
- `userAgent` is intentionally blank. The fixture is for list-card rendering
  only; the journey must not launch either seeded profile into browsing.
- No SharedPreferences, catalog baseline, WebView profile directory, proxy
  status cache, or IP-locale cache is required merely to render the cards.
  The manual proxied card is expected to show the grey unknown-status dot
  because no saved-proxy check outcome exists.

The supplied APK manifest does not declare `android:debuggable`, so
`adb run-as com.nexora.browser` is expected to be denied. The journey tries
`run-as` first. If that is unavailable, it tries `adb root` only on the
disposable `google_apis` emulator, writes the fixture with app ownership,
and returns adbd to unrooted mode. If neither route works, the seeded
section is reported as PASS-WITH-NOTE and the rest of the journey continues.
