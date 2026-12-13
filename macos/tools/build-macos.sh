#!/bin/zsh
set -euo pipefail
project_root="$(cd -- "$(dirname -- "$0")/.." && pwd)"
build_root="${CONTEXT_HELPER_BUILD_ROOT:-$project_root/build}"
mkdir -p "$build_root/ModuleCache"
app_path="$build_root/Codex上下文调整助手.app"
swiftc -swift-version 5 -module-cache-path "$build_root/ModuleCache" -target arm64-apple-macosx13.0 -O "$project_root"/Sources/Core/*.swift "$project_root"/Sources/App/*.swift -o "$build_root/CodexContextHelper" -framework AppKit -framework CryptoKit
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$build_root/CodexContextHelper" "$app_path/Contents/MacOS/CodexContextHelper"
cp "$project_root/Info.plist" "$app_path/Contents/Info.plist"
swiftc -parse-as-library -swift-version 5 -module-cache-path "$build_root/ModuleCache" "$project_root/tools/render-icon.swift" -o "$build_root/render-icon" -framework AppKit
"$build_root/render-icon" "$build_root/AppIcon.iconset"
cp "$build_root/AppIcon.icns" "$app_path/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$app_path"
codesign --verify --deep --strict "$app_path"
if [[ "${1:-}" == "--test" ]]; then
    swiftc -swift-version 5 -module-cache-path "$build_root/ModuleCache" -target arm64-apple-macosx13.0 "$project_root"/Sources/Core/*.swift "$project_root/Sources/App/AppController.swift" "$project_root"/Tests/*.swift -o "$build_root/ContextHelperTests" -framework AppKit -framework CryptoKit
    CONTEXT_HELPER_TEST_ROOT="$build_root/test-fixtures" "$build_root/ContextHelperTests" | tee "$build_root/test-results.log"
fi
print -r -- "$app_path"
