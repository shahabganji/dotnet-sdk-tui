#!/usr/bin/env bash
# Usage: build-deb.sh <version> <amd64|arm64> <linux-release.tar.gz> <output-dir>
set -euo pipefail

version="${1:?usage}"; arch="${2:?usage}"; tarball="${3:?usage}"; outdir="${4:?usage}"
version="${version#v}"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "expected stable X.Y.Z version" >&2; exit 1; }
case "$arch" in amd64|arm64) ;; *) echo "arch must be amd64 or arm64" >&2; exit 1 ;; esac
[ -f "$tarball" ] || { echo "tarball not found: $tarball" >&2; exit 1; }

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
root="$work/pkg"
mkdir -p "$root/DEBIAN" "$root/usr/bin" "$root/usr/share/doc/dsm" "$work/x"

tar -xzf "$tarball" -C "$work/x" dotnet-sdk-tui
install -m 0755 "$work/x/dotnet-sdk-tui" "$root/usr/bin/dsm"
install -m 0644 "$here/../../LICENSE" "$root/usr/share/doc/dsm/copyright"

installed_kb="$(du -sk "$root/usr" | cut -f1)"
cat > "$root/DEBIAN/control" <<EOF
Package: dsm
Version: ${version}
Architecture: ${arch}
Maintainer: Shahab Ganji <shahabganji@users.noreply.github.com>
Installed-Size: ${installed_kb}
Depends: libc6 (>= 2.27), curl, ca-certificates
Recommends: libssl3 | libssl3t64 | libssl1.1
Section: devel
Priority: optional
Homepage: https://sdk-manager.net
Description: terminal UI for managing .NET SDKs and runtimes
 .NET SDK Manager (dsm) is a keyboard-driven terminal UI that wraps the
 official dotnetup CLI to install, update and remove .NET SDKs and runtimes.
EOF

mkdir -p "$outdir"
dpkg-deb --build --root-owner-group "$root" "$outdir/dsm_${version}_${arch}.deb"
