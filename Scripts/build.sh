#!/bin/zsh
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
sdk="$(xcrun --sdk macosx --show-sdk-path)"
build_dir="$project_dir/build"
app_dir="$build_dir/NeteaseTouchBar.app"

rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Resources"
touch "$build_dir/.metadata_never_index"

# 1. Compile event-driven MediaRemote stream bridge dylib
/usr/bin/clang -dynamiclib -fobjc-arc -O2 -Wall -Wextra -isysroot "$sdk" -mmacosx-version-min=11.0 \
  -framework Foundation -framework AppKit \
  "$project_dir/Sources/MediaRemoteStream.m" \
  -o "$app_dir/Contents/Resources/MediaRemoteStream.dylib"

# 2. Compile standalone native Touch Bar application (SF Symbols vector UI + in-memory lyrics sync)
/usr/bin/clang -fobjc-arc -O2 -Wall -Wextra -isysroot "$sdk" -mmacosx-version-min=11.0 \
  -I "$project_dir/Sources" \
  -framework AppKit -framework Foundation -framework QuartzCore -framework ApplicationServices \
  -ldl \
  "$project_dir/Sources/LyricsEngine.m" \
  "$project_dir/Sources/NeteaseTouchBarApp.m" \
  -o "$app_dir/Contents/MacOS/NeteaseTouchBar"

# 3. Copy bundle metadata and Perl DynaLoader bridge
cp "$project_dir/Resources/Info.plist" "$app_dir/Contents/Info.plist"
cp "$project_dir/Resources/mediaremote-stream.pl" "$app_dir/Contents/Resources/mediaremote-stream.pl"

chmod 755 "$app_dir/Contents/MacOS/NeteaseTouchBar" \
          "$app_dir/Contents/Resources/mediaremote-stream.pl" \
          "$app_dir/Contents/Resources/MediaRemoteStream.dylib"

# 4. Ad-hoc codesign
codesign --force --sign - "$app_dir/Contents/Resources/MediaRemoteStream.dylib"
codesign --force --deep --sign - "$app_dir"

echo "Built standalone app: $app_dir"
