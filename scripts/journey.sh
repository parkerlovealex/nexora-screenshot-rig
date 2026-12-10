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
SCREENSHOT_DIR="$OUTPUT_DIR/screenshots"
DUMP_DIR="$OUTPUT_DIR/ui-dumps"
LOG_DIR="$OUTPUT_DIR/logs"
CURRENT_XML="$DUMP_DIR/current.xml"
JOURNEY_LOG="$OUTPUT_DIR/journey.log"
SUMMARY_MD="$OUTPUT_DIR/summary.md"

SHOT_NUMBER=0
SECTION_FAILURES=0
SECTION_PASSES=0
WARNINGS=()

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

scroll_until_selector() {
  local by="$1"
  local value="$2"
  local label="${3:-$value}"
  local max_swipes="${4:-12}"
  local previous_hash=""
  local current_hash=""
  local unchanged=0
  local i

  log "Scrolling until $label is visible"
  for ((i = 0; i <= max_swipes; i++)); do
    if selector_exists "$by" "$value"; then
      log "Visible after $i swipe(s): $label"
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
      swipe_up
    fi
  done

  log "ERROR: $label was not found after scrolling"
  screenshot "scroll-missing-$label" || true
  save_dump "scroll-missing-$label"
  return 1
}

scroll_until_text() {
  scroll_until_selector text "$1" "text '$1'" "${2:-12}"
}

scroll_until_id() {
  scroll_until_selector id "$1" "resource id '$1'" "${2:-12}"
}

hide_keyboard() {
  # ESC dismisses the soft keyboard without using Back, which could leave
  # the current screen if the keyboard was already hidden.
  adb shell input keyevent 111 >/dev/null 2>&1 || true
  sleep 1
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
  hide_keyboard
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

wait_for_profile_saved() {
  local profile_name="$1"
  local deadline=$((SECONDS + 25))

  while (( SECONDS < deadline )); do
    if selector_exists text-contains "WebView update required"; then
      screenshot "profile-create-webview-blocked" || true
      save_dump "profile-create-webview-blocked"
      log "ERROR: profile creation was blocked by WebView MULTI_PROFILE support"
      tap_text "OK" || true
      return 1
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

select_proxy_type_socks5() {
  scroll_until_id "spProxyType" || return 1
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

create_profile() {
  local profile_name="$1"
  local use_fake_proxy="$2"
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

  if [[ "$use_fake_proxy" == "yes" ]]; then
    scroll_until_text "Connection" || return 1
    screenshot "profile-editor-connection-before-proxy" || return 1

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
    hide_keyboard
    scroll_until_id "tvProxyAutoStatus" || return 1
    screenshot "fake-proxy-entered-before-status" || return 1
    wait_for_fake_proxy_dead || return 1
  fi

  scroll_until_text "Save profile" || return 1
  screenshot "profile-editor-before-save-$slug" || return 1
  tap_text "Save profile" || return 1
  wait_for_profile_saved "$profile_name" || return 1
  screenshot "profiles-after-create-$slug" || return 1
}

section_profiles_direct() {
  create_profile "Rig Profile" "no"
}

section_profiles_fake_proxy() {
  create_profile "Rig Proxy" "yes"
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

  set_field_after_label "Android quantity" "3" || return 1
  set_field_after_label "iOS quantity" "1" || return 1

  scroll_until_text "Generate User-Agents" || return 1
  screenshot "ua-generator-before-generate" || return 1
  tap_text "Generate User-Agents" || return 1

  wait_for_text "Copy all User-Agents" 30 || return 1
  screenshot "ua-generator-results-top" || return 1
  scroll_until_text "View all records" 8 || return 1
  screenshot "ua-generator-results-actions" || return 1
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

  if "$@" && assert_process_alive; then
    SECTION_PASSES=$((SECTION_PASSES + 1))
    echo "| $name | PASS |" >> "$SUMMARY_MD"
    log "=== SECTION PASS: $name ==="
    return 0
  fi

  SECTION_FAILURES=$((SECTION_FAILURES + 1))
  echo "| $name | FAIL |" >> "$SUMMARY_MD"
  log "=== SECTION FAIL: $name (capturing diagnostics and continuing) ==="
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
    echo "Sections failed: $SECTION_FAILURES"
    echo "Screenshots captured: $SHOT_NUMBER"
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
  run_section "profiles-create-direct" section_profiles_direct
  run_section "profiles-create-fake-proxy" section_profiles_fake_proxy
  run_section "bulk-wizard" section_bulk_wizard
  run_section "ua-generator" section_ua_generator
  run_section "settings" section_settings
  run_section "controls" section_controls

  capture_logcat "final"
  finish_summary

  log "Journey complete: $SECTION_PASSES passed, $SECTION_FAILURES failed, $SHOT_NUMBER screenshots"
  if (( SECTION_FAILURES > 0 )); then
    return 1
  fi
  return 0
}

main "$@"
