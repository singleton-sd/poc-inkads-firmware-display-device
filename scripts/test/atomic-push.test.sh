#!/usr/bin/env bash
# The release job must update main and the tag in one atomic push, and Git
# must leave the remote unchanged when the tag update is rejected.
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$TEST_DIR/../.." && pwd)"
RELEASE="$ROOT/.github/workflows/release.yml"
FIRMWARE="$ROOT/.github/workflows/firmware-release.yml"

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="$3"
  if [[ "$expected" != "$actual" ]]; then
    echo "assert_eq failed: $label" >&2
    echo "  expected: $expected" >&2
    echo "  actual:   $actual" >&2
    exit 1
  fi
}

assert_contains() {
  local haystack="$1"
  local needle="$2"
  local label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "assert_contains failed: $label" >&2
    echo "  missing: $needle" >&2
    exit 1
  fi
}

assert_order() {
  local file="$1"
  local first="$2"
  local second="$3"
  local label="$4"
  local a b
  a="$(grep -n -F "$first" "$file" | head -1 | cut -d: -f1)"
  b="$(grep -n -F "$second" "$file" | head -1 | cut -d: -f1)"
  if [[ -z "$a" || -z "$b" || "$a" -ge "$b" ]]; then
    echo "assert_order failed: $label" >&2
    echo "  first ($first): ${a:-missing}" >&2
    echo "  second ($second): ${b:-missing}" >&2
    exit 1
  fi
}

assert_checkout_has_no_token() {
  local file="$1"
  local label="$2"
  local block=""
  local in_checkout=0
  while IFS= read -r line; do
    if [[ "$line" == *'uses: actions/checkout@'* ]]; then
      in_checkout=1
      block="$line"$'\n'
      continue
    fi
    if [[ "$in_checkout" -eq 1 ]]; then
      if [[ "$line" =~ ^[[:space:]]+-[[:space:]] ]]; then
        in_checkout=0
        if [[ "$block" == *'token:'* ]]; then
          echo "assert failed: $label" >&2
          exit 1
        fi
      else
        block+="$line"$'\n'
      fi
    fi
  done <"$file"
  if [[ "$in_checkout" -eq 1 && "$block" == *'token:'* ]]; then
    echo "assert failed: $label" >&2
    exit 1
  fi
}

# A job with id-token: write may hold the App key: it must run no repo code
# (singleton-sd/.github#118). Checked per job block of each workflow.
assert_id_token_jobs_run_no_repo_code() {
  local file="$1"
  local bad
  bad="$(awk '
    /^jobs:/ { injobs = 1; next }
    injobs && /^  [A-Za-z0-9_-]+:$/ { if (idt && code) print job; job = $1; idt = 0; code = 0; next }
    /^[^ ]/ { if (idt && code) print job; injobs = 0; job = ""; idt = 0; code = 0; next }
    job != "" && /id-token: write/ { idt = 1 }
    job != "" && /(bash|sh|source) \.?\/?scripts\/|node |pnpm|npm |npx |\.\/scripts\/|- uses: \.\/|make |docker run/ { code = 1 }
    END { if (idt && code) print job }
  ' "$file")"
  if [[ -n "$bad" ]]; then
    echo "assert failed: $(basename "$file") job(s) with id-token: write run repo code: $bad" >&2
    exit 1
  fi
}

release_yml="$(cat "$RELEASE")"
firmware_yml="$(cat "$FIRMWARE")"
assert_contains "$release_yml" \
  'push --no-verify --atomic origin "${RELEASE_SHA}:refs/heads/main" "refs/tags/${NEXT_TAG}"' \
  'release.yml pushes main and the tag atomically without hooks'
assert_contains "$release_yml" 'git commit --no-verify' \
  'release.yml commits the version bump without hooks'
assert_contains "$release_yml" \
  'http.https://github.com/.extraheader=AUTHORIZATION: basic ${BASIC}' \
  'release.yml authenticates the git push with Basic extraheader'
assert_contains "$release_yml" '::add-mask::${BASIC}' \
  'release.yml masks the encoded Basic credential'
assert_contains "$release_yml" 'x-access-token:${RELEASE_TOKEN}' \
  'release.yml encodes x-access-token plus the App token as Basic'
if [[ "$release_yml" == *'AUTHORIZATION: bearer'* ]]; then
  echo 'assert failed: release.yml must not use Bearer for git HTTPS' >&2
  exit 1
fi
if [[ "$release_yml" == *'https://x-access-token:'* ]]; then
  echo 'assert failed: release.yml must not put the App token in the origin URL' >&2
  exit 1
fi
for file in "$RELEASE" "$FIRMWARE"; do
  yml="$(cat "$file")"
  name="$(basename "$file")"
  assert_contains "$yml" 'uses: singleton-sd/.github/actions/release-app-token@v1' \
    "$name mints the App token with the shared release-app-token action"
  if [[ "$yml" == *'actions/create-github-app-token'* ]]; then
    echo "assert failed: $name must not mint the App token with create-github-app-token" >&2
    exit 1
  fi
  assert_contains "$yml" 'repositories: ${{ github.event.repository.name }}' \
    "$name scopes the App token to this repository"
  assert_id_token_jobs_run_no_repo_code "$file"
done
assert_contains "$release_yml" 'persist-credentials: false' \
  'release.yml checkout does not persist credentials'
if [[ "$release_yml" == *'persist-credentials: true'* ]]; then
  echo 'assert failed: release.yml must not persist checkout credentials' >&2
  exit 1
fi
assert_checkout_has_no_token "$RELEASE" \
  'release.yml checkout must not receive the App token'
assert_order "$RELEASE" 'Validate version consistency' 'Verify the release bundle' \
  'release.yml plans, runs git-cliff and validates before the push job'
assert_order "$RELEASE" 'Verify the release bundle' 'actions/release-app-token@v1' \
  'release.yml mints the App token only after the bundle is verified'
assert_order "$RELEASE" 'actions/release-app-token@v1' 'Push the release commit and tag to main' \
  'release.yml mints the App token immediately before push'
assert_contains "$release_yml" \
  'orhunp/git-cliff:2.13.1@sha256:d49216b61658fc1b10bab6c5f82dfca03b8e37278618fdc3db235d95cf3c33f5' \
  'release.yml pins git-cliff by digest'
assert_checkout_has_no_token "$FIRMWARE" \
  'firmware-release.yml checkouts must not receive the App token'
assert_order "$FIRMWARE" 'Compile release firmware' 'Verify release assets' \
  'firmware-release.yml compiles in the build job before publish'
assert_order "$FIRMWARE" 'Verify release assets' 'actions/release-app-token@v1' \
  'firmware-release.yml mints the App token only after the assets are checked'
assert_order "$FIRMWARE" 'actions/release-app-token@v1' 'Publish GitHub release' \
  'firmware-release.yml mints the App token immediately before publish'
publish_tag_count="$(grep -c 'RELEASE_TAG: ${{ inputs.tag || github.ref_name }}' "$FIRMWARE" || true)"
assert_eq "3" "$publish_tag_count" \
  'firmware-release.yml build and publish take the tag from the inputs, not from the build job'
assert_contains "$firmware_yml" '[[ "${BUILT_TAG}" == "${RELEASE_TAG}" ]]' \
  'firmware-release.yml publish refuses assets built for another tag'
assert_contains "$firmware_yml" 'Overlay current release scripts' \
  'firmware-release.yml overlays scripts from the workflow revision'
assert_contains "$firmware_yml" 'mkdir -p scripts' \
  'overlay creates scripts/ when a historical tag lacks it'
persist_count="$(grep -c 'persist-credentials: false' "$FIRMWARE" || true)"
assert_eq "2" "$persist_count" \
  'both firmware-release checkouts drop persisted credentials'
assert_contains "$firmware_yml" 'inject_firmware_version.sh missing after overlay' \
  'firmware-release.yml fails closed if overlay did not restore inject'
assert_contains "$(cat "$ROOT/scripts/publish-github-release.sh")" \
  "die 'GH_TOKEN is required'" \
  'publish-github-release.sh accepts GH_TOKEN only'

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT
REMOTE="$WORKDIR/remote.git"
LOCAL="$WORKDIR/local"

git -c init.defaultBranch=main init --bare "$REMOTE" >/dev/null
git init -b main "$LOCAL" >/dev/null
git -C "$LOCAL" config user.email "test@example.com"
git -C "$LOCAL" config user.name "test"
git -C "$LOCAL" remote add origin "$REMOTE"
echo base >"$LOCAL/note.txt"
git -C "$LOCAL" add note.txt
git -C "$LOCAL" commit -m "chore: base [SSD-1]" >/dev/null
git -C "$LOCAL" push -u origin HEAD:main >/dev/null
MAIN="$(git -C "$REMOTE" rev-parse refs/heads/main)"

echo bump >>"$LOCAL/note.txt"
git -C "$LOCAL" add note.txt
git -C "$LOCAL" commit -m "chore: bump [SSD-1]" >/dev/null
git -C "$LOCAL" tag -a v0.0.1 -m "v0.0.1"

# update (not pre-receive) rejects only tags, so a non-atomic push can
# still advance main. That control would pass if --atomic were omitted.
cat >"$REMOTE/hooks/update" <<'HOOK'
#!/bin/sh
ref="$1"
case "$ref" in
  refs/tags/*)
    echo "rejecting tag $ref" >&2
    exit 1
    ;;
esac
exit 0
HOOK
chmod +x "$REMOTE/hooks/update"

BUMP="$(git -C "$LOCAL" rev-parse HEAD)"
if git -C "$LOCAL" push origin HEAD:main refs/tags/v0.0.1 >/dev/null 2>"$WORKDIR/nonatomic.err"; then
  echo "non-atomic push should fail because the tag is rejected" >&2
  exit 1
fi
assert_eq "$BUMP" "$(git -C "$REMOTE" rev-parse refs/heads/main)" \
  'non-atomic control: main advances when only the tag is rejected'
if git -C "$REMOTE" rev-parse refs/tags/v0.0.1 >/dev/null 2>&1; then
  echo "non-atomic control: tag must still be rejected" >&2
  exit 1
fi

git -C "$REMOTE" update-ref refs/heads/main "$MAIN"

if git -C "$LOCAL" push --atomic origin HEAD:main refs/tags/v0.0.1 >/dev/null 2>"$WORKDIR/push.err"; then
  echo "atomic push should fail when the tag is rejected" >&2
  exit 1
fi

assert_eq "$MAIN" "$(git -C "$REMOTE" rev-parse refs/heads/main)" \
  'atomic push must not advance main when the tag update is rejected'
if git -C "$REMOTE" rev-parse refs/tags/v0.0.1 >/dev/null 2>&1; then
  echo "tag v0.0.1 must not exist on the remote" >&2
  exit 1
fi

# Historical tags lack inject_firmware_version.sh. Overlaying current
# scripts/ onto that tree must restore it and replace compile.sh.
OVERLAY_SRC="$WORKDIR/current-scripts"
OVERLAY_DST="$WORKDIR/historical-tag/scripts"
mkdir -p "$OVERLAY_SRC" "$OVERLAY_DST"
cp -a "$ROOT/scripts/." "$OVERLAY_SRC/"
printf 'old-compile without version flag\n' >"$OVERLAY_DST/compile.sh"
if [[ -e "$OVERLAY_DST/inject_firmware_version.sh" ]]; then
  echo "historical fixture must not already contain inject_firmware_version.sh" >&2
  exit 1
fi
mkdir -p "$OVERLAY_DST"
cp -a "$OVERLAY_SRC/." "$OVERLAY_DST/"
if [[ ! -f "$OVERLAY_DST/inject_firmware_version.sh" ]]; then
  echo "overlay must restore inject_firmware_version.sh" >&2
  exit 1
fi
assert_contains "$(cat "$OVERLAY_DST/compile.sh")" '--version' \
  'overlay replaces historical compile.sh with current --version support'
