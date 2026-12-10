#!/bin/bash
# Gives this Mac its own signing identity for LookLeap.
#
# Why: macOS remembers a permission (Camera, window control) against the app's
# signing identity. An app with no certificate gets a new identity with every
# build, so macOS asks again after every update. Signing every build and every
# update with one certificate that lives only on this Mac makes macOS see the
# same app each time. The certificate is made here, never leaves this Mac and
# is good for nothing except telling macOS "this is still LookLeap".
#
#   scripts/local-signing.sh ensure       create the identity if it is missing
#   scripts/local-signing.sh sign <app>   sign an app bundle with it
#   scripts/local-signing.sh status       say whether the identity exists
#   scripts/local-signing.sh remove       delete the identity
set -euo pipefail

NAME="LookLeap Local Signing"
KEYCHAIN="$HOME/Library/Keychains/lookleap-signing.keychain-db"
SUPPORT="$HOME/Library/Application Support/LookLeap"
PASSWORD_FILE="$SUPPORT/signing.password"

have_identity() {
    [ -f "$KEYCHAIN" ] && [ -f "$PASSWORD_FILE" ] \
        && security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1
}

unlock() {
    security unlock-keychain -p "$(cat "$PASSWORD_FILE")" "$KEYCHAIN"
}

ensure() {
    if have_identity; then
        unlock
        return 0
    fi
    mkdir -p "$SUPPORT"
    local password work
    password="$(/usr/bin/openssl rand -hex 24)"
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' RETURN

    cat > "$work/request.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 \
        -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/request.cnf" >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" \
        -out "$work/identity.p12" -passout pass:lookleap -name "$NAME" >/dev/null 2>&1

    rm -f "$KEYCHAIN"
    security create-keychain -p "$password" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"
    security unlock-keychain -p "$password" "$KEYCHAIN"
    security import "$work/identity.p12" -k "$KEYCHAIN" -P lookleap -T /usr/bin/codesign >/dev/null
    # Lets codesign use the key without a dialog.
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$KEYCHAIN" >/dev/null 2>&1 || true

    # codesign looks for identities in the user's list of keychains.
    local existing=()
    while IFS= read -r line; do
        line="${line#"${line%%[![:space:]]*}"}"
        line="${line#\"}"
        line="${line%\"}"
        [ -n "$line" ] && [ "$line" != "$KEYCHAIN" ] && existing+=("$line")
    done < <(security list-keychains -d user)
    security list-keychains -d user -s "$KEYCHAIN" ${existing[@]+"${existing[@]}"}

    umask 077
    printf '%s' "$password" > "$PASSWORD_FILE"
    chmod 600 "$PASSWORD_FILE"
}

sign() {
    local app="$1"
    ensure
    codesign --force --sign "$NAME" --keychain "$KEYCHAIN" --identifier com.jatsrahul.lookleap "$app"
    codesign --verify --deep --strict "$app"
}

remove() {
    if [ -f "$KEYCHAIN" ]; then
        security delete-keychain "$KEYCHAIN" >/dev/null 2>&1 || rm -f "$KEYCHAIN"
    fi
    rm -f "$PASSWORD_FILE"
}

case "${1:-}" in
    ensure) ensure ;;
    sign) [ -n "${2:-}" ] || { echo "usage: $0 sign <app>" >&2; exit 2; }; sign "$2" ;;
    status) if have_identity; then echo "This Mac has its own LookLeap signing identity."; else echo "No LookLeap signing identity on this Mac."; fi ;;
    remove) remove ;;
    *) echo "usage: $0 ensure | sign <app> | status | remove" >&2; exit 2 ;;
esac
