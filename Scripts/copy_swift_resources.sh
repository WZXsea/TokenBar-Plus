#!/usr/bin/env bash
set -euo pipefail

swift_bin_dir="$1"
destination="$2"
for bundle in TokenBar_TokenBar.bundle TokenBar_TokenBarCore.bundle; do
  if [[ ! -d "$swift_bin_dir/$bundle" ]]; then
    echo "Missing SwiftPM resource bundle at $swift_bin_dir/$bundle" >&2
    exit 1
  fi
  cp -R "$swift_bin_dir/$bundle" "$destination/"
done
