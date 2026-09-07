#!/usr/bin/env bash
# Decide which version this build publishes, and which image tags it gets.
#
#   ci/version.sh <ref-name> <image>
#
# Trunk-based scheme:
#   main            -> <VERSION>.<n>-prerelease, where n counts commits since
#                      VERSION last changed. Never tagged in git.
#   release/M.N     -> M.N.<highest existing patch + 1>, tagged in git.
#                      Gets :latest when it is the highest release so far.
#
# Emits key=value lines plus a heredoc-delimited tag list, ready for $GITHUB_OUTPUT.
set -euo pipefail

REF="${1:?usage: version.sh <ref-name> <image>}"
IMAGE="${2:?usage: version.sh <ref-name> <image>}"

die() { echo "version.sh: $*" >&2; exit 1; }

# Every released version, oldest first. Bare M.N.P only - no prereleases, no v prefix.
release_tags() {
  git tag --list | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' | sort -V
}

# Highest patch already released on the M.N line, or -1 if the line is untouched.
highest_patch() {
  local line=$1 max=-1 patch
  while read -r tag; do
    [ -n "$tag" ] || continue
    patch=${tag##*.}
    [ "$patch" -gt "$max" ] && max=$patch
  done < <(release_tags | grep -E "^${line//./\.}\.[0-9]+$" || true)
  echo "$max"
}

case "$REF" in
  release/*)
    LINE=${REF#release/}
    LINE=${LINE%.x}
    [[ $LINE =~ ^[0-9]+\.[0-9]+$ ]] || die "release branch must be named release/M.N (got '$REF')"

    # Cutting a release branch from an existing tag should not burn a version number.
    EXISTING=$(git tag --points-at HEAD | grep -E "^${LINE//./\.}\.[0-9]+$" | sort -V | tail -1 || true)
    if [ -n "$EXISTING" ]; then
      VERSION=$EXISTING
      SHOULD_TAG=false
    else
      VERSION="$LINE.$(( $(highest_patch "$LINE") + 1 ))"
      SHOULD_TAG=true
    fi
    PRERELEASE=false
    ;;

  main)
    [ -f VERSION ] || die "VERSION file not found"
    LINE=$(tr -d '[:space:]' < VERSION)
    [[ $LINE =~ ^[0-9]+\.[0-9]+$ ]] || die "VERSION must contain M.N (got '$LINE')"

    # The counter restarts on each minor line, so numbers stay small and readable.
    BASE=$(git log -1 --format=%H -- VERSION)
    [ -n "$BASE" ] || die "cannot locate the commit that last changed VERSION (needs fetch-depth: 0)"
    VERSION="$LINE.$(git rev-list --count "$BASE..HEAD")-prerelease"
    SHOULD_TAG=false
    PRERELEASE=true
    ;;

  *)
    die "unsupported ref '$REF' - build from main or release/M.N"
    ;;
esac

# :latest tracks released code, and must never move backwards when an old line is patched.
IS_LATEST=false
if [ "$PRERELEASE" = false ]; then
  HIGHEST=$(printf '%s\n' "$(release_tags)" "$VERSION" | grep -v '^$' | sort -V | tail -1)
  [ "$HIGHEST" = "$VERSION" ] && IS_LATEST=true
fi

TAGS="$IMAGE:$VERSION"
if [ "$PRERELEASE" = true ]; then
  TAGS="$TAGS
$IMAGE:main"
else
  TAGS="$TAGS
$IMAGE:$LINE"
  [ "$IS_LATEST" = true ] && TAGS="$TAGS
$IMAGE:latest"
fi
TAGS="$TAGS
$IMAGE:sha-$(git rev-parse --short HEAD)"

echo "version=$VERSION"
echo "line=$LINE"
echo "prerelease=$PRERELEASE"
echo "should_tag=$SHOULD_TAG"
echo "is_latest=$IS_LATEST"
echo "tags<<__TAGS__"
echo "$TAGS"
echo "__TAGS__"
