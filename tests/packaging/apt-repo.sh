#!/usr/bin/env bash
# Runs as root inside a disposable Debian/Ubuntu container with apt-utils, gnupg and python3.
set -euo pipefail

version="${1:?usage: apt-repo.sh <version> <deb-dir>}"
debs="$(cd "${2:?deb-dir}" && pwd)"
root="$(cd "$(dirname "$0")/../.." && pwd)"
test "$(id -u)" = 0
work="$(mktemp -d)"
server_pid=
cleanup() {
  if [ -n "$server_pid" ]; then kill "$server_pid"; wait "$server_pid" || true; fi
  rm -rf "$work"
}
trap cleanup EXIT
export GNUPGHOME="$work/gnupg"
mkdir -m 0700 "$GNUPGHOME"
gpg --batch --passphrase '' --quick-gen-key "dsm package test <test@example.invalid>" rsa2048 sign never
export APT_GPG_PRIVATE_KEY
APT_GPG_PRIVATE_KEY="$(gpg --batch --armor --export-secret-keys)"
bash "$root/tests/packaging/apt-downloads.sh" "$version" "$debs"
DEB_DIR="$debs" bash "$root/packaging/apt/build-apt-repo.sh" "$work/site/apt"
gpgv --keyring "$work/site/apt/dsm-archive-keyring.gpg" "$work/site/apt/dists/stable/InRelease"
grep -q '^Acquire-By-Hash: yes$' "$work/site/apt/dists/stable/Release"
for arch in amd64 arm64; do
  dir="$work/site/apt/dists/stable/main/binary-$arch"
  cmp "$dir/Packages.gz" "$dir/by-hash/SHA256/$(sha256sum "$dir/Packages.gz" | awk '{print $1}')"
done
if DEB_DIR="$debs" bash "$root/packaging/apt/build-apt-repo.sh" "$work/site/apt"; then
  echo "builder overwrote a nonempty directory" >&2; exit 1
fi
python3 -m http.server 8765 --bind 127.0.0.1 --directory "$work/site" > "$work/http.log" 2>&1 &
server_pid=$!
python3 - <<'PY'
import time
import urllib.request
for attempt in range(30):
    try:
        with urllib.request.urlopen("http://127.0.0.1:8765/apt/dists/stable/InRelease") as response:
            assert response.status == 200
        break
    except OSError:
        if attempt == 29:
            raise
        time.sleep(0.1)
PY
install -d -m 0755 /etc/apt/keyrings
install -m 0644 "$work/site/apt/dsm-archive-keyring.gpg" /etc/apt/keyrings/dsm-test.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/dsm-test.gpg] http://127.0.0.1:8765/apt stable main" > /etc/apt/sources.list.d/dsm-test.list
# http.server must be able to traverse the temporary directory as the apt sandbox user.
chmod 0755 "$work"
apt-get update -o APT::Update::Error-Mode=any
apt-get install -y "dsm=${version#v}"
command -v curl
test -s /etc/ssl/certs/ca-certificates.crt
test "$(dsm --version)" = "dsm ${version#v}"
if [ "${CHECK_CHANNEL:-true}" = true ]; then test "$(dsm --install-channel)" = apt; fi
apt-get remove -y dsm
if command -v dsm; then echo "dsm remains on PATH after removal" >&2; exit 1; fi
rm /etc/apt/sources.list.d/dsm-test.list /etc/apt/keyrings/dsm-test.gpg
echo "Signed APT repository OK"
