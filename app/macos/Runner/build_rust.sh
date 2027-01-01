#!/bin/bash
set -euo pipefail

repo_root="$(cd "$PROJECT_DIR/../.." && pwd)"
manifest="$repo_root/core/Cargo.toml"
target="aarch64-apple-darwin"

if command -v cargo >/dev/null 2>&1; then
  cargo_bin="$(command -v cargo)"
elif [[ -x "$HOME/.cargo/bin/cargo" ]]; then
  cargo_bin="$HOME/.cargo/bin/cargo"
else
  printf '%s\n' 'Cargo is required to build the NeoRF core library.' >&2
  exit 1
fi

if [[ "$CONFIGURATION" == "Release" || "$CONFIGURATION" == "Profile" ]]; then
  profile="release"
  profile_args=(--release)
else
  profile="debug"
  profile_args=()
fi

"$cargo_bin" build \
  --manifest-path "$manifest" \
  --target "$target" \
  --target-dir "$repo_root/core/target" \
  "${profile_args[@]}"

library="$repo_root/core/target/$target/$profile/libneorf_core.dylib"
frameworks="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH"
mkdir -p "$frameworks"
cp "$library" "$frameworks/libneorf_core.dylib"
