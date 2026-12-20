#!/usr/bin/env bash
# Runs release.yml's "Verify the release bundle" step script (the push job
# that holds id-token: write) against a good bundle and bundles that must be
# refused. The script is read from the workflow so the test and CI cannot drift.
set -euo pipefail

TEST_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$TEST_DIR/../.." && pwd)"
RELEASE="$ROOT/.github/workflows/release.yml"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Extract the step's `run: |` block and drop its indentation.
VERIFY="$WORKDIR/verify.sh"
awk '
  /- name: Verify the release bundle$/ { step = 1; next }
  step && !body && /^[[:space:]]+run: \|$/ { body = 1; match($0, /^[[:space:]]+/); indent = RLENGTH + 2; next }
  body {
    if ($0 != "" && match($0, /^[[:space:]]*/) && RLENGTH < indent) exit
    print substr($0, indent + 1)
  }
' "$RELEASE" >"$VERIFY"
grep -q 'git bundle list-heads' "$VERIFY" && grep -q '^echo "Verified' "$VERIFY" || {
  echo "could not extract the verify script from release.yml" >&2
  exit 1
}

BOT_NAME='singleton-release[bot]'
BOT_EMAIL='singleton-release[bot]@users.noreply.github.com'

# Base repo: v1.2.0 released, one feat commit after it.
BASE="$WORKDIR/base"
git init -q -b main "$BASE"
git -C "$BASE" config user.name test
git -C "$BASE" config user.email test@example.com
mkdir -p "$BASE/src/config"
printf '{\n  "version": "1.2.0",\n  "channel": "stable"\n}\n' >"$BASE/version.json"
printf '#pragma once\n#define INKADS_FIRMWARE_VERSION "1.2.0"\nconstexpr int other = 1;\n' >"$BASE/src/config/DeviceConfig.h"
printf '# Changelog\n\n## v1.2.0 - 2026-08-27\n\n- old\n' >"$BASE/CHANGELOG.md"
git -C "$BASE" add -A
git -C "$BASE" commit -q -m "chore: base"
git -C "$BASE" tag -a v1.2.0 -m "InkAds firmware v1.2.0"
echo x >"$BASE/feature.txt"
git -C "$BASE" add feature.txt
git -C "$BASE" commit -q -m "feat: thing"
SOURCE_SHA="$(git -C "$BASE" rev-parse HEAD)"

# make_bundle <name> <tag> <mutation>: release commit + tag as the plan job
# makes them, with one mutation applied, bundled to $WORKDIR/<name>.bundle.
make_bundle() {
  local name="$1" tag="$2" mutation="$3"
  local dir="$WORKDIR/plan-$name" version="${2#v}"
  git clone -q "$BASE" "$dir"
  git -C "$dir" checkout -q "$SOURCE_SHA"
  git -C "$dir" config user.name "$BOT_NAME"
  git -C "$dir" config user.email "$BOT_EMAIL"
  (
    cd "$dir"
    jq --arg v "$version" '.version = $v' version.json >v.tmp && mv v.tmp version.json
    sed -i "s/INKADS_FIRMWARE_VERSION \"[^\"]*\"/INKADS_FIRMWARE_VERSION \"$version\"/" src/config/DeviceConfig.h
    printf '# Changelog\n\n## %s - 2026-12-20\n\n- new\n\n' "$tag" >c.tmp
    tail -n +3 CHANGELOG.md >>c.tmp && mv c.tmp CHANGELOG.md
    msg="chore(release): $tag [skip ci]"
    case "$mutation" in
      extra-file) echo y >feature.txt ;;
      changelog-delete) sed -i '/- old/d' CHANGELOG.md ;;
      header-other) sed -i 's/other = 1/other = 2/' src/config/DeviceConfig.h ;;
      json-other) jq '.channel = "beta"' version.json >v.tmp && mv v.tmp version.json ;;
      message) msg="chore(release): $tag" ;;
    esac
    git add -A
    if [[ "$mutation" == author ]]; then
      git -c user.name=someone -c user.email=someone@example.com commit -q -m "$msg"
    else
      git commit -q -m "$msg"
    fi
    if [[ "$mutation" == lightweight ]]; then
      git tag "$tag"
    elif [[ "$mutation" == tagger ]]; then
      git -c user.name=someone -c user.email=someone@example.com tag -a "$tag" -m "InkAds firmware $tag"
    else
      git tag -a "$tag" -m "InkAds firmware $tag"
    fi
    refs=("refs/tags/$tag")
    if [[ "$mutation" == extra-ref ]]; then
      git branch -q extra
      refs+=(refs/heads/extra)
    fi
    git bundle create -q "$WORKDIR/$name.bundle" "${refs[@]}" "^$SOURCE_SHA"
    git rev-parse HEAD >"$WORKDIR/$name.sha"
  )
}

# run_verify <name> <tag> [planned-source]: runs the step in a fresh checkout
# of the source, with origin/main at the source unless OFF_MAIN is set.
run_verify() {
  local name="$1" tag="$2" planned="${3:-$SOURCE_SHA}"
  local dir="$WORKDIR/push-$name"
  git clone -q "$BASE" "$dir"
  git -C "$dir" checkout -q "$SOURCE_SHA"
  if [[ -n "${OFF_MAIN:-}" ]]; then
    git -C "$dir" remote set-url origin "$WORKDIR/off-main.git"
  fi
  (
    cd "$dir"
    BUNDLE="$WORKDIR/$name.bundle" NEXT_TAG="$tag" SOURCE_SHA="$SOURCE_SHA" \
      PLANNED_SOURCE_SHA="$planned" RELEASE_SHA="$(cat "$WORKDIR/$name.sha")" bash "$VERIFY"
  ) >"$WORKDIR/$name.out" 2>&1
}

expect_pass() {
  make_bundle "$1" "$2" "${3:-none}"
  if ! run_verify "$1" "$2"; then
    echo "expected the verify step to accept: $1" >&2
    cat "$WORKDIR/$1.out" >&2
    exit 1
  fi
}

expect_fail() {
  local name="$1" tag="$2" mutation="$3" message="$4"
  make_bundle "$name" "$tag" "$mutation"
  if run_verify "$name" "$tag"; then
    echo "expected the verify step to refuse: $name" >&2
    exit 1
  fi
  if ! grep -qF -- "$message" "$WORKDIR/$name.out"; then
    echo "refusal for $name did not say: $message" >&2
    cat "$WORKDIR/$name.out" >&2
    exit 1
  fi
}

expect_pass good-minor v1.3.0
expect_pass good-patch v1.2.1
expect_pass good-major v2.0.0
expect_fail skip-minor v1.4.0 none 'is not one major, minor or patch step above v1.2.0'
expect_fail extra-file v1.3.0 extra-file 'must change only CHANGELOG.md'
expect_fail changelog-delete v1.3.0 changelog-delete 'CHANGELOG.md must only gain lines'
expect_fail header-other v1.3.0 header-other 'DeviceConfig.h changes more than'
expect_fail json-other v1.3.0 json-other 'version.json changes more than .version'
expect_fail message v1.3.0 message 'Unexpected release commit message'
expect_fail author v1.3.0 author 'not by singleton-release[bot]'
expect_fail lightweight v1.3.0 lightweight 'is not an annotated tag'
expect_fail extra-ref v1.3.0 extra-ref 'must hold only refs/tags/v1.3.0'
expect_fail tagger v1.3.0 tagger 'must be tagged by singleton-release[bot]'

# plan reporting another source than this run's commit is refused.
make_bundle planned-source v1.3.0 none
if run_verify planned-source v1.3.0 "$(git -C "$BASE" rev-parse HEAD~1)" \
  || ! grep -qF 'not this run' "$WORKDIR/planned-source.out"; then
  echo "expected the verify step to refuse a planned source that is not this run's commit" >&2
  cat "$WORKDIR/planned-source.out" >&2
  exit 1
fi

# A source commit that is not on main is refused.
git clone -q --bare "$BASE" "$WORKDIR/off-main.git"
git -C "$WORKDIR/off-main.git" update-ref refs/heads/main "$(git -C "$BASE" rev-parse HEAD~1)"
make_bundle off-main v1.3.0 none
if OFF_MAIN=1 run_verify off-main v1.3.0 || ! grep -qF 'is not on main' "$WORKDIR/off-main.out"; then
  echo "expected the verify step to refuse a source that is not on main" >&2
  cat "$WORKDIR/off-main.out" >&2
  exit 1
fi

# A planned release sha that is not the tagged commit is refused.
make_bundle wrong-sha v1.3.0 none
echo "$SOURCE_SHA" >"$WORKDIR/wrong-sha.sha"
if run_verify wrong-sha v1.3.0 || ! grep -qF 'not the planned' "$WORKDIR/wrong-sha.out"; then
  echo "expected the verify step to refuse a tag on another commit" >&2
  cat "$WORKDIR/wrong-sha.out" >&2
  exit 1
fi

echo 'release bundle verify: ok'
