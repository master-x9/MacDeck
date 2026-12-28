#!/bin/bash
# Opt this Mac into a stable signing identity without adding a system trust rule.
set -euo pipefail
umask 077
export PATH=/usr/bin:/bin
name="MacDeck Local Code Signing"
chain="$HOME/Library/Keychains/login.keychain-db"
pin="$HOME/Library/Application Support/MacDeck Signing/identity.sha1"
mkdir -p "$(dirname "$pin")"
identity=$(security find-identity -p codesigning "$chain" |
    sed -nE "s/^ +[0-9]+\) ([A-F0-9]{40}) \"$name\".*/\1/p" | sort -u)
if [[ -f "$pin" ]]; then
    [[ -n "$identity" && "$identity" == "$(cat "$pin")" ]] || {
        echo "MacDeck signing key missing or changed. Restore the original login Keychain." >&2
        exit 1
    }
elif [[ -z "$identity" ]]; then
    tmp=$(mktemp -d)
    trap 'rm -r "$tmp"' EXIT
    pass=$(openssl rand -hex 32)
    openssl req -x509 -newkey rsa:3072 -sha256 -days 3650 -subj "/CN=$name" \
        -addext 'basicConstraints=critical,CA:FALSE' -addext 'keyUsage=critical,digitalSignature' \
        -addext 'extendedKeyUsage=critical,codeSigning' -keyout "$tmp/key.pem" \
        -out "$tmp/cert.pem" -passout stdin <<<"$pass"
    openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$name" \
        -out "$tmp/key.p12" -passin fd:3 -passout stdin 3<<<"$pass" <<<"$pass"
    security import "$tmp/key.p12" -k "$chain" -f pkcs12 -P "$pass" -T /usr/bin/codesign -x
    identity=$(openssl x509 -in "$tmp/cert.pem" -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
fi
[[ "$identity" =~ ^[A-F0-9]{40}$ ]] || { echo "Expected one MacDeck identity." >&2; exit 1; }
if [[ ! -f "$pin" ]]; then printf '%s\n' "$identity" > "$pin"; fi
echo "MacDeck release packaging will use $name from your login Keychain."
