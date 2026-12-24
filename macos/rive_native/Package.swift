// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Version and checksum are auto-updated by native/update_spm_package.sh
let riveNativeVersion = "0.2.0+1"
let riveNativeVersionURLComponent = riveNativeVersion.replacingOccurrences(of: "+", with: "%2B")
let riveNativeChecksum = "fecef305779c1028125191804375cde20693cdf94e32c991a702081ff34ba377"

// The plugin compiles against the runtime headers in native/include. Flutter
// links plugins into the app through a symlink, so resolve it first.
let nativeInclude = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    .deletingLastPathComponent()
    .appendingPathComponent("../../native/include")
    .standardized.path

let package = Package(
    name: "rive_native",
    platforms: [
        .macOS("11.0")
    ],
    products: [
        .library(name: "rive-native", targets: ["rive_native"])
    ],
    targets: [
        // Binary target for the pre-built Rive native libraries
        //
        // FOR LOCAL TESTING: Comment out the url/checksum version and uncomment the path version:
        // .binaryTarget(
        //     name: "RiveNative",
        //     path: "Frameworks/RiveNative_macos.xcframework"
        // ),
        // FOR RELEASE: Use url/checksum (auto-updated by update_spm_package.sh):
        .binaryTarget(
            name: "RiveNative",
            url: "https://rive-flutter-artifacts.rive.app/rive_native_versions/\(riveNativeVersionURLComponent)/RiveNative_macos.xcframework.zip",
            checksum: riveNativeChecksum
        ),
        // Plugin target that wraps the binary and provides Flutter integration
        .target(
            name: "rive_native",
            dependencies: ["RiveNative"],
            path: "Sources/rive_native",
            sources: ["rive_native_plugin.mm"],
            publicHeadersPath: "include",
            cxxSettings: [.unsafeFlags(["-I", nativeInclude])],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AVFoundation")
            ]
        )
    ],
    cxxLanguageStandard: .cxx17
)
