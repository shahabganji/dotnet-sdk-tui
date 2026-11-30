# Native package-manager rollout

The implementation is staged; **all three publishing jobs are off until their
`PUBLISH_*` repository variable is `true`**. Merging this code does not create a
tap, enable Pages, submit a winget package, or publish a release.

Run commands from this repository's root. Use `gh` authenticated as the repository
owner. Never print tokens or private keys in an agent transcript, commit them, or
save them in the checkout. Ask the owner before creating external resources,
submitting to another repository, merging, or pushing release tags.

## What runs where

| Files | Purpose |
|---|---|
| `homebrew/dsm.rb.template`, `homebrew/render-formula.sh` | Formula for four Unix OS/arch pairs; install command is `dsm` |
| `deb/build-deb.sh` | `dsm_X.Y.Z_{amd64,arm64}.deb`, executable `/usr/bin/dsm` |
| `apt/build-apt-repo.sh` | Signed `stable/main` repository; newest five stable releases, including the current tag |
| `winget/*.yaml` | Initial submission and local manifest tests; later releases derive from winget-pkgs |
| `.github/workflows/packages.yml` | On every PR/release: build debs, install/remove on Debian/Ubuntu, test signed APT, install/test Homebrew |
| `.github/workflows/winget-test.yml` | PR/manual manifest validation and installation on Windows x64/arm64 |
| `.github/workflows/verify-packages.yml` | Post-publish installation from the public Homebrew and APT channels |

`release.yml` calls `packages.yml` **before** creating the GitHub Release; its
two deb artifacts join the six archives in that release. Publishing to native
channels happens **after** the release, in the same workflow. A release created
with `GITHUB_TOKEN` does not trigger a separate `release:` workflow.

## 1. Owner-only setup (once)

Do not set the publishing variables until section 3.

### Homebrew tap

```bash
gh repo create shahabganji/homebrew-tap --public \
  --description "Homebrew tap for dsm (.NET SDK Manager)" --add-readme
```

Create a write-enabled SSH deploy key restricted to the tap and store its private
key as a secret. The temporary private key is removed after upload:

```bash
(
set -euo pipefail
WORK="$(mktemp -d)"
trap 'rm -f "$WORK/key" "$WORK/key.pub"; rmdir "$WORK"' EXIT
ssh-keygen -q -t ed25519 -N '' -C dsm-release -f "$WORK/key"
gh repo deploy-key add "$WORK/key.pub" -R shahabganji/homebrew-tap \
  --allow-write -t dsm-release
gh secret set HOMEBREW_TAP_DEPLOY_KEY -R shahabganji/dotnet-sdk-tui < "$WORK/key"
)
```

If secret upload fails after the deploy key is added, remove that deploy key from
the tap before retrying. GitHub removes deploy keys added by `gh` if its
authorizing token or GitHub CLI app is revoked; regenerate the key and secret
if that happens.

### APT signing key

The owner runs this entire block in their own terminal. Change the backup path
to a secure location **outside any checkout**. Keep the backup: replacing this
key forces every APT user to trust a new key.

```bash
(
set -euo pipefail
BACKUP="$HOME/secure/dsm-apt-signing-key.asc"
test ! -e "$BACKUP"
mkdir -p "$(dirname "$BACKUP")"
umask 077
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GNUPGHOME="$WORK/signing"
mkdir -m 0700 "$GNUPGHOME" "$WORK/check"
gpg --batch --passphrase '' --quick-gen-key \
  "dsm APT repository <shahabganji@users.noreply.github.com>" rsa4096 sign never
FPR="$(gpg --batch --list-secret-keys --with-colons | awk -F: '$1=="fpr" && !found {print $10; found=1}')"
gpg --batch --armor --export-secret-keys "$FPR" > "$BACKUP"
GNUPGHOME="$WORK/check" gpg --batch --import "$BACKUP"
GNUPGHOME="$WORK/check" gpg --batch --list-secret-keys "$FPR" >/dev/null
gh secret set APT_GPG_PRIVATE_KEY -R shahabganji/dotnet-sdk-tui < "$BACKUP"
printf 'Public fingerprint: %s\nBackup: %s\n' "$FPR" "$BACKUP"
)
```

Only the **public fingerprint**, never the key, should be sent to an agent.

### GitHub Pages

The APT repo lives at `https://shahabganji.github.io/dotnet-sdk-tui/apt`.
This is separate from the Azure-hosted documentation website. Enable Pages with
the GitHub Actions source:

```bash
gh api -X POST repos/shahabganji/dotnet-sdk-tui/pages -f build_type=workflow
```

If it already exists, inspect its configuration, then use `-X PUT` instead of
`-X POST` to select `build_type=workflow`. Do not replace an unrelated Pages site.

Tag deployments must be allowed in the `github-pages` environment:

```bash
gh api -X PUT repos/shahabganji/dotnet-sdk-tui/environments/github-pages \
  -F 'deployment_branch_policy[protected_branches]=false' \
  -F 'deployment_branch_policy[custom_branch_policies]=true'
gh api -X POST repos/shahabganji/dotnet-sdk-tui/environments/github-pages/deployment-branch-policies \
  -f name=main -f type=branch
gh api -X POST repos/shahabganji/dotnet-sdk-tui/environments/github-pages/deployment-branch-policies \
  -f name='v*' -f type=tag
gh api repos/shahabganji/dotnet-sdk-tui/environments/github-pages/deployment-branch-policies \
  -q '.branch_policies[] | "\(.type) \(.name)"'
```

If a policy already exists, leave it in place instead of adding a duplicate.
The output must include `branch main` and `tag v*`.

### winget

```bash
gh repo fork microsoft/winget-pkgs --clone=false
```

The owner creates a **classic** PAT with `public_repo` and `workflow` scopes
(winget-releaser does not support fine-grained PATs), then enters it interactively:

```bash
gh secret set WINGET_TOKEN -R shahabganji/dotnet-sdk-tui
```

Do not enable `PUBLISH_WINGET` until the first version is merged in winget-pkgs.

## 2. Validation before publishing

The PR's **CI Build / packages** jobs use this run's NativeAOT archives, not an
old release. They test both deb architectures, signed APT installation on amd64
and arm64, and Homebrew on macOS/Linux x64/arm64. No permanent signing key or
publishing credentials are used.

```bash
dotnet build src/DotnetSdkTui -c Release
dotnet test tests/DotnetSdkTui.Tests -c Release
actionlint .github/workflows/{build,release,packages,verify-packages,winget-test}.yml
shellcheck packaging/{homebrew,deb,apt}/*.sh tests/packaging/*.sh
```

`tests/packaging/apt-repo.sh VERSION DEB_DIR` requires root and modifies the
container's APT configuration. **Only run it in a disposable Debian/Ubuntu
container**, not on the host. It checks signatures, by-hash indexes, exact-version
installation, channel detection, removal, and refusal to overwrite existing
repository output. `tests/packaging/homebrew.sh VERSION ARCHIVE_DIR` refuses an
existing dsm keg/test tap and removes its own temporary tap on exit.

The initial winget manifests point at **v1.1.0**, whose binaries predate
`--install-channel`. PR tests validate and install them without invoking that
flag. When testing an updated manifest for a release containing the new flag,
run the manual workflow with `check_channel=true`. Never invoke the flag against
an older binary: unknown flags start the TUI.

After merging, run a release dry run (no tag or public release is created):

```bash
gh workflow run release.yml --ref main -f version=0.0.0
gh run list --workflow release.yml --event workflow_dispatch --limit 5
gh run watch RUN_ID --exit-status
```

Select the run you just dispatched; check its branch and head SHA using
`gh run view RUN_ID --json headBranch,headSha`. Build, smoke and package jobs
must pass; release, publishing and public verification jobs must be skipped.

## 3. Enable Homebrew and APT, then release

After the owner confirms setup and the dry run is green:

```bash
gh variable set PUBLISH_HOMEBREW -b true -R shahabganji/dotnet-sdk-tui
gh variable set PUBLISH_APT -b true -R shahabganji/dotnet-sdk-tui
```

Use the repository's **release skill**, including its tag approval gate.
After the tag pipeline finishes:

- The GitHub Release must have eight assets: six archives and two debs.
- `homebrew`, `apt-repo` and `verify-packages` must be green.
- Fetch `/apt/dists/stable/InRelease` from the Pages URL; it must return HTTP 200.
- Compare the exported public key fingerprint with the owner's fingerprint.

If a post-release publishing job fails, fix the error and rerun that job; do
not move/recreate the release tag. The APT builder is stateless and refuses to
silently skip network failures or a release missing one of its two debs.

## 4. First winget submission (after that release exists)

1. Create a new branch `chore/winget-vX.Y.Z` from current `origin/main`.
2. Resolve the real version and checksums from the release. Run this as one block:

   ```bash
   (
   set -euo pipefail
   V="$(gh release view -R shahabganji/dotnet-sdk-tui --json tagName -q '.tagName | ltrimstr("v")')"
   WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
   gh release download "v$V" -R shahabganji/dotnet-sdk-tui -p 'dotnet-sdk-tui-win-*.zip' -D "$WORK"
   echo "Version: $V"
   shasum -a 256 "$WORK"/dotnet-sdk-tui-win-*.zip
   gh release view "v$V" -R shahabganji/dotnet-sdk-tui --json publishedAt -q '.publishedAt[0:10]'
   )
   ```

3. Update all three `packaging/winget/*.yaml` files: `PackageVersion`, the
   download/release-note URLs, `ReleaseDate`, and both `InstallerSha256` values
   from the preceding output. Keep `PortableCommandAlias: dsm`.
4. Commit and push that branch. Run:

   ```bash
   gh workflow run winget-test.yml --ref chore/winget-vX.Y.Z -f check_channel=true
   gh run list --workflow winget-test.yml --branch chore/winget-vX.Y.Z --limit 5
   gh run view RUN_ID --json headSha,jobs
   gh run watch RUN_ID --exit-status
   ```

   Replace `X.Y.Z` and `RUN_ID` with the actual values. Verify that `headSha`
   equals `git rev-parse HEAD`, that output contains `dsm X.Y.Z`, and that **both**
   architecture jobs passed. Record that SHA. Open a PR and ask the owner to merge.
5. After approval to submit externally, run the following as **one block**.
   Replace `V` and `SHA` with the version and tested commit from step 4, not the
   latest release or a newly edited checkout. `git show` exports the tested bytes
   even if the PR was squash-merged.

   ```bash
   (
   set -euo pipefail
   V=X.Y.Z
   SHA=TESTED_COMMIT_SHA
   DSM_REPO="$(git rev-parse --show-toplevel)"
   git cat-file -e "$SHA^{commit}"
   gh repo sync shahabganji/winget-pkgs --source microsoft/winget-pkgs
   WORK="$(mktemp -d)"
   trap 'rm -rf "$WORK"' EXIT
   git clone --filter=blob:none --no-checkout --depth 1 \
     https://github.com/shahabganji/winget-pkgs "$WORK/fork"
   cd "$WORK/fork"
   git sparse-checkout set --no-cone "/manifests/s/ShahabGanji/"
   git checkout
   git switch -c "ShahabGanji.DotnetSdkManager-$V"
   DEST="manifests/s/ShahabGanji/DotnetSdkManager/$V"
   mkdir -p "$DEST"
   for F in ShahabGanji.DotnetSdkManager.yaml ShahabGanji.DotnetSdkManager.installer.yaml ShahabGanji.DotnetSdkManager.locale.en-US.yaml; do
     git -C "$DSM_REPO" show "$SHA:packaging/winget/$F" > "$DEST/$F"
   done
   git add "$DEST"
   test "$(git diff --cached --name-only | wc -l | tr -d ' ')" = 3
   git commit -m "New package: ShahabGanji.DotnetSdkManager version $V" \
     -m "Co-authored-by: Copilot <223556219+Copilot@users.noreply.github.com>"
   if ! git push -u origin HEAD; then
     git fetch --unshallow --filter=blob:none origin master
     git push -u origin HEAD
   fi
   gh pr create -R microsoft/winget-pkgs \
     --head "shahabganji:ShahabGanji.DotnetSdkManager-$V" \
     --title "New package: ShahabGanji.DotnetSdkManager version $V" \
     --body "Portable .NET SDK Manager (dsm); validated and installed on Windows x64 and arm64 in CI. Command alias: dsm."
   )
   ```

   Never claim an architecture was tested if its job failed. The block retries
   a rejected shallow push after fetching the fork's full history.
6. The owner signs the Microsoft CLA if requested; answer review comments and
   wait for merge. Confirm
   `winget search --id ShahabGanji.DotnetSdkManager --exact` finds the package.
7. Inspect the merged installer manifest: both architectures and
   `PortableCommandAlias: dsm` must remain. Then enable:

   ```bash
   gh variable set PUBLISH_WINGET -b true -R shahabganji/dotnet-sdk-tui
   ```

   On the first automated PR, verify alias, architectures and new archive
   SHA256 values survived komac regeneration. If not, disable the variable and
   fix the PR before merge. The pinned action SHA in `release.yml` is intentional;
   review updates before changing it.

## 5. Publish user-facing instructions only as each channel goes live

Replace the rollout notices in `README.md` and `docs/docs.html` per live channel.
Load the docs skill before editing the site. Lead with:
**No .NET runtime is required. Install with one channel and use that channel's
update command, or Ctrl+U in dsm.** Keep script instructions last as fallback.

Homebrew (macOS and Linux):

```bash
brew install shahabganji/tap/dsm
brew upgrade shahabganji/tap/dsm
brew uninstall shahabganji/tap/dsm
```

winget (Windows):

```powershell
winget install --id ShahabGanji.DotnetSdkManager --exact
winget upgrade --id ShahabGanji.DotnetSdkManager --exact
winget uninstall --id ShahabGanji.DotnetSdkManager --exact
```

APT (Debian and Ubuntu):

```bash
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://shahabganji.github.io/dotnet-sdk-tui/apt/dsm-archive-keyring.gpg \
  | sudo tee /etc/apt/keyrings/dsm-archive-keyring.gpg > /dev/null
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/dsm-archive-keyring.gpg] https://shahabganji.github.io/dotnet-sdk-tui/apt stable main" \
  | sudo tee /etc/apt/sources.list.d/dsm.list > /dev/null
sudo apt update && sudo apt install dsm
# Later:
sudo apt update && sudo apt install --only-upgrade dsm
sudo apt remove dsm
```

The APT bootstrap downloads a public key, **not an executable install script**.
Users can compare its fingerprint with the public fingerprint supplied by the
owner. Optionally remove `/etc/apt/sources.list.d/dsm.list` and
`/etc/apt/keyrings/dsm-archive-keyring.gpg` after uninstalling.

Use the existing site's `code-frame terminal` markup inside each OS tab for
live native commands, above the script fallback. Keep only one install channel
on PATH: uninstall a script installation before switching to a package manager.

## Update behavior and limitations

- `dsm --install-channel` prints `homebrew`, `winget`, `apt` or `script`.
  Detection follows symlinks to Homebrew's Cellar, winget's default portable
  package root, or dpkg's `/usr/bin/dsm` and ownership marker.
- Homebrew updates run `brew update && brew upgrade shahabganji/tap/dsm`, with
  `HOMEBREW_NO_ASK=1`. APT updates run as root or use sudo and never install after
  a failed index refresh.
- Windows launches a unique detached command script which waits for dsm to exit.
  The parent reports **launched**, not **complete**; failure remains visible in
  the updater window. Other update commands return their real exit code.
- Nondefault winget `--location`/portable roots are not detected and fall back to
  the script updater; use `winget upgrade` directly for those installs.
- The GitHub update banner can precede a winget-pkgs merge. If winget says no
  upgrade is available, wait for that PR to merge.
- The stateless APT deploy publishes current by-hash indexes, not hashes from
  previous deploys. A client using a cached Release may need to rerun `apt update`.
  Public CI retries CDN propagation for up to twelve minutes.
- Windows code signing is unchanged. RPM/dnf and homebrew-core are out of scope.

To pause a channel, set its `PUBLISH_*` variable to `false`; existing packages
remain available. Renew tokens before expiry. Do not rotate the APT key without
an explicit user migration plan.
