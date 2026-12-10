# APK placeholder

Upload `NEXORA-alpha30-profilesfix.apk` into this directory with the exact
filename:

```text
app/nexora.apk
```

The screenshot-rig workflow uses that checked-out APK by default. It does not
need a secret or a release asset for the pilot.

Until `app/nexora.apk` exists, dispatching the workflow without an
`apk_url` override will fail during the APK validation step, before any
emulator starts. That failure is intentional: it prevents screenshots from
being captured against the wrong binary.

Known pilot APK:

- Source filename: `NEXORA-alpha30-profilesfix.apk`
- Size: 7,595,948 bytes
- SHA-256: `94e7663c8c3ce7051c44680f84e7d47f81891cc675fd73b0ba465ebe2014c517`
- Package: `com.nexora.browser`
- Version: `0.4.0-alpha30` (versionCode 34)

The workflow prints the actual size and SHA-256 on every run, including when
an `apk_url` override is used.
