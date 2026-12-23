#!/bin/bash
set -euo pipefail

project_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
build_dir="$project_dir/.build"
app_dir="$build_dir/RAM Watch.app"

mkdir -p "$build_dir/ModuleCache" "$app_dir/Contents/MacOS"
cp "$project_dir/Info.plist" "$app_dir/Contents/Info.plist"

xcrun clang -O2 -Wall -Wextra -c "$project_dir/Sources/RAMWatchSMC.c" -o "$build_dir/RAMWatchSMC.o"
xcrun swiftc -O -module-cache-path "$build_dir/ModuleCache" \
    "$project_dir/Sources/RAMWatch.swift" "$build_dir/RAMWatchSMC.o" \
    -framework IOKit -o "$app_dir/Contents/MacOS/RAMWatch"

codesign --force --sign - "$app_dir"
codesign --verify --strict "$app_dir"
printf 'Built %s\n' "$app_dir"
