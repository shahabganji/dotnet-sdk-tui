#!/usr/bin/env bash
# Install the current build, not a previously published version. Run only on a disposable CI runner.
set -euo pipefail
export HOMEBREW_NO_INSTALL_CLEANUP=1

version="${1:?usage: homebrew.sh <version> <archive-dir>}"
archives="$(cd "${2:?archive-dir}" && pwd)"
root="$(cd "$(dirname "$0")/../.." && pwd)"
tap=local/dsmtest
if brew list --formula dsm >/dev/null 2>&1 || brew tap | grep -qx "$tap"; then
  echo "dsm or $tap already exists; refusing to modify it" >&2; exit 1
fi
work="$(mktemp -d)"
cleanup() {
  brew uninstall "$tap/dsm" >/dev/null 2>&1 || true
  brew untap "$tap" >/dev/null 2>&1 || true
  rm -rf "$work"
}
trap cleanup EXIT

bash "$root/packaging/homebrew/render-formula.sh" "$version" "$archives" > "$work/dsm.rb"
if grep -n '@[A-Z_0-9]*@' "$work/dsm.rb"; then echo "unrendered placeholders" >&2; exit 1; fi
ruby -c "$work/dsm.rb"
# Use this run's archives; production formulas retain the immutable GitHub release URLs.
sed "s|https://github.com/shahabganji/dotnet-sdk-tui/releases/download/v${version#v}/|file://$archives/|g" "$work/dsm.rb" > "$work/local.rb"
brew tap-new --no-git "$tap"
cp "$work/local.rb" "$(brew --repository "$tap")/Formula/dsm.rb"
HOMEBREW_NO_AUTO_UPDATE=1 brew install "$tap/dsm"
binary="$(brew --prefix "$tap/dsm")/bin/dsm"
test "$("$binary" --version)" = "dsm ${version#v}"
if [ "${CHECK_CHANNEL:-true}" = true ]; then
  test "$("$(brew --prefix)/bin/dsm" --install-channel)" = homebrew
fi
brew test "$tap/dsm"
echo "Homebrew package OK"
