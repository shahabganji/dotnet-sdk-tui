#!/usr/bin/env bash
# Usage: build-apt-repo.sh <new-or-empty-output-dir>
# APT_GPG_PRIVATE_KEY: armored unencrypted signing key (required).
# CURRENT_TAG: mandatory release tag for downloads; GH_TOKEN authenticates gh.
# KEEP: newest stable releases to consider (default 5), always including CURRENT_TAG.
# DEB_DIR: use local .debs instead of GitHub (no CURRENT_TAG/GH_TOKEN needed).
set -euo pipefail

out="${1:?usage: build-apt-repo.sh <new-or-empty-output-dir>}"
repo="${GITHUB_REPOSITORY:-shahabganji/dotnet-sdk-tui}"
keep="${KEEP:-5}"
[[ "$keep" =~ ^[1-9][0-9]*$ ]] || { echo "KEEP must be a positive integer" >&2; exit 1; }
: "${APT_GPG_PRIVATE_KEY:?APT_GPG_PRIVATE_KEY is required}"
command -v apt-ftparchive >/dev/null || { echo "install apt-utils first" >&2; exit 1; }

# Never delete an arbitrary caller-supplied path.
mkdir -p "$out"
[ -z "$(ls -A "$out")" ] || { echo "output directory must be empty: $out" >&2; exit 1; }
out="$(cd "$out" && pwd)"
pool="$out/pool/main/d/dsm"
mkdir -p "$pool"

if [ -n "${DEB_DIR:-}" ]; then
  cp "$DEB_DIR"/dsm_*.deb "$pool/"
else
  : "${CURRENT_TAG:?CURRENT_TAG is required when downloading releases}"
  [[ "$CURRENT_TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "CURRENT_TAG must be vX.Y.Z" >&2; exit 1; }
  releases="$(gh release list -R "$repo" --exclude-drafts --exclude-pre-releases --limit "$keep" --json tagName -q '.[].tagName')"
  tags="$(printf '%s\n%s\n' "$CURRENT_TAG" "$releases" | awk 'NF && !seen[$0]++' | awk -v n="$keep" 'NR <= n')"
  while IFS= read -r tag; do
    [[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "unexpected release tag: $tag" >&2; exit 1; }
    v="${tag#v}"
    assets="$(gh release view "$tag" -R "$repo" --json assets --jq '.assets[].name')"
    has_amd64=no; has_arm64=no
    if grep -Fxq "dsm_${v}_amd64.deb" <<<"$assets"; then has_amd64=yes; fi
    if grep -Fxq "dsm_${v}_arm64.deb" <<<"$assets"; then has_arm64=yes; fi
    if [ "$has_amd64" = no ] && [ "$has_arm64" = no ] && [ "$tag" != "$CURRENT_TAG" ]; then
      echo "$tag has no debs (pre-packaging release, skipped)"; continue
    fi
    if [ "$has_amd64" = no ] || [ "$has_arm64" = no ]; then
      echo "$tag must have both amd64 and arm64 debs" >&2; exit 1
    fi
    gh release download "$tag" -R "$repo" -p "dsm_${v}_amd64.deb" -p "dsm_${v}_arm64.deb" -D "$pool"
  done <<<"$tags"
  for arch in amd64 arm64; do
    test -f "$pool/dsm_${CURRENT_TAG#v}_${arch}.deb"
  done
fi

cd "$out"
for arch in amd64 arm64; do
  dir="dists/stable/main/binary-$arch"
  mkdir -p "$dir/by-hash/SHA256" "$dir/by-hash/SHA512"
  apt-ftparchive --arch "$arch" packages pool > "$dir/Packages"
  grep -q "^Architecture: $arch$" "$dir/Packages" || { echo "no packages for $arch" >&2; exit 1; }
  gzip -9 -k -f -n "$dir/Packages"
  for f in "$dir/Packages" "$dir/Packages.gz"; do
    cp "$f" "$dir/by-hash/SHA256/$(sha256sum "$f" | awk '{print $1}')"
    cp "$f" "$dir/by-hash/SHA512/$(sha512sum "$f" | awk '{print $1}')"
  done
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
apt-ftparchive \
  -o APT::FTPArchive::Release::Acquire-By-Hash=yes \
  -o APT::FTPArchive::Release::Origin=dsm \
  -o APT::FTPArchive::Release::Label=dsm \
  -o APT::FTPArchive::Release::Suite=stable \
  -o APT::FTPArchive::Release::Codename=stable \
  -o "APT::FTPArchive::Release::Architectures=amd64 arm64" \
  -o APT::FTPArchive::Release::Components=main \
  -o "APT::FTPArchive::Release::Description=dsm (.NET SDK Manager)" \
  release dists/stable > "$work/Release"
mv "$work/Release" dists/stable/Release

export GNUPGHOME="$work/gnupg"
mkdir -m 0700 "$GNUPGHOME"
printf '%s\n' "$APT_GPG_PRIVATE_KEY" | gpg --batch --import
keyid="$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1 == "fpr" && !found {print $10; found=1}')"
[ -n "$keyid" ] || { echo "no signing key imported" >&2; exit 1; }
gpg --batch --yes --pinentry-mode loopback --local-user "$keyid" --clearsign -o dists/stable/InRelease dists/stable/Release
gpg --batch --yes --pinentry-mode loopback --local-user "$keyid" --armor --detach-sign -o dists/stable/Release.gpg dists/stable/Release
gpg --batch --export "$keyid" > dsm-archive-keyring.gpg
gpg --batch --armor --export "$keyid" > dsm-archive-keyring.asc
echo "Signed APT repository ready in $out"
