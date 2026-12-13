#!/bin/zsh
set -euo pipefail
project_root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
build_root="${CONTEXT_HELPER_BUILD_ROOT:-$project_root/build}"
dist_root="$build_root/../distribution"
staging="$dist_root/staging-$(date +%Y%m%d-%H%M%S)"
app_path="$build_root/Codex上下文调整助手.app"
if [[ ! -d "$app_path" ]]; then "$project_root/tools/build-macos.sh"; fi
codesign --verify --deep --strict "$app_path"
mkdir -p "$staging"
ditto "$app_path" "$staging/Codex上下文调整助手.app"
ln -s /Applications "$staging/Applications"
image="$dist_root/Codex上下文调整助手-Mac-1.1.0-$(date +%Y%m%d-%H%M%S).dmg"
hdiutil create -volname 'Codex上下文调整助手' -srcfolder "$staging" -format UDZO "$image"
hdiutil verify "$image"
print -r -- "$image"
