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
