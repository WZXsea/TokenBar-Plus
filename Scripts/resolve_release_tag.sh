#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd -P)"
tag="${TOKENBAR_RELEASE_TAG:-}"
if [[ -z "$tag" && "${GITHUB_REF_TYPE:-}" == tag ]]; then
  tag="${GITHUB_REF_NAME:-}"
fi
if [[ -z "$tag" ]]; then
  tag="$(git -C "$root" describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null ||
    plutil -extract TokenBarReleaseTag raw -o - "$root/Resources/Info.plist")"
  version="${tag#v}"
  if [[ -n "${TOKENBAR_VERSION:-}" && "$TOKENBAR_VERSION" != "${version%%[-+]*}" ]]; then
    tag="v$TOKENBAR_VERSION"
  fi
fi

version="${tag#v}"
export LC_ALL=C
number='(0|[1-9][0-9]*)'
# Numeric prerelease identifiers must not have leading zeroes. Build identifiers may.
pre="($number|[0-9A-Za-z-]*[A-Za-z-][0-9A-Za-z-]*)"
build='[0-9A-Za-z-]+'
pattern="^v$number[.]$number[.]$number(-$pre([.]$pre)*)?([+]$build([.]$build)*)?$"
if [[ ! "$tag" =~ $pattern ]]; then
  echo "Invalid TokenBar release tag: $tag" >&2
  exit 1
fi
if [[ -n "${TOKENBAR_VERSION:-}" && "$TOKENBAR_VERSION" != "${version%%[-+]*}" && "$TOKENBAR_VERSION" != "$version" ]]; then
  echo "TOKENBAR_VERSION does not match release tag $tag" >&2
  exit 1
fi
printf '%s\n' "$tag"
