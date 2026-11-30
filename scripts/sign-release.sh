#!/bin/bash
# Sign a published release's download, so the app's updater accepts it, and upload the signature.
#   scripts/sign-release.sh 0.7.0        (key: $NEATLY_UPDATE_KEY, default ~/src/neatly-work/signing/update-ed25519.key)
# Run after the release workflow has uploaded neatly-macos-arm64.tar.gz and its .sha256.
set -euo pipefail
v=${1:?version, e.g. 0.7.0}
key=${NEATLY_UPDATE_KEY:-$HOME/src/neatly-work/signing/update-ed25519.key}
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
cd "$work"
gh release download "v$v" --repo alpozaydin/neatly --pattern 'neatly-macos-arm64.tar.gz' --pattern 'neatly-macos-arm64.tar.gz.sha256'
shasum -a 256 -c neatly-macos-arm64.tar.gz.sha256      # the file is the one the workflow built
swift "$root/scripts/sign-update.swift" sign "$key" "$v" neatly-macos-arm64.tar.gz > neatly-macos-arm64.tar.gz.sig
gh release upload "v$v" neatly-macos-arm64.tar.gz.sig --repo alpozaydin/neatly --clobber
echo "signed v$v: $(cat neatly-macos-arm64.tar.gz.sig)"
