#!/usr/bin/env bash
# Run from the Codex Cloud install step with Node.js 24 and stable Rust.
# GitHub Actions builds the native AppKit and Tauri installers separately.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

host="$(rustc -vV | sed -n 's/^host: //p')"
for package in Helper Sync; do
  cargo fetch --manifest-path "$package/Cargo.toml" --locked --target "$host"
done
npm --prefix Windows ci --no-audit --no-fund
