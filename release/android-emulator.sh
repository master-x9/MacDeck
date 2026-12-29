#!/usr/bin/env bash
# Isolated, disposable emulator runner. Keep the SDK's existing virtual devices intact.
set -euo pipefail
: "${RUNNER_TEMP:?Use a disposable CI runner}"
export PATH="$ANDROID_HOME/cmdline-tools/latest/bin:$ANDROID_HOME/platform-tools:$PATH"
if [[ -n "${GITHUB_PATH:-}" ]]; then echo "$ANDROID_HOME/platform-tools" >> "$GITHUB_PATH"; fi
api="${1:-35}"
[[ "$api" =~ ^[0-9]+(\.[0-9]+)?$ ]]
image="system-images;android-$api;google_apis;x86_64"
sdkmanager 'platform-tools' 'emulator' 'build-tools;37.0.0' "$image"
if [[ ! -w /dev/kvm ]]; then sudo setfacl -m "u:$(id -u):rw" /dev/kvm; fi
export ANDROID_AVD_HOME
ANDROID_AVD_HOME="$(mktemp -d "$RUNNER_TEMP/macdeck-avd.XXXXXXXX")"
avdmanager create avd -n macdeck-check -k "$image" <<<no
printf 'disk.dataPartition.size=3072M\nhw.keyboard=yes\n' >> "$ANDROID_AVD_HOME/macdeck-check.avd/config.ini"
"$ANDROID_HOME/emulator/emulator" -avd macdeck-check -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader >"$RUNNER_TEMP/emulator.log" 2>&1 &
pid=$!
trap 'tail -60 "$RUNNER_TEMP/emulator.log"' ERR
booted=""
for attempt in {1..100}; do
    kill -0 "$pid"
    booted=$(timeout 5 adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r' || true)
    [[ "$booted" == 1 ]] && break
    sleep 3
done
[[ "$booted" == 1 ]]
api="${api%%.*}"
[[ "$(adb shell getprop ro.build.version.sdk | tr -d '\r')" == "$api" ]]
if (( api >= 29 )); then
    # Discovery skips cellular networks. Wait for the emulator's local broadcast route.
    adb -e shell svc wifi enable
    adb -e shell svc data disable
    for attempt in {1..30}; do
        if adb -e shell ip -4 route get 255.255.255.255 2>/dev/null | grep -Eq 'dev (wlan|eth)[0-9]+'; then
            echo "Emulator LAN ready for discovery"
            break
        fi
        if (( attempt == 30 )); then
            echo "Emulator has no Wi-Fi or Ethernet broadcast route" >&2
            exit 1
        fi
        sleep 1
    done
fi
# System services can still be starting when sys.boot_completed first changes.
for attempt in {1..20}; do
    if adb shell input keyevent KEYCODE_WAKEUP; then break; fi
    if (( attempt == 20 )); then exit 1; fi
    sleep 1
done
if [[ "$api" -ge 26 ]]; then adb shell wm dismiss-keyguard; else adb shell input keyevent 82; fi
adb shell settings put system screen_off_timeout 1800000
adb shell settings put secure show_ime_with_hard_keyboard 0
# Dismiss the one-time full-screen tutorial on the disposable device.
adb shell settings put secure immersive_mode_confirmations confirmed
for field in window_animation_scale transition_animation_scale animator_duration_scale; do
    adb shell settings put global "$field" 0
done
