#!/bin/bash
# Builds MouseHop.app for this Mac's chip (Apple Silicon or Intel).
# Needs Xcode or the Command Line Tools:  xcode-select --install
# For a universal build (arm64 + x86_64) run:  bash build.sh --universal
# (requires full Xcode; the Command Line Tools alone lack some x86_64 Swift libraries)
set -euo pipefail
cd "$(dirname "$0")"

APP="MouseHop.app"
ARCH="$(uname -m)"          # arm64 or x86_64
MIN_OS="12"

rm -rf build "$APP"
mkdir -p build "$APP/Contents/MacOS"

if [[ "${1:-}" == "--universal" ]]; then
    swiftc -O -target "arm64-apple-macos$MIN_OS"  -o build/MouseHop-arm64  main.swift
    swiftc -O -target "x86_64-apple-macos$MIN_OS" -o build/MouseHop-x86_64 main.swift
    lipo -create build/MouseHop-arm64 build/MouseHop-x86_64 -output "$APP/Contents/MacOS/MouseHop"
else
    swiftc -O -target "$ARCH-apple-macos$MIN_OS" -o "$APP/Contents/MacOS/MouseHop" main.swift
fi

cp Info.plist "$APP/Contents/Info.plist"
rm -rf build

# Sign with a self-signed certificate that stays the same from build to build, so macOS keeps
# MouseHop's Accessibility access after a rebuild. (An ad-hoc signature changes every build.)
# The certificate lives in its own keychain, made on the first build, so the login keychain
# isn't touched. Delete that keychain file to start over with a new certificate.
SIGN_ID="MouseHop Local Signing"
KEYCHAIN="$HOME/Library/Keychains/MouseHop-signing.keychain-db"
KEYCHAIN_PASS="mousehop"   # guards only this local signing key

make_signing_keychain() {
    local tmp
    tmp="$(mktemp -d)"
    printf '%s\n' \
        '[req]' 'distinguished_name = dn' 'x509_extensions = ext' 'prompt = no' \
        '[dn]' "CN = $SIGN_ID" \
        '[ext]' 'basicConstraints = critical,CA:false' 'keyUsage = critical,digitalSignature' \
        'extendedKeyUsage = critical,codeSigning' > "$tmp/cert.cfg"
    openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$tmp/cert.cfg" \
        -keyout "$tmp/key.pem" -out "$tmp/cert.pem" 2>/dev/null
    openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" -name "$SIGN_ID" \
        -passout pass:"$KEYCHAIN_PASS" -out "$tmp/id.p12"
    security create-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security set-keychain-settings "$KEYCHAIN"   # don't auto-lock
    security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
    security import "$tmp/id.p12" -k "$KEYCHAIN" -P "$KEYCHAIN_PASS" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$KEYCHAIN_PASS" "$KEYCHAIN" >/dev/null
    rm -rf "$tmp"
    echo "Made signing certificate \"$SIGN_ID\" in $KEYCHAIN"
}

[[ -f "$KEYCHAIN" ]] || make_signing_keychain
security unlock-keychain -p "$KEYCHAIN_PASS" "$KEYCHAIN"
if codesign --force --keychain "$KEYCHAIN" --sign "$SIGN_ID" "$APP" 2>/dev/null; then
    echo "Signed with \"$SIGN_ID\": Accessibility access carries over between builds"
else
    codesign --force --sign - "$APP"
    echo "Warning: couldn't sign with \"$SIGN_ID\", so signed ad hoc. Re-grant Accessibility after installing."
fi

echo "Built $APP"
echo "Install:  mv $APP /Applications/ && open /Applications/$APP"
