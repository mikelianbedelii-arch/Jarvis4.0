#!/usr/bin/env bash
# Install the Swift toolchain on Linux (Ubuntu 24.04, x86_64) so the platform-independent
# core (Packages/JarvisCore) can be compiled and tested inside a cloud Claude Code session.
#
# The tarball's detached PGP signature is verified against swift.org's published keys
# and the install aborts if verification fails. Idempotent: does nothing if the pinned
# version is already installed.
#
# Usage:  scripts/bootstrap-swift-linux.sh      then:  export PATH=/opt/swift/usr/bin:$PATH
#
# NOTE: this cannot compile UIKit/SwiftUI/Speech/FoundationModels code. Those layers are
# compiled by the macOS GitHub Actions workflow (.github/workflows/ci.yml).
set -euo pipefail

SWIFT_VERSION="${SWIFT_VERSION:-6.2.4}"   # matches Xcode 26.3; code must also build on newer Xcode (26.6 on CI)
PLATFORM="ubuntu2404"
DEST="${SWIFT_DEST:-/opt/swift}"
BASE="https://download.swift.org/swift-${SWIFT_VERSION}-release/${PLATFORM}/swift-${SWIFT_VERSION}-RELEASE"
# swift.org's release signing key (Swift 6.x). Compared against the key that signed the file.
EXPECTED_FPR="52BB7E3DE28A71BE22EC05FFEF80A866B47A981F"

if [ -x "$DEST/usr/bin/swift" ] && "$DEST/usr/bin/swift" --version 2>/dev/null | grep -q "Swift version ${SWIFT_VERSION}"; then
  echo "Swift ${SWIFT_VERSION} already installed at $DEST"
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"

echo "Downloading Swift ${SWIFT_VERSION}…"
curl -fL --retry 3 -o swift.tar.gz "${BASE}-ubuntu24.04.tar.gz"
curl -fL --retry 3 -o swift.tar.gz.sig "${BASE}-ubuntu24.04.tar.gz.sig"
curl -fsSL -o all-keys.asc https://www.swift.org/keys/all-keys.asc

export GNUPGHOME="$work/gnupg"; mkdir -m 700 "$GNUPGHOME"
gpg --batch --quiet --import all-keys.asc 2>/dev/null
status="$(gpg --batch --status-fd 1 --verify swift.tar.gz.sig swift.tar.gz 2>/dev/null || true)"
echo "$status" | grep -q '^\[GNUPG:\] GOODSIG' || { echo "PGP signature verification FAILED" >&2; exit 1; }
echo "$status" | grep -q "VALIDSIG ${EXPECTED_FPR}" || { echo "Signed by an unexpected key" >&2; exit 1; }
echo "PGP signature OK (key ${EXPECTED_FPR})"

mkdir -p "$DEST"
tar xzf swift.tar.gz -C "$DEST" --strip-components=1
"$DEST/usr/bin/swift" --version
echo "Installed. Add to PATH:  export PATH=$DEST/usr/bin:\$PATH"
