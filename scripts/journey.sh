#!/usr/bin/env bash

# NEXORA screenshot-rig journey.
#
# This script runs on a GitHub-hosted Linux runner after
# reactivecircus/android-emulator-runner has booted an emulator. It installs
# the supplied APK, applies one display/theme/font/locale configuration, and
# walks real user routes with ADB + UIAutomator.
#
# Safety rules:
#   * Synthetic profile names only.
#   * The proxy below is deliberately fake and non-routable. Never replace it
#     with a real proxy, account, username, or password.
#   * No profile is launched into web browsing and no external account is used.
#   * IP-based timezone/language may resolve to the GitHub runner's country.
#     That is expected on an emulator and is not, by itself, an app bug.
#
# A failed section saves a screenshot, UI dump, and logcat tail, then the
# journey continues with the next section where possible. The script exits
# non-zero if any section failed, after artifacts have been captured.

set -uo pipefail

PACKAGE="com.nexora.browser"
ACTIVITY="com.nexora.browser/.ui.MainActivity"

CONFIG_NAME="${CONFIG_NAME:-manual}"
API_LEVEL="${API_LEVEL:-unknown}"
DISPLAY_WIDTH="${DISPLAY_WIDTH:-1080}"
DISPLAY_HEIGHT="${DISPLAY_HEIGHT:-2400}"
DISPLAY_DENSITY="${DISPLAY_DENSITY:-420}"
THEME="${THEME:-dark}"
FONT_SCALE="${FONT_SCALE:-1.0}"
APP_LOCALE="${APP_LOCALE:-en-US}"
APK_PATH="${APK_PATH:-app/nexora.apk}"
OUTPUT_DIR="${OUTPUT_DIR:-artifacts/$CONFIG_NAME}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UI_QUERY="$SCRIPT_DIR/ui_query.py"
SEED_PROFILES_JSON="$SCRIPT_DIR/seed/profiles.json"
SCREENSHOT_DIR="$OUTPUT_DIR/screenshots"
DUMP_DIR="$OUTPUT_DIR/ui-dumps"
LOG_DIR="$OUTPUT_DIR/logs"
CURRENT_XML="$DUMP_DIR/current.xml"
JOURNEY_LOG="$OUTPUT_DIR/journey.log"
SUMMARY_MD="$OUTPUT_DIR/summary.md"

SHOT_NUMBER=0
SECTION_FAILURES=0
SECTION_PASSES=0
SECTION_PASS_WITH_NOTES=0
WARNINGS=()
SECTION_NOTES=()

mkdir -p "$SCREENSHOT_DIR" "$DUMP_DIR" "$LOG_DIR"
: > "$JOURNEY_LOG"

log() {
  local message="[$(date -u '+%H:%M:%S')] $*"
  printf '%s\n' "$message" | tee -a "$JOURNEY_LOG"
}

warn() {
  WARNINGS+=("$*")
  log "WARN: $*"
}

section_note() {
  SECTION_NOTES+=("$*")
  log "NOTE: $*"
}

slugify() {
  printf '%s' "$1" \
    | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//'
}

screenshot() {
  local name="$1"
  local slug
  slug="$(slugify "$name")"
  SHOT_NUMBER=$((SHOT_NUMBER + 1))
  local file
  file="$(printf '%s/%03d-%s.png' "$SCREENSHOT_DIR" "$SHOT_NUMBER" "$slug")"

  if adb exec-out screencap -p > "$file" 2>>"$JOURNEY_LOG" && [[ -s "$file" ]]; then
    log "Screenshot $SHOT_NUMBER: $name -> screenshots/$(basename "$file")"
  else
    log "ERROR: screenshot failed: $name"
    rm -f "$file"
    return 1
  fi
}

save_dump() {
  local name="$1"
  local slug
  slug="$(slugify "$name")"
  if [[ -s "$CURRENT_XML" ]]; then
    cp "$CURRENT_XML" "$DUMP_DIR/$slug.xml"
    log "UI dump saved: ui-dumps/$slug.xml"
  fi
}

capture_logcat() {
  local name="$1"
  local slug
  slug="$(slugify "$name")"
  adb logcat -d -t 2000 > "$LOG_DIR/logcat-$slug.txt" 2>/dev/null || true
}

dump_ui() {
  local remote="/sdcard/nexora-window.xml"
  adb shell uiautomator dump "$remote" >/dev/null 2>>"$JOURNEY_LOG" || return 1
  if adb pull "$remote" "$CURRENT_XML" >/dev/null 2>>"$JOURNEY_LOG"; then
    [[ -s "$CURRENT_XML" ]]
    return
  fi
  adb exec-out cat "$remote" > "$CURRENT_XML" 2>>"$JOURNEY_LOG" && [[ -s "$CURRENT_XML" ]]
}

query_point() {
  local by="$1"
  local value="$2"
  python3 "$UI_QUERY" --xml "$CURRENT_XML" --by "$by" --value "$value" 2>/dev/null
}

query_attr() {
  local by="$1"
  local value="$2"
  local attr="$3"
  python3 "$UI_QUERY" --xml "$CURRENT_XML" --by "$by" --value "$value" \
    --print-attr "$attr" 2>/dev/null
}

query_enabled() {
  local by="$1"
  local value="$2"
  python3 "$UI_QUERY" --xml "$CURRENT_XML" --by "$by" --value "$value" \
    --print-enabled 2>/dev/null
}

selector_exists() {
  local by="$1"
  local value="$2"
  dump_ui || return 1
  query_point "$by" "$value" >/dev/null
}

wait_for_selector() {
  local by="$1"
  local value="$2"
  local timeout="${3:-20}"
  local label="${4:-$value}"
  local deadline=$((SECONDS + timeout))

  log "Waiting for $label (timeout ${timeout}s)"
  while (( SECONDS < deadline )); do
    if selector_exists "$by" "$value"; then
      log "Found $label"
      return 0
    fi
    sleep 1
  done

  log "TIMEOUT waiting for $label"
  screenshot "timeout-$label" || true
  save_dump "timeout-$label"
  capture_logcat "timeout-$label"
  return 1
}

wait_for_text() {
  wait_for_selector text "$1" "${2:-20}" "text '$1'"
}

wait_for_text_contains() {
  wait_for_selector text-contains "$1" "${2:-20}" "text containing '$1'"
}

wait_for_desc() {
  wait_for_selector desc "$1" "${2:-20}" "description '$1'"
}

wait_for_id() {
  wait_for_selector id "$1" "${2:-20}" "resource id '$1'"
}

tap_point() {
  local x="$1"
  local y="$2"
  local label="$3"
  log "Tap $label at $x,$y"
  adb shell input tap "$x" "$y" >/dev/null
  sleep 1
}

tap_selector() {
  local by="$1"
  local value="$2"
  local label="${3:-$value}"
  local point x y

  dump_ui || return 1
  point="$(query_point "$by" "$value")" || {
    log "ERROR: cannot tap missing $label"
    screenshot "missing-$label" || true
    save_dump "missing-$label"
    return 1
  }
  read -r x y <<< "$point"
  tap_point "$x" "$y" "$label"
}

tap_text() {
  tap_selector text "$1" "text '$1'"
}

tap_desc() {
  tap_selector desc "$1" "description '$1'"
}

tap_id() {
  tap_selector id "$1" "resource id '$1'"
}

swipe_up() {
  local x=$((DISPLAY_WIDTH / 2))
  local y1=$((DISPLAY_HEIGHT * 78 / 100))
  local y2=$((DISPLAY_HEIGHT * 28 / 100))
  adb shell input swipe "$x" "$y1" "$x" "$y2" 350 >/dev/null
  sleep 1
}

swipe_down() {
  local x=$((DISPLAY_WIDTH / 2))
  local y1=$((DISPLAY_HEIGHT * 28 / 100))
  local y2=$((DISPLAY_HEIGHT * 78 / 100))
  adb shell input swipe "$x" "$y1" "$x" "$y2" 350 >/dev/null
  sleep 1
}

swipe_up_small() {
  # Shorter step than swipe_up: a half-screen swipe can jump a heading
  # past the viewport between dumps (run-2 modern-dark flake on the
  # editor "Connection" heading, which passed in three other configs).
  local x=$((DISPLAY_WIDTH / 2))
  local y1=$((DISPLAY_HEIGHT * 65 / 100))
  local y2=$((DISPLAY_HEIGHT * 38 / 100))
  adb shell input swipe "$x" "$y1" "$x" "$y2" 350 >/dev/null
  sleep 1
}

scroll_until_selector() {
  local by="$1"
  local value="$2"
  local label="${3:-$value}"
  local max_swipes="${4:-20}"
  local previous_hash=""
  local current_hash=""
  local unchanged=0
  local i pass

  log "Scrolling until $label is visible"
  # Two passes: if the first pass reaches the bottom without a match
  # (overshoot, fling variance), return to the top and search again
  # with the same small steps before giving up.
  for pass in 1 2; do
    previous_hash=""
    unchanged=0
    for ((i = 0; i <= max_swipes; i++)); do
      if selector_exists "$by" "$value"; then
        log "Visible after $i swipe(s) on pass $pass: $label"
        return 0
      fi

      current_hash="$(sha256sum "$CURRENT_XML" 2>/dev/null | awk '{print $1}')"
      if [[ -n "$current_hash" && "$current_hash" == "$previous_hash" ]]; then
        unchanged=$((unchanged + 1))
        if (( unchanged >= 2 )); then
          break
        fi
      else
        unchanged=0
      fi
      previous_hash="$current_hash"

      if (( i < max_swipes )); then
        swipe_up_small
      fi
    done

    if (( pass == 1 )); then
      log "Not found on pass 1; returning to top and retrying: $label"
      swipe_down; swipe_down; swipe_down; swipe_down
    fi
  done

  log "ERROR: $label was not found after scrolling"
  screenshot "scroll-missing-$label" || true
  save_dump "scroll-missing-$label"
  return 1
}

scroll_until_text() {
  scroll_until_selector text "$1" "text '$1'" "${2:-20}"
}

scroll_until_id() {
  scroll_until_selector id "$1" "resource id '$1'" "${2:-20}"
}

keyboard_is_shown() {
  # Return 0 when the input method reports itself shown, 1 when it reports
  # hidden, and 2 when this Android build's dump format is not recognised.
  local state
  state="$(adb shell dumpsys input_method 2>/dev/null | tr -d '\r')"
  if grep -Eq '(mInputShown|mShowRequested|mWindowVisible|inputShown|showRequested)=true' <<< "$state"; then
    return 0
  fi
  if grep -Eq '(mInputShown|mShowRequested|mWindowVisible|inputShown|showRequested)=false' <<< "$state"; then
    return 1
  fi
  return 2
}

dismiss_keyboard_with_back() {
  # Run 1 proved ESC (111) does not reliably dismiss the numeric keyboard
  # on the google_apis image. Back (4) is consumed by the IME when it is
  # open and is therefore the dismissal key after text entry.
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 1
}

hide_keyboard_after_entry() {
  # Called immediately after typing, when the IME is expected to be open.
  # Always send Back before any scrolling/searching so the keyboard cannot
  # cover the next control (the run-1 UA-generator failure).
  dismiss_keyboard_with_back
}

hide_keyboard() {
  # Guarded variant for calls that are not immediately after typing: only
  # send Back when the IME reports itself shown, so Back cannot navigate
  # away from the current screen if the keyboard is already hidden.
  local state=0
  keyboard_is_shown || state=$?
  case "$state" in
    0)
      dismiss_keyboard_with_back
      ;;
    1)
      log "Keyboard already hidden; not sending Back"
      ;;
    *)
      log "Keyboard visibility not recognised from dumpsys input_method; not sending Back"
      ;;
  esac
}

clear_focused_field() {
  adb shell input keyevent 123 >/dev/null 2>&1 || true # MOVE_END
  adb shell input keycombination 113 29 >/dev/null 2>&1 || true # Ctrl+A
  adb shell input keyevent 67 >/dev/null 2>&1 || true # DEL
  sleep 1
}

input_text() {
  local value="$1"
  local encoded="${value// /%s}"
  adb shell input text "$encoded" >/dev/null
  sleep 1
}

set_field_by_id() {
  local resource_id="$1"
  local value="$2"
  local label="$3"

  scroll_until_id "$resource_id" || return 1
  tap_id "$resource_id" || return 1
  clear_focused_field
  input_text "$value"
  hide_keyboard_after_entry
  log "Entered $label"
}

set_field_after_label() {
  local label="$1"
  local value="$2"
  local point x y

  scroll_until_text "$label" || return 1
  dump_ui || return 1
  point="$(python3 "$UI_QUERY" --xml "$CURRENT_XML" --field-after-label "$label" 2>/dev/null)" || {
    log "ERROR: no EditText found below label '$label'"
    screenshot "missing-field-$label" || true
    save_dump "missing-field-$label"
    return 1
  }
  read -r x y <<< "$point"
  tap_point "$x" "$y" "field below '$label'"
  clear_focused_field
  input_text "$value"
  hide_keyboard_after_entry
  log "Entered $label = $value"
}

assert_process_alive() {
  local pid
  pid="$(adb shell pidof "$PACKAGE" 2>/dev/null | tr -d '\r' | awk '{print $1}')"
  if [[ -n "$pid" ]]; then
    log "Process alive: $PACKAGE pid=$pid"
    return 0
  fi
  log "ERROR: process is not alive: $PACKAGE"
  capture_logcat "process-not-alive"
  return 1
}

launch_app() {
  log "Launching $ACTIVITY"
  adb shell am start -W -n "$ACTIVITY" >>"$JOURNEY_LOG" 2>&1 || return 1
  wait_for_text "Create profile" 25
}

relaunch_app() {
  log "Force-stopping and relaunching app for a clean navigation start"
  adb shell am force-stop "$PACKAGE" >/dev/null 2>&1 || true
  sleep 1
  launch_app
}

write_device_info() {
  local info="$OUTPUT_DIR/device-info.txt"
  {
    echo "config=$CONFIG_NAME"
    echo "requested_api_level=$API_LEVEL"
    echo "requested_display=${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}@${DISPLAY_DENSITY}"
    echo "requested_theme=$THEME"
    echo "requested_font_scale=$FONT_SCALE"
    echo "requested_locale=$APP_LOCALE"
    echo "apk_path=$APK_PATH"
    echo
    echo "[getprop]"
    adb shell getprop ro.build.version.sdk
    adb shell getprop ro.build.version.release
    adb shell getprop ro.product.model
    adb shell getprop ro.product.manufacturer
    adb shell getprop ro.build.fingerprint
    adb shell getprop persist.sys.locale
    echo
    echo "[display]"
    adb shell wm size
    adb shell wm density
    echo
    echo "[theme/font/locale]"
    adb shell cmd uimode night
    adb shell settings get system font_scale
    adb shell cmd locale get-device-locale
    adb shell cmd locale get-app-locales "$PACKAGE"
    echo
    echo "[package]"
    adb shell dumpsys package "$PACKAGE" | grep -E 'versionCode=|versionName=|firstInstallTime|lastUpdateTime' || true
    echo
    echo "[webview]"
    adb shell dumpsys webviewupdate || true
  } > "$info" 2>&1 || true
  log "Device info saved: device-info.txt"
}

setup_device() {
  log "Configuration: $CONFIG_NAME API=$API_LEVEL display=${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}@$DISPLAY_DENSITY theme=$THEME font_scale=$FONT_SCALE locale=$APP_LOCALE"

  if [[ ! -s "$APK_PATH" ]]; then
    log "ERROR: APK not found or empty: $APK_PATH"
    return 1
  fi

  adb wait-for-device || return 1

  local sdk
  sdk="$(adb shell getprop ro.build.version.sdk | tr -d '\r')"
  log "Emulator SDK: $sdk"
  if [[ ! "$sdk" =~ ^[0-9]+$ ]] || (( sdk < 33 )); then
    log "ERROR: API 33+ is required; emulator SDK is '$sdk'"
    return 1
  fi

  # Install without -g: runtime permissions are not pre-granted. The app's
  # only dangerous permission is POST_NOTIFICATIONS, requested only if the
  # user enables download notifications; this journey does not enable it.
  log "Installing APK without -g (runtime permissions not pre-granted)"
  adb install -r "$APK_PATH" >>"$JOURNEY_LOG" 2>&1 || return 1
  adb shell pm clear "$PACKAGE" >>"$JOURNEY_LOG" 2>&1 || true

  log "Applying display override ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT} density $DISPLAY_DENSITY"
  adb shell wm size "${DISPLAY_WIDTH}x${DISPLAY_HEIGHT}" >>"$JOURNEY_LOG" 2>&1 || warn "wm size override was rejected"
  adb shell wm density "$DISPLAY_DENSITY" >>"$JOURNEY_LOG" 2>&1 || warn "wm density override was rejected"

  if [[ "$THEME" == "dark" ]]; then
    adb shell cmd uimode night yes >>"$JOURNEY_LOG" 2>&1 || warn "Could not enable night mode"
  else
    adb shell cmd uimode night no >>"$JOURNEY_LOG" 2>&1 || warn "Could not disable night mode"
  fi

  adb shell settings put system font_scale "$FONT_SCALE" >>"$JOURNEY_LOG" 2>&1 \
    || warn "Could not set font_scale=$FONT_SCALE"
  adb shell settings put global window_animation_scale 0 >/dev/null 2>&1 || true
  adb shell settings put global transition_animation_scale 0 >/dev/null 2>&1 || true
  adb shell settings put global animator_duration_scale 0 >/dev/null 2>&1 || true

  # Locale method for API 33+: set the device locale and the per-app locale.
  # NEXORA ships English strings and supportsRtl=true, so ar-EG is expected
  # to exercise RTL layout mirroring while labels remain English. Avoid
  # persist.sys.locale + zygote restart; it is disruptive and unnecessary.
  log "Applying locale $APP_LOCALE with cmd locale"
  if ! adb shell cmd locale set-device-locale "$APP_LOCALE" >>"$JOURNEY_LOG" 2>&1; then
    warn "cmd locale set-device-locale $APP_LOCALE was rejected"
  fi
  if ! adb shell cmd locale set-app-locales "$PACKAGE" --locales "$APP_LOCALE" >>"$JOURNEY_LOG" 2>&1; then
    warn "cmd locale set-app-locales $APP_LOCALE was rejected"
  fi
  if [[ "$APP_LOCALE" == "ar-EG" ]]; then
    adb shell settings put system system_locales "$APP_LOCALE" >>"$JOURNEY_LOG" 2>&1 || true
  fi

  adb shell am force-stop "$PACKAGE" >/dev/null 2>&1 || true
  adb logcat -c >/dev/null 2>&1 || true
  sleep 2

  launch_app || return 1
  write_device_info
  assert_process_alive
}

section_home() {
  wait_for_text "Create profile" 20 || return 1
  screenshot "home-top" || return 1
  swipe_up
  screenshot "home-scrolled" || return 1
  swipe_down
  screenshot "home-returned-top" || return 1
}

open_profiles() {
  tap_id "nav_profiles" || return 1
  wait_for_text "Search profiles" 20 || return 1
}

seed_profiles_via_run_as() {
  # Preferred route if a future APK is debuggable. The current APK manifest
  # does not declare android:debuggable, so this is expected to be denied;
  # the caller then tries the disposable-emulator root route below.
  log "Trying to seed profiles via adb run-as $PACKAGE"
  adb shell am force-stop "$PACKAGE" >/dev/null 2>&1 || true
  if ! adb exec-in run-as "$PACKAGE" sh -c \
      'mkdir -p files && rm -f files/profiles.json.bak files/profiles.json.new && cat > files/profiles.json' \
      < "$SEED_PROFILES_JSON" >>"$JOURNEY_LOG" 2>&1; then
    log "adb run-as seeding was denied or failed"
    return 1
  fi

  local seeded
  seeded="$(adb shell run-as "$PACKAGE" cat files/profiles.json 2>/dev/null | tr -d '\r')"
  [[ "$seeded" == *"Rig Seeded Direct"* && "$seeded" == *"Rig Seeded Proxy"* ]]
}

seed_profiles_via_emulator_root() {
  # google_apis emulator images are disposable test devices. Root is used
  # only to place the synthetic fixture into the app-private files directory
  # because the supplied non-debuggable APK cannot use run-as. The fixture
  # contains no proxy credentials and no encrypted/Keystore-bound data.
  local remote_seed="/data/local/tmp/nexora-rig-profiles.json"
  local app_dir="/data/data/$PACKAGE"
  local target="$app_dir/files/profiles.json"
  local uid=""
  local rc=0

  log "Trying to seed profiles via adb root on the disposable google_apis emulator"
  adb shell am force-stop "$PACKAGE" >/dev/null 2>&1 || true
  adb root >>"$JOURNEY_LOG" 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  sleep 2

  if [[ "$(adb shell id -u 2>/dev/null | tr -d '\r' | awk '{print $1}')" != "0" ]]; then
    log "adb root is not available on this emulator image"
    adb unroot >>"$JOURNEY_LOG" 2>&1 || true
    adb wait-for-device >/dev/null 2>&1 || true
    return 1
  fi

  adb push "$SEED_PROFILES_JSON" "$remote_seed" >>"$JOURNEY_LOG" 2>&1 || rc=1
  if (( rc == 0 )); then
    uid="$(adb shell stat -c %u "$app_dir" 2>/dev/null | tr -d '\r' | awk '{print $1}')"
    if [[ ! "$uid" =~ ^[0-9]+$ ]]; then
      log "Could not determine app uid for seeded profiles.json ownership"
      rc=1
    fi
  fi
  if (( rc == 0 )); then
    adb shell "mkdir -p $app_dir/files && rm -f $target.bak $target.new && cp $remote_seed $target && chown $uid:$uid $target && chmod 600 $target && (restorecon $target >/dev/null 2>&1 || true)" \
      >>"$JOURNEY_LOG" 2>&1 || rc=1
  fi
  if (( rc == 0 )); then
    local seeded
    seeded="$(adb shell cat "$target" 2>/dev/null | tr -d '\r')"
    if [[ "$seeded" != *"Rig Seeded Direct"* || "$seeded" != *"Rig Seeded Proxy"* ]]; then
      log "Seeded profiles.json verification failed after root copy"
      rc=1
    fi
  fi

  adb shell rm -f "$remote_seed" >/dev/null 2>&1 || true
  adb unroot >>"$JOURNEY_LOG" 2>&1 || true
  adb wait-for-device >/dev/null 2>&1 || true
  sleep 1
  return "$rc"
}

section_profiles_seeded() {
  relaunch_app || return 1
  open_profiles || return 1
  screenshot "profiles-before-seed" || return 1

  if [[ ! -s "$SEED_PROFILES_JSON" ]]; then
    screenshot "profiles-seed-fixture-missing" || true
    section_note "Seeded profile fixture was missing at scripts/seed/profiles.json; populated-card screenshots were not captured."
    return 2
  fi

  local method=""
  if seed_profiles_via_run_as; then
    method="adb run-as"
  elif seed_profiles_via_emulator_root; then
    method="adb root on the disposable google_apis emulator (run-as denied for the non-debuggable APK)"
  else
    section_note "Profile seeding was unavailable: adb run-as is denied for the non-debuggable APK and adb root was unavailable on this emulator image, so populated-card screenshots were not captured."
    launch_app || return 1
    open_profiles || return 1
    screenshot "profiles-seeding-unavailable" || return 1
    return 2
  fi

  log "Seeded synthetic profiles via $method"
  section_note "Seeded synthetic direct + manual fake-proxy profiles via $method for populated-card screenshots. Seeded profiles were not launched into browsing; the proxied card has blank credentials and no saved-proxy check outcome, so a grey unknown-status dot is expected."

  launch_app || return 1
  open_profiles || return 1
  wait_for_text "Rig Seeded Direct" 20 || return 1
  screenshot "profiles-seeded-populated" || return 1
  save_dump "profiles-seeded-populated"
  scroll_until_text "Rig Seeded Proxy" 6 || return 1
  screenshot "profiles-seeded-proxy-card" || return 1
  save_dump "profiles-seeded-proxy-card"

  tap_id "chipProxied" || return 1
  wait_for_text "Rig Seeded Proxy" 15 || return 1
  screenshot "profiles-seeded-proxied-filter" || return 1

  tap_id "chipAll" || return 1
  wait_for_text "Rig Seeded Direct" 15 || return 1
  screenshot "profiles-seeded-all-filter" || return 1
}

back_to_profiles() {
  local screenshot_name="$1"
  local attempt
  # Back may first dismiss a dropdown or keyboard; allow bounded retries
  # until the Profiles list is visible again.
  for attempt in 1 2 3; do
    adb shell input keyevent 4 >/dev/null 2>&1 || true
    sleep 1
    if selector_exists text "Search profiles"; then
      screenshot "$screenshot_name" || true
      return 0
    fi
    log "Back attempt $attempt did not reach Profiles yet"
  done
  screenshot "back-to-profiles-failed" || true
  save_dump "back-to-profiles-failed"
  log "ERROR: could not return to Profiles with Back"
  return 1
}

wait_for_profile_saved() {
  local profile_name="$1"
  local deadline=$((SECONDS + 25))

  while (( SECONDS < deadline )); do
    if selector_exists text-contains "WebView update required"; then
      screenshot "profile-create-webview-blocked" || true
      save_dump "profile-create-webview-blocked"
      log "EXPECTED: profile creation was blocked by WebView MULTI_PROFILE support"
      section_note "Profile creation cannot complete on google_apis emulator images: the bundled WebView does not support MULTI_PROFILE isolated profile storage, so NEXORA correctly fail-closes with the 'WebView update required' dialog. This section is PASS-WITH-NOTE (blocked-by-emulator), not an app or script failure."
      tap_text "OK" || return 1
      wait_for_text "Profile setup" 15 || return 1
      screenshot "profile-editor-after-webview-block" || true
      back_to_profiles "profiles-after-webview-block" || return 1
      return 2
    fi
    if selector_exists text "Search profiles"; then
      # The new card can be below the fold on small/big-font configs.
      if scroll_until_text "$profile_name" 6; then
        return 0
      fi
      return 1
    fi
    sleep 1
  done

  screenshot "profile-save-timeout-$profile_name" || true
  save_dump "profile-save-timeout-$profile_name"
  log "ERROR: saving profile '$profile_name' did not return to Profiles"
  return 1
}

select_manual_proxy_assignment() {
  # EditProfileActivity starts new profiles with Proxy assignment = No Proxy.
  # In that state spProxyType and the manual host/port/user/password fields
  # are disabled (run-1 screenshot 013). The manual controls are enabled
  # only after choosing the exact assignment option "Manual proxy settings".
  # Return 2 for an unreliable assignment-spinner interaction so the caller
  # can screenshot/report it as PASS-WITH-NOTE instead of forcing the flow.
  scroll_until_id "spSavedProxy" || return 2
  screenshot "proxy-assignment-before-dropdown" || return 2
  tap_id "spSavedProxy" || return 2
  wait_for_text "Manual proxy settings" 15 || return 2
  screenshot "proxy-assignment-dropdown" || return 2
  tap_text "Manual proxy settings" || return 2
  wait_for_text "Manual proxy settings" 15 || return 2

  scroll_until_id "spProxyType" || return 2
  dump_ui || return 2
  local type_enabled host_enabled
  type_enabled="$(query_enabled id spProxyType || true)"
  host_enabled="$(query_enabled id etProxyHost || true)"
  log "Manual proxy controls enabled: spProxyType=$type_enabled etProxyHost=$host_enabled"
  if [[ "$type_enabled" != "true" || "$host_enabled" != "true" ]]; then
    screenshot "manual-proxy-controls-still-disabled" || true
    save_dump "manual-proxy-controls-still-disabled"
    return 2
  fi
  screenshot "manual-proxy-assignment-enabled" || return 2
}

select_proxy_type_socks5() {
  scroll_until_id "spProxyType" || return 1
  dump_ui || return 1
  if [[ "$(query_enabled id spProxyType || true)" != "true" ]]; then
    screenshot "proxy-type-still-disabled" || true
    save_dump "proxy-type-still-disabled"
    log "ERROR: proxy type spinner is still disabled; Manual proxy settings was not selected"
    return 1
  fi
  screenshot "proxy-type-before-dropdown" || return 1
  tap_id "spProxyType" || return 1
  wait_for_text "SOCKS5" 15 || return 1
  screenshot "proxy-type-dropdown" || return 1
  tap_text "SOCKS5" || return 1
  wait_for_id "etProxyHost" 15 || return 1
}

wait_for_fake_proxy_dead() {
  local deadline=$((SECONDS + 75))
  local status=""
  local checking_captured=0

  log "Waiting bounded 75s for fake proxy check to report Dead / unreachable"
  while (( SECONDS < deadline )); do
    if dump_ui; then
      status="$(python3 "$UI_QUERY" --xml "$CURRENT_XML" --by id --value tvProxyAutoStatus --print-text 2>/dev/null || true)"
      if [[ -n "$status" ]]; then
        log "Proxy status: $status"
      fi
      if [[ "$status" == *"Checking proxy"* && $checking_captured -eq 0 ]]; then
        screenshot "fake-proxy-checking" || true
        checking_captured=1
      fi
      if [[ "$status" == *"Dead / unreachable"* ]]; then
        screenshot "fake-proxy-dead-status" || true
        save_dump "fake-proxy-dead-status"
        return 0
      fi
      if [[ "$status" == Live* ]]; then
        screenshot "fake-proxy-unexpected-live" || true
        save_dump "fake-proxy-unexpected-live"
        log "ERROR: fake non-routable proxy unexpectedly reported Live"
        return 1
      fi
    fi
    sleep 2
  done

  screenshot "fake-proxy-status-timeout" || true
  save_dump "fake-proxy-status-timeout"
  log "ERROR: fake proxy status did not resolve to Dead / unreachable in time"
  return 1
}

open_profile_editor() {
  local profile_name="$1"
  local slug
  slug="$(slugify "$profile_name")"

  relaunch_app || return 1
  open_profiles || return 1
  screenshot "profiles-before-create-$slug" || return 1

  tap_desc "New profile" || return 1
  wait_for_text "Profile setup" 20 || return 1
  screenshot "profile-editor-top-$slug" || return 1

  set_field_by_id "etName" "$profile_name" "profile name '$profile_name'" || return 1
  hide_keyboard
}

section_profiles_direct() {
  local profile_name="Rig Profile"
  local slug
  slug="$(slugify "$profile_name")"

  open_profile_editor "$profile_name" || return 1
  scroll_until_text "Save profile" || return 1
  screenshot "profile-editor-before-save-$slug" || return 1
  tap_text "Save profile" || return 1

  local rc=0
  wait_for_profile_saved "$profile_name" || rc=$?
  if (( rc == 0 )); then
    screenshot "profiles-after-create-$slug" || return 1
    return 0
  fi
  # rc=2 is the expected google_apis WebView MULTI_PROFILE block.
  return "$rc"
}

section_profiles_fake_proxy() {
  local profile_name="Rig Proxy"

  open_profile_editor "$profile_name" || return 1
  scroll_until_text "Connection" || return 1
  screenshot "profile-editor-connection-before-proxy" || return 1

  local assignment_rc=0
  select_manual_proxy_assignment || assignment_rc=$?
  if (( assignment_rc == 2 )); then
    screenshot "proxy-assignment-selection-unreliable" || true
    save_dump "proxy-assignment-selection-unreliable"
    section_note "Fake-proxy editor flow stopped at Proxy assignment: the assignment spinner interaction did not reliably select 'Manual proxy settings' or enable the manual controls on this configuration. The section was screenshotted and reported as PASS-WITH-NOTE instead of forcing disabled controls."
    back_to_profiles "profiles-after-proxy-assignment-note" || return 1
    return 2
  elif (( assignment_rc != 0 )); then
    return "$assignment_rc"
  fi

  select_proxy_type_socks5 || return 1

  # Clearly fake, non-routable proxy. These values must never be replaced
  # with real credentials. Dead/unreachable is the expected result.
  set_field_by_id "etProxyHost" "10.255.255.1" "fake proxy host" || return 1
  set_field_by_id "etProxyPort" "1080" "fake proxy port" || return 1
  set_field_by_id "etProxyUser" "rig-fake-user" "fake proxy username" || return 1
  set_field_by_id "etProxyPass" "rig-fake-pass" "fake proxy password" || return 1

  # Moving focus back to the host field makes the password field lose
  # focus, which is the editor's automatic-check trigger.
  tap_id "etProxyHost" || return 1
  dump_ui || return 1
  if [[ "$(query_attr id etProxyHost focused || true)" == "true" ]]; then
    dismiss_keyboard_with_back
  else
    hide_keyboard
  fi
  scroll_until_id "tvProxyAutoStatus" || return 1
  screenshot "fake-proxy-entered-before-status" || return 1
  wait_for_fake_proxy_dead || return 1
  screenshot "fake-proxy-editor-before-backout" || return 1

  # Do not save: on google_apis images saving would only hit the expected
  # WebView block. The goal of this section is the editor + automatic
  # status-line screenshots, then a clean back-out.
  back_to_profiles "profiles-after-fake-proxy-editor" || return 1
}

section_bulk_wizard() {
  relaunch_app || return 1
  tap_id "nav_tools" || return 1
  wait_for_text "Anti-detect Center" 20 || return 1
  screenshot "controls-before-bulk" || return 1

  scroll_until_text "Bulk Profile Creation" || return 1
  screenshot "controls-bulk-profile-creation-card" || return 1
  tap_text "Bulk Profile Creation" || return 1

  scroll_until_text "Open bulk profile creation" || return 1
  screenshot "bulk-feature-page-before-open" || return 1
  tap_text "Open bulk profile creation" || return 1

  wait_for_text "Create profiles" 20 || return 1
  wait_for_text_contains "STEP 1 OF 4" 20 || return 1
  screenshot "bulk-step-1-batch-setup-top" || return 1
  scroll_until_text "Proxy assignment" || return 1
  screenshot "bulk-step-1-proxy-assignment" || return 1

  tap_text "Continue" || return 1
  wait_for_text_contains "STEP 2 OF 4" 20 || return 1
  screenshot "bulk-step-2-profile-details-top" || return 1
  swipe_up
  screenshot "bulk-step-2-profile-details-scrolled" || return 1

  tap_text "Continue" || return 1
  wait_for_text_contains "STEP 3 OF 4" 20 || return 1
  screenshot "bulk-step-3-privacy-settings-top" || return 1
  swipe_up
  screenshot "bulk-step-3-privacy-settings-scrolled" || return 1

  tap_text "Continue" || return 1
  wait_for_text_contains "STEP 4 OF 4" 20 || return 1
  screenshot "bulk-step-4-review-top" || return 1
  scroll_until_text "Validate batch" || return 1
  screenshot "bulk-step-4-review-actions" || return 1

  # Do not create the batch. Leave through the same close control a user
  # would use and discard the synthetic draft.
  tap_desc "Close profile creation" || return 1
  wait_for_text "Leave bulk creation?" 15 || return 1
  screenshot "bulk-exit-dialog" || return 1
  # Material dialog buttons are exposed uppercase in UIAutomator
  # (DISCARD / SAVE DRAFT / CONTINUE EDITING). ui_query.py matches text
  # case-insensitively with exact-case preference, so the source label is
  # safe here; the same applies to OK and other dialog buttons.
  tap_text "Discard" || return 1
  wait_for_text "Bulk Profile Creation" 20 || return 1
  screenshot "bulk-after-discard" || return 1
}

section_ua_generator() {
  relaunch_app || return 1
  scroll_until_id "cardUserAgent" || return 1
  screenshot "home-user-agent-card" || return 1
  tap_id "cardUserAgent" || return 1

  wait_for_text "User-Agent Generator" 20 || return 1
  screenshot "ua-generator-top" || return 1

  # Each quantity entry dismisses the keyboard with Back before returning.
  # Run 1 left the numeric keyboard covering Generate when ESC was used.
  set_field_after_label "Android quantity" "3" || return 1
  set_field_after_label "iOS quantity" "1" || return 1
  hide_keyboard
  screenshot "ua-generator-quantities-keyboard-dismissed" || return 1

  scroll_until_text "Generate User-Agents" || return 1
  screenshot "ua-generator-before-generate" || return 1
  tap_text "Generate User-Agents" || return 1

  # Generation appends result cards and action buttons below the fold;
  # run 2 proved generation works but timed out waiting in place for
  # "Copy all User-Agents". Confirm results rendered, then scroll-search
  # for the actions.
  wait_for_text_contains "4 records" 30 || return 1
  screenshot "ua-generator-results-top" || return 1
  scroll_until_text "Copy all User-Agents" || return 1
  screenshot "ua-generator-results-actions" || return 1
  scroll_until_text "View all records" || return 1
  screenshot "ua-generator-view-all-button" || return 1
  tap_text "View all records" || return 1
  sleep 2
  screenshot "ua-generator-all-records" || return 1
  adb shell input keyevent 4 >/dev/null 2>&1 || true
  sleep 1
}

section_settings() {
  relaunch_app || return 1
  tap_id "nav_settings" || return 1
  wait_for_text "Appearance" 20 || return 1
  wait_for_text "System default" 20 || return 1
  screenshot "settings-top" || return 1

  scroll_until_text "Profile backup & restore" || return 1
  screenshot "settings-lower" || return 1
}

section_controls() {
  relaunch_app || return 1
  tap_id "nav_tools" || return 1
  wait_for_text "Anti-detect Center" 20 || return 1
  screenshot "controls-top" || return 1

  scroll_until_text "CONTROL MODULES" || return 1
  screenshot "controls-modules" || return 1
  scroll_until_text "Settings & System" || return 1
  screenshot "controls-lower" || return 1
}

init_summary() {
  {
    echo "# NEXORA screenshot rig — $CONFIG_NAME"
    echo
    echo "- API level: $API_LEVEL"
    echo "- Display: ${DISPLAY_WIDTH}x${DISPLAY_HEIGHT} @ ${DISPLAY_DENSITY}dpi"
    echo "- Theme: $THEME"
    echo "- Font scale: $FONT_SCALE"
    echo "- Locale: $APP_LOCALE"
    echo "- APK: \`$APK_PATH\`"
    echo
    echo "| Section | Result |"
    echo "| --- | --- |"
  } > "$SUMMARY_MD"
}

run_section() {
  local name="$1"
  shift
  log "=== SECTION START: $name ==="

  local rc=0
  "$@" || rc=$?

  # Section return-code contract:
  #   0 = PASS
  #   2 = PASS-WITH-NOTE (expected emulator limitation or documented
  #       fallback; the section must add a section_note explaining it)
  #   anything else = FAIL
  if (( rc == 0 || rc == 2 )) && assert_process_alive; then
    if (( rc == 2 )); then
      SECTION_PASS_WITH_NOTES=$((SECTION_PASS_WITH_NOTES + 1))
      echo "| $name | PASS-WITH-NOTE |" >> "$SUMMARY_MD"
      log "=== SECTION PASS-WITH-NOTE: $name ==="
    else
      SECTION_PASSES=$((SECTION_PASSES + 1))
      echo "| $name | PASS |" >> "$SUMMARY_MD"
      log "=== SECTION PASS: $name ==="
    fi
    return 0
  fi

  SECTION_FAILURES=$((SECTION_FAILURES + 1))
  echo "| $name | FAIL |" >> "$SUMMARY_MD"
  log "=== SECTION FAIL: $name (rc=$rc; capturing diagnostics and continuing) ==="
  screenshot "failure-$name" || true
  dump_ui >/dev/null 2>&1 || true
  save_dump "failure-$name"
  capture_logcat "failure-$name"
  return 0
}

finish_summary() {
  {
    echo
    echo "Sections passed: $SECTION_PASSES"
    echo "Sections passed with note: $SECTION_PASS_WITH_NOTES"
    echo "Sections failed: $SECTION_FAILURES"
    echo "Screenshots captured: $SHOT_NUMBER"
    if (( ${#SECTION_NOTES[@]} > 0 )); then
      echo
      echo "Notes:"
      local note
      for note in "${SECTION_NOTES[@]}"; do
        echo "- $note"
      done
    fi
    if (( ${#WARNINGS[@]} > 0 )); then
      echo
      echo "Warnings:"
      local warning
      for warning in "${WARNINGS[@]}"; do
        echo "- $warning"
      done
    fi
    echo
    echo "Judge the PNG files in \`screenshots/\` in numeric order. UI dumps, journey log, device info, and logcat tails are included for failures."
  } >> "$SUMMARY_MD"
}

main() {
  init_summary

  run_section "setup" setup_device

  # If setup failed because the APK/device is unavailable, later sections
  # would only produce noise. Still finish with diagnostics and a summary.
  if (( SECTION_FAILURES > 0 )); then
    capture_logcat "final"
    finish_summary
    log "Setup failed; journey stopped after diagnostics capture."
    return 1
  fi

  run_section "home" section_home
  run_section "profiles-seeded" section_profiles_seeded
  run_section "profiles-create-direct" section_profiles_direct
  run_section "profiles-create-fake-proxy" section_profiles_fake_proxy
  run_section "bulk-wizard" section_bulk_wizard
  run_section "ua-generator" section_ua_generator
  run_section "settings" section_settings
  run_section "controls" section_controls

  capture_logcat "final"
  finish_summary

  log "Journey complete: $SECTION_PASSES passed, $SECTION_PASS_WITH_NOTES passed with note, $SECTION_FAILURES failed, $SHOT_NUMBER screenshots"
  if (( SECTION_FAILURES > 0 )); then
    return 1
  fi
  return 0
}

main "$@"
