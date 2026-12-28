#!/usr/bin/env bash
# Verify the APK that will be installed, including the upgrade path when supplied.
set -euo pipefail
export PATH="$ANDROID_HOME/build-tools/37.0.0:$ANDROID_HOME/platform-tools:$PATH"
apk="${1:?Supply a signed MacDeck APK}"
previous="${2:-}"
metadata() {
    local line
    line="$(aapt dump badging "$1" | grep '^package: ')" || return 1
    [[ "$line" =~ ^package:\ name=\'(com\.example\.macdeck(\.preview)?)\'\ versionCode=\'([0-9]+)\' ]] || return 1
    printf '%s %s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}"
}
signer() {
    apksigner verify --print-certs "$1" | awk '/certificate SHA-256 digest:/ {print $NF}'
}
info="$(metadata "$apk")"
read -r package code <<<"$info"
digest="$(signer "$apk")"
[[ "$digest" =~ ^[a-fA-F0-9]{64}$ ]]
zipalign -c -P 16 4 "$apk"
if [[ -n "$previous" ]]; then
    prior_info="$(metadata "$previous")"
    read -r old_package old_code <<<"$prior_info"
    [[ "$old_package" == "$package" && "$old_code" -lt "$code" && "$(signer "$previous")" == "$digest" ]] || {
        echo "Expected the same application ID and signer plus an increased versionCode." >&2
        exit 1
    }
fi
echo "Verified $package (versionCode $code)"
if [[ "${VERIFY_ONLY:-}" == 1 ]]; then exit 0; fi
if [[ -n "$previous" ]]; then
    adb install "$previous"
    adb shell am start -W -n "$package/com.example.macdeck.MainActivity" | grep 'Status: ok'
    adb shell am force-stop "$package"
fi
adb install -r "$apk"
adb shell am start -W -n "$package/com.example.macdeck.MainActivity" | grep 'Status: ok'
sleep 3
adb shell pidof "$package"
adb shell am force-stop "$package"
