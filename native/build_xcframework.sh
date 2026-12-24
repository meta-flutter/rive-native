#!/bin/bash
#
# Build the RiveNative XCFrameworks for Swift Package Manager.
#
# Usage:
#   ./build_xcframework.sh ios      # Build iOS XCFramework
#   ./build_xcframework.sh macos    # Build macOS XCFramework
#   ./build_xcframework.sh all      # Build both
#
# Prerequisites (build.sh first; LTO is fine, the framework link runs it):
#   - iOS: ./build.sh release ios flutter-runtime && ./build.sh release ios emulator flutter-runtime
#   - macOS: ./build.sh release flutter-runtime
#
# The runtime ships as a dynamic framework because Dart finds its functions
# with dlsym, and Xcode's archive strip removes them from an app executable.
#
# After building, run update_spm_package.sh to update Package.swift with version and checksums.
#

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PACKAGE_DIR="$(dirname "$SCRIPT_DIR")"
BUILD_DIR="$SCRIPT_DIR/build"

# Output directories - XCFrameworks go alongside the platform builds
IOS_OUTPUT_DIR="$BUILD_DIR/iphoneos"
MACOS_OUTPUT_DIR="$BUILD_DIR/macosx"

FRAMEWORK_NAME="RiveNative"

# CFBundleShortVersionString allows only major.minor.patch digits, so
# 0.2.0-dev.5+3 becomes 0.2.0.
VERSION="$(tr -d '[:space:]' < "$PACKAGE_DIR/version.txt")"
VERSION="${VERSION%%[-+]*}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "Error: no major.minor.patch version in $PACKAGE_DIR/version.txt"
    exit 1
fi

print_usage() {
    echo "Usage: $0 <platform>"
    echo "  platform: ios, macos, or all"
    echo ""
    echo "Prerequisites:"
    echo "  iOS:   ./build.sh release ios flutter-runtime && ./build.sh release ios emulator flutter-runtime"
    echo "  macOS: ./build.sh release flutter-runtime"
    echo ""
    echo "After building, run update_spm_package.sh to update Package.swift with version and checksums."
}

# Links every archive in a build directory into one dynamic library.
#   $1 output path  $2 sdk  $3 deployment target flag  $4 install name  $5 lib dir
#   $6 dSYM path
link_dylib() {
    local out="$1" sdk="$2" min_flag="$3" install_name="$4" lib_dir="$5"
    local dsym="$6"
    local archive="$lib_dir/librive_native.a"
    if [[ ! -f "$archive" ]]; then
        echo "Error: $archive not found"
        return 1
    fi

    local lib_archs archs=() arch
    lib_archs="$(lipo -archs "$archive")"
    for arch in $lib_archs; do archs+=(-arch "$arch"); done

    # librive_native.a holds the FFI functions, which only dlsym references,
    # so it is force-loaded; the other archives contribute what it uses.
    local libs=() lib
    for lib in "$lib_dir"/lib*.a; do
        lib="$(basename "$lib" .a)"
        [[ "$lib" == "librive_native" ]] || libs+=("-l${lib#lib}")
    done

    # Export the visible C functions of librive_native.a (every symbol Dart
    # looks up) and ReadWriteRing, which the plugin links. Everything else
    # stays internal, so LTO and dead stripping can remove it.
    local exports="$out.exports"
    { nm -gUm "$archive" | grep -v 'private external' | awk '{print $NF}' |
        grep '^_[A-Za-z]'; echo '__ZN13ReadWriteRing*'; } |
        LC_ALL=C sort -u > "$exports"
    if ! grep -qx _loadRiveFile "$exports"; then
        echo "Error: no FFI functions found in $archive"
        return 1
    fi

    # The pointer lock hides the macOS cursor through AppKit.
    local appkit=""
    if [ "$sdk" = macosx ]; then
        appkit="-framework AppKit"
    fi

    echo "Linking $out ($sdk: $lib_archs)"
    xcrun --sdk "$sdk" clang++ -dynamiclib "${archs[@]}" "$min_flag" \
        -isysroot "$(xcrun --sdk "$sdk" --show-sdk-path)" \
        -install_name "$install_name" \
        -Wl,-exported_symbols_list,"$exports" -Wl,-dead_strip \
        -Wl,-force_load,"$archive" -L"$lib_dir" "${libs[@]}" \
        -framework Foundation -framework Metal -framework CoreGraphics \
        -framework CoreText -framework ImageIO -framework AudioToolbox \
        -framework AVFAudio $appkit \
        -o "$out"
    # The dSYM keeps the function names that crash reports need.
    dsymutil "$out" -o "$dsym"
    strip -x "$out"

    # A name missing from the exports fails only at runtime, in dlsym.
    local exported missing
    for arch in $lib_archs; do
        exported="$(nm -gUj -arch "$arch" "$out" | LC_ALL=C sort -u)"
        missing="$(LC_ALL=C comm -23 <(grep -v '\*' "$exports") <(echo "$exported"))"
        grep -q ReadWriteRing <<< "$exported" || missing+=" ReadWriteRing"
        if [[ -n "$missing" ]]; then
            echo "Error: $out ($arch) does not export:" $missing
            return 1
        fi
    done
    rm "$exports"
}

# Writes a framework Info.plist.  $1 path  $2 extra keys
# CFBundleVersion stays 1.0: Apple's older reference wants its first integer above 0.
write_info_plist() {
    cat > "$1" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>$FRAMEWORK_NAME</string>
    <key>CFBundleIdentifier</key><string>app.rive.RiveNative</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$FRAMEWORK_NAME</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>1.0</string>
$2
</dict>
</plist>
EOF
}

# iOS frameworks are flat bundles.  $1 framework dir  $2 binary  $3 platform
assemble_ios_framework() {
    mkdir -p "$1"
    mv "$2" "$1/$FRAMEWORK_NAME"
    write_info_plist "$1/Info.plist" \
        "    <key>MinimumOSVersion</key><string>13.0</string>
    <key>CFBundleSupportedPlatforms</key><array><string>$3</string></array>"
    cp "$PACKAGE_DIR/ios/Resources/PrivacyInfo.xcprivacy" "$1/"
}

# Zip the XCFramework
zip_xcframework() {
    local platform="$1"
    local output_dir

    if [[ "$platform" == "ios" ]]; then
        output_dir="$IOS_OUTPUT_DIR"
    else
        output_dir="$MACOS_OUTPUT_DIR"
    fi

    local xcframework_path="$output_dir/${FRAMEWORK_NAME}_${platform}.xcframework"
    local zip_path="$output_dir/${FRAMEWORK_NAME}_${platform}.xcframework.zip"

    if [[ ! -d "$xcframework_path" ]]; then
        echo "Error: XCFramework not found at $xcframework_path"
        return 1
    fi

    echo "Zipping $xcframework_path..."

    # Remove old zip if exists
    rm -f "$zip_path"

    # Create zip (from the output directory to get correct paths). -y keeps
    # the macOS framework's symlinks, which codesign requires.
    pushd "$output_dir" > /dev/null
    zip -ry "$(basename "$zip_path")" "$(basename "$xcframework_path")"
    popd > /dev/null

    echo "Created $zip_path"
}

build_ios_xcframework() {
    echo "Building iOS XCFramework..."

    local IOS_DEVICE_DIR="$BUILD_DIR/iphoneos/bin/release"
    local IOS_SIM_DIR="$BUILD_DIR/iphoneos/bin/emulator"
    local TEMP_DIR="$IOS_OUTPUT_DIR/temp_ios"
    local install_name="@rpath/$FRAMEWORK_NAME.framework/$FRAMEWORK_NAME"

    rm -rf "$TEMP_DIR"
    mkdir -p "$TEMP_DIR/device" "$TEMP_DIR/simulator"

    local dev="$TEMP_DIR/device" sim="$TEMP_DIR/simulator"
    link_dylib "$dev/$FRAMEWORK_NAME" iphoneos -mios-version-min=13.0 \
        "$install_name" "$IOS_DEVICE_DIR" "$dev/$FRAMEWORK_NAME.framework.dSYM"
    link_dylib "$sim/$FRAMEWORK_NAME" iphonesimulator \
        -mios-simulator-version-min=13.0 "$install_name" "$IOS_SIM_DIR" \
        "$sim/$FRAMEWORK_NAME.framework.dSYM"
    assemble_ios_framework "$dev/$FRAMEWORK_NAME.framework" \
        "$dev/$FRAMEWORK_NAME" iPhoneOS
    assemble_ios_framework "$sim/$FRAMEWORK_NAME.framework" \
        "$sim/$FRAMEWORK_NAME" iPhoneSimulator

    # Create XCFramework
    local XCFRAMEWORK_PATH="$IOS_OUTPUT_DIR/${FRAMEWORK_NAME}_ios.xcframework"
    rm -rf "$XCFRAMEWORK_PATH"

    echo "Creating XCFramework..."
    xcodebuild -create-xcframework \
        -framework "$dev/$FRAMEWORK_NAME.framework" \
        -debug-symbols "$dev/$FRAMEWORK_NAME.framework.dSYM" \
        -framework "$sim/$FRAMEWORK_NAME.framework" \
        -debug-symbols "$sim/$FRAMEWORK_NAME.framework.dSYM" \
        -output "$XCFRAMEWORK_PATH"

    # Cleanup
    rm -rf "$TEMP_DIR"

    echo "iOS XCFramework created at: $XCFRAMEWORK_PATH"

    # Copy to SPM package directory for local testing
    local SPM_PACKAGE_DIR="$PACKAGE_DIR/ios/rive_native/Frameworks"
    echo "Copying XCFramework to $SPM_PACKAGE_DIR..."
    mkdir -p "$SPM_PACKAGE_DIR"
    rm -rf "$SPM_PACKAGE_DIR/${FRAMEWORK_NAME}_ios.xcframework"
    cp -R "$XCFRAMEWORK_PATH" "$SPM_PACKAGE_DIR/"

    # Create zip for distribution
    zip_xcframework "ios"

    echo ""
    echo "iOS XCFramework built successfully!"
    echo "  XCFramework: $XCFRAMEWORK_PATH"
    echo "  Zip: $IOS_OUTPUT_DIR/${FRAMEWORK_NAME}_ios.xcframework.zip"
}

build_macos_xcframework() {
    echo "Building macOS XCFramework..."

    local MACOS_DIR="$BUILD_DIR/macosx/bin/release"
    local TEMP_DIR="$MACOS_OUTPUT_DIR/temp_macos"
    # macOS frameworks are versioned bundles.
    local fw="$TEMP_DIR/$FRAMEWORK_NAME.framework"

    rm -rf "$TEMP_DIR"
    mkdir -p "$fw/Versions/A/Resources"

    # The runtime is compiled for macOS 11 (rive_build_config.lua).
    link_dylib "$fw/Versions/A/$FRAMEWORK_NAME" macosx \
        -mmacosx-version-min=11.0 \
        "@rpath/$FRAMEWORK_NAME.framework/Versions/A/$FRAMEWORK_NAME" \
        "$MACOS_DIR" "$fw.dSYM"
    write_info_plist "$fw/Versions/A/Resources/Info.plist" ""
    cp "$PACKAGE_DIR/macos/Resources/PrivacyInfo.xcprivacy" "$fw/Versions/A/Resources/"
    ln -s A "$fw/Versions/Current"
    ln -s "Versions/Current/$FRAMEWORK_NAME" "$fw/$FRAMEWORK_NAME"
    ln -s Versions/Current/Resources "$fw/Resources"

    # Create XCFramework
    local XCFRAMEWORK_PATH="$MACOS_OUTPUT_DIR/${FRAMEWORK_NAME}_macos.xcframework"
    rm -rf "$XCFRAMEWORK_PATH"

    echo "Creating XCFramework..."
    xcodebuild -create-xcframework \
        -framework "$fw" \
        -debug-symbols "$fw.dSYM" \
        -output "$XCFRAMEWORK_PATH"

    # Cleanup
    rm -rf "$TEMP_DIR"

    echo "macOS XCFramework created at: $XCFRAMEWORK_PATH"

    # Copy to SPM package directory for local testing
    local SPM_PACKAGE_DIR="$PACKAGE_DIR/macos/rive_native/Frameworks"
    echo "Copying XCFramework to $SPM_PACKAGE_DIR..."
    mkdir -p "$SPM_PACKAGE_DIR"
    rm -rf "$SPM_PACKAGE_DIR/${FRAMEWORK_NAME}_macos.xcframework"
    cp -R "$XCFRAMEWORK_PATH" "$SPM_PACKAGE_DIR/"

    # Create zip for distribution
    zip_xcframework "macos"

    echo ""
    echo "macOS XCFramework built successfully!"
    echo "  XCFramework: $XCFRAMEWORK_PATH"
    echo "  Zip: $MACOS_OUTPUT_DIR/${FRAMEWORK_NAME}_macos.xcframework.zip"
}

# Main
if [[ $# -lt 1 ]]; then
    print_usage
    exit 1
fi

# Ensure output directories exist
mkdir -p "$IOS_OUTPUT_DIR"
mkdir -p "$MACOS_OUTPUT_DIR"

case "$1" in
    ios)
        build_ios_xcframework
        ;;
    macos)
        build_macos_xcframework
        ;;
    all)
        build_ios_xcframework
        build_macos_xcframework
        ;;
    *)
        print_usage
        exit 1
        ;;
esac

echo ""
echo "Done!"
echo ""
echo "To update Package.swift with version and checksums, run:"
echo "  ./update_spm_package.sh $1"
