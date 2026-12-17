#!/bin/sh
# Installs or updates AI Industry from the latest GitHub release.
#   curl -fsSL https://raw.githubusercontent.com/blackfenzer/ai-industry/main/scripts/install.sh | sh
set -eu
repo=blackfenzer/ai-industry
[ "$(uname -m)" = arm64 ] || { echo "AI Industry needs an Apple Silicon Mac." >&2; exit 1; }

tag=$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$repo/releases/latest")
tag=${tag##*/}
case $tag in v*) ;; *) echo "No published release yet." >&2; exit 1 ;; esac
v=${tag#v}
base="https://github.com/$repo/releases/download/$tag/AI-Industry-$v"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL -o "$tmp/app.zip" "$base-macos-arm64.zip"
curl -fsSL -o "$tmp/sums.txt" "$base-checksums.txt"
curl -fsSL -o "$tmp/sums.sig" "$base-checksums.txt.sig"
[ "$(head -1 "$tmp/sums.txt")" = "AI Industry $v" ] || { echo "Checksum list is for another version; not installing." >&2; exit 1; }

# Same Ed25519 key as Update.publicKey. macOS's LibreSSL can't verify Ed25519, so use OpenSSL 3+ when present.
pub=51ef2aa6f90ee4e3b86ce39fbaf162b1400b14ce9c2c19897114ddbd99af11c8
for ossl in openssl "$(brew --prefix openssl@3 2>/dev/null)/bin/openssl"; do
  "$ossl" version 2>/dev/null | grep -q '^OpenSSL [3-9]' && break
  ossl=
done
if [ -n "$ossl" ]; then
  echo "302a300506032b6570032100$pub" | xxd -r -p > "$tmp/pub.der"
  "$ossl" pkeyutl -verify -pubin -keyform DER -inkey "$tmp/pub.der" -rawin -in "$tmp/sums.txt" -sigfile "$tmp/sums.sig" >/dev/null ||
    { echo "Release signature is invalid; not installing." >&2; exit 1; }
  echo "Release signature verified."
else
  echo "Note: no OpenSSL 3 found, so the signature wasn't checked (TLS + checksum only). The in-app updater always checks it." >&2
fi

want=$(awk -v f="AI-Industry-$v-macos-arm64.zip" '$2 == f { print $1 }' "$tmp/sums.txt")
have=$(shasum -a 256 "$tmp/app.zip" | cut -d' ' -f1)
[ -n "$want" ] && [ "$want" = "$have" ] || { echo "Checksum mismatch; not installing." >&2; exit 1; }

ditto -x -k "$tmp/app.zip" "$tmp"
dest=/Applications
[ -w "$dest" ] || dest="$HOME/Applications"
mkdir -p "$dest"
osascript -e 'quit app "AI Industry"' 2>/dev/null || true
rm -rf "$dest/AI Industry.app"
mv "$tmp/AI Industry.app" "$dest/"
echo "Installed AI Industry $v to $dest"
open "$dest/AI Industry.app"
