#!/usr/bin/env bash
# Exercises GitHub collection failure cases without network access; uses a temporary test signing key.
set -euo pipefail

version="${1:?usage: apt-downloads.sh <version> <deb-dir>}"
debs="$(cd "${2:?deb-dir}" && pwd)"
root="$(cd "$(dirname "$0")/../.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/gh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
case "$1 $2" in
  "release list")
    [ "$MOCK_MODE" != list-failure ] || exit 1
    printf 'v0.0.0\n'
    ;;
  "release view")
    [ "$MOCK_MODE" != view-failure ] || exit 1
    if [ "$3" = "$CURRENT_TAG" ] && [ "$MOCK_MODE" != current-missing ]; then
      echo "dsm_${CURRENT_TAG#v}_amd64.deb"
      if [ "$MOCK_MODE" != partial ]; then echo "dsm_${CURRENT_TAG#v}_arm64.deb"; fi
    fi
    ;;
  "release download")
    [ "$MOCK_MODE" != download-failure ] || exit 1
    while [ "$1" != -D ]; do shift; done
    cp "$MOCK_DEBS"/dsm_*.deb "$2/"
    ;;
  *) echo "unexpected mock gh call: $*" >&2; exit 1 ;;
esac
MOCK
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" MOCK_DEBS="$debs" CURRENT_TAG="v${version#v}"
# Prevent the caller's local mode from bypassing the download path.
unset DEB_DIR
for mode in list-failure view-failure download-failure current-missing partial; do
  if MOCK_MODE="$mode" bash "$root/packaging/apt/build-apt-repo.sh" "$work/$mode"; then
    echo "builder incorrectly accepted $mode" >&2; exit 1
  fi
done
MOCK_MODE=success bash "$root/packaging/apt/build-apt-repo.sh" "$work/success"
for arch in amd64 arm64; do
  test -f "$work/success/pool/main/d/dsm/dsm_${version#v}_${arch}.deb"
done
echo "APT release collection failure cases OK"
