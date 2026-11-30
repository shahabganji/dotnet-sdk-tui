#!/usr/bin/env bash
# Usage: render-formula.sh <version> <directory containing all four Unix release archives>
set -euo pipefail

version="${1:?usage: render-formula.sh <version> <archive-dir>}"
dir="${2:?usage: render-formula.sh <version> <archive-dir>}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "expected stable X.Y.Z version" >&2; exit 1; }
here="$(cd "$(dirname "$0")" && pwd)"

sha() {
  local file="$dir/dotnet-sdk-tui-$1.tar.gz"
  [ -f "$file" ] || { echo "missing $file" >&2; exit 1; }
  if command -v sha256sum >/dev/null; then
    sha256sum "$file" | awk '{print $1}'
  else
    shasum -a 256 "$file" | awk '{print $1}'
  fi
}

osx_arm64="$(sha osx-arm64)"; osx_x64="$(sha osx-x64)"
linux_arm64="$(sha linux-arm64)"; linux_x64="$(sha linux-x64)"

sed -e "s/@VERSION@/${version}/g" \
    -e "s/@SHA_OSX_ARM64@/${osx_arm64}/" \
    -e "s/@SHA_OSX_X64@/${osx_x64}/" \
    -e "s/@SHA_LINUX_ARM64@/${linux_arm64}/" \
    -e "s/@SHA_LINUX_X64@/${linux_x64}/" \
    "$here/dsm.rb.template"
