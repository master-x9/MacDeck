#!/bin/zsh
# Build the same sources as the desktop target, with an isolated home for fixtures.
set -eu
cd "${0:A:h:h}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/MacDeckTests.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
cp macDeckk/DeckCatalog.json "$scratch/"
sources=(macDeckk/*.swift)
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -module-name MacDeckTests \
    -F "$PWD/Vendor/Sparkle" -Xlinker -rpath -Xlinker "$PWD/Vendor/Sparkle" \
    "${sources[@]:#macDeckk/MacDeckApp.swift}" tests/MacDeckChecks.swift -o "$scratch/check"
export CFFIXED_USER_HOME="$scratch" HOME="$scratch"
"$scratch/check" "$@"
if [[ " $* " == *" --transport "* ]]; then
    PYTHONPATH="$PWD/windows:$PWD/windows/tests" "${PYTHON:-python3}" -B tests/mac-loopback.py "$scratch"
fi
if [[ " $* " == *" --editor "* ]]; then
    "${PYTHON:-python3}" -B tests/check-editor.py "$scratch/check"
fi
