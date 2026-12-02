#!/bin/bash
set -euo pipefail

WHISPER_ROOT="${WHISPER_ROOT:-$HOME/VoiceInk-Dependencies/whisper.cpp}"
BUILD_DIR="${WHISPER_BUILD_DIR:-$WHISPER_ROOT/build-macos-arm64}"
OUTPUT_DIR="$WHISPER_ROOT/build-apple"
FRAMEWORK="$BUILD_DIR/framework/whisper.framework"
MIN_MACOS="13.3"

for tool in cmake xcrun xcodebuild libtool; do
  command -v "$tool" >/dev/null || { echo "Missing required tool: $tool" >&2; exit 1; }
done

cmake -B "$BUILD_DIR" -G Xcode \
  -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_REQUIRED=NO \
  -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGN_IDENTITY= \
  -DCMAKE_XCODE_ATTRIBUTE_CODE_SIGNING_ALLOWED=NO \
  -DBUILD_SHARED_LIBS=OFF \
  -DWHISPER_BUILD_EXAMPLES=OFF \
  -DWHISPER_BUILD_TESTS=OFF \
  -DWHISPER_BUILD_SERVER=OFF \
  -DWHISPER_COREML=ON \
  -DWHISPER_COREML_ALLOW_FALLBACK=ON \
  -DGGML_METAL=ON \
  -DGGML_METAL_EMBED_LIBRARY=ON \
  -DGGML_BLAS_DEFAULT=ON \
  -DGGML_METAL_USE_BF16=ON \
  -DGGML_NATIVE=OFF \
  -DGGML_OPENMP=OFF \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_MACOS" \
  -DGGML_CCACHE=OFF \
  "$WHISPER_ROOT"

cmake --build "$BUILD_DIR" --config Release -j "${BUILD_JOBS:-3}"

LIBS=(
  "$BUILD_DIR/src/Release/libwhisper.a"
  "$BUILD_DIR/src/Release/libparakeet.a"
  "$BUILD_DIR/src/Release/libwhisper.coreml.a"
  "$BUILD_DIR/ggml/src/Release/libggml.a"
  "$BUILD_DIR/ggml/src/Release/libggml-base.a"
  "$BUILD_DIR/ggml/src/Release/libggml-cpu.a"
  "$BUILD_DIR/ggml/src/ggml-metal/Release/libggml-metal.a"
  "$BUILD_DIR/ggml/src/ggml-blas/Release/libggml-blas.a"
)
for library in "${LIBS[@]}"; do
  test -f "$library" || { echo "Missing built library: $library" >&2; exit 1; }
done

mkdir -p "$FRAMEWORK/Versions/A/Headers" \
  "$FRAMEWORK/Versions/A/Modules" "$FRAMEWORK/Versions/A/Resources"
ln -sf A "$FRAMEWORK/Versions/Current"
ln -sf Versions/Current/Headers "$FRAMEWORK/Headers"
ln -sf Versions/Current/Modules "$FRAMEWORK/Modules"
ln -sf Versions/Current/Resources "$FRAMEWORK/Resources"
ln -sf Versions/Current/whisper "$FRAMEWORK/whisper"

HEADERS="$FRAMEWORK/Versions/A/Headers"
for header in whisper.h parakeet.h; do
  cp "$WHISPER_ROOT/include/$header" "$HEADERS/"
done
for header in ggml.h ggml-alloc.h ggml-backend.h ggml-metal.h ggml-cpu.h ggml-blas.h gguf.h; do
  cp "$WHISPER_ROOT/ggml/include/$header" "$HEADERS/"
done

cat > "$FRAMEWORK/Versions/A/Modules/module.modulemap" <<'MODULEMAP'
framework module whisper {
  header "whisper.h"
  header "parakeet.h"
  header "ggml.h"
  header "ggml-alloc.h"
  header "ggml-backend.h"
  header "ggml-metal.h"
  header "ggml-cpu.h"
  header "ggml-blas.h"
  header "gguf.h"
  link "c++"
  link framework "Accelerate"
  link framework "Metal"
  link framework "Foundation"
  export *
}
MODULEMAP

cat > "$FRAMEWORK/Versions/A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>whisper</string>
<key>CFBundleIdentifier</key><string>org.ggml.whisper</string>
<key>CFBundleName</key><string>whisper</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>MinimumOSVersion</key><string>$MIN_MACOS</string>
</dict></plist>
PLIST

mkdir -p "$BUILD_DIR/temp" "$BUILD_DIR/dSYMs"
libtool -static -o "$BUILD_DIR/temp/combined.a" "${LIBS[@]}"
OUTPUT_BINARY="$FRAMEWORK/Versions/A/whisper"
xcrun --sdk macosx clang++ -dynamiclib \
  -isysroot "$(xcrun --sdk macosx --show-sdk-path)" \
  -arch arm64 -mmacosx-version-min="$MIN_MACOS" \
  -Wl,-force_load,"$BUILD_DIR/temp/combined.a" \
  -framework Foundation -framework Metal -framework Accelerate -framework CoreML \
  -install_name '@rpath/whisper.framework/Versions/Current/whisper' \
  -o "$OUTPUT_BINARY"
xcrun dsymutil "$OUTPUT_BINARY" -o "$BUILD_DIR/dSYMs/whisper.dSYM"
xcrun strip -S "$OUTPUT_BINARY" -o "$BUILD_DIR/temp/stripped"
mv "$BUILD_DIR/temp/stripped" "$OUTPUT_BINARY"

mkdir -p "$OUTPUT_DIR"
rm -rf "$OUTPUT_DIR/whisper.xcframework"
xcodebuild -create-xcframework \
  -framework "$FRAMEWORK" \
  -output "$OUTPUT_DIR/whisper.xcframework"

/usr/libexec/PlistBuddy -c 'Add :AvailableLibraries:0:MinimumOSVersion string 13.3' \
  "$OUTPUT_DIR/whisper.xcframework/Info.plist"
plutil -lint "$OUTPUT_DIR/whisper.xcframework/Info.plist"
