# rive_native

## About this repository

This is a modified copy of Rive's [`rive_native`](https://pub.dev/packages/rive_native) package. It runs the Rive renderer in [ivi-homescreen](https://github.com/toyota-connected/ivi-homescreen) without GTK. It is not an official Rive repository, and the rest of this README is Rive's own.

- `upstream` holds the packages as published on pub.dev, tagged `upstream-<version>`.
- `main` adds our changes. To see them: `git diff upstream-0.2.0 main`.

### Build for ivi-homescreen

You need clang, Rust, Python 3, make, git and ninja. The first build downloads premake and the third-party sources.

```bash
cp runtime/renderer/src/shaders/Makefile.rive runtime/renderer/src/shaders/Makefile
(cd native/platform/linux/ihs && cargo build --release)
export RIVE_IHS_HOST=$PWD/native/platform/linux/ihs/target/release/librive_ihs_host.a
cd native
RIVE_BUILD_SYSTEM=ninja ./build.sh release flutter-runtime shared
```

The result is `native/out/release/linux/<arch>_shared/librive_native.so`. Install it as `librive_native_plugin.so` where the dynamic loader finds it, for example in a directory on `LD_LIBRARY_PATH`.

Use this repository in the app's `pubspec.yaml`:

```yaml
dependency_overrides:
  rive_native:
    git:
      url: https://github.com/meta-flutter/rive-native.git
      ref: main
```

Use it with `rive` 0.15.0, which is built against `rive_native` 0.2.0.

`Factory.rive` needs ivi-homescreen 3.2.0 or newer on an EGL backend (`wayland-egl` or `drm-kms-egl`). On the Vulkan backends use `Factory.flutter`, which does not draw Rive's feathered edges.

### Drawing mode

On OpenGL ES, Rive draws with framebuffer fetch where the driver has `EXT_shader_framebuffer_fetch` and four draw buffers, except on Adreno. Otherwise it uses 4x MSAA. The log names the mode at startup: `one sample` or `MSAA`.

Set `RIVE_IHS_MSAA` to any value to force MSAA. Try it if a driver draws wrong, or for very dense vector art. Rive frames per second on a Raspberry Pi 5 at 1280x1440:

| Scene (`example/assets`) | Framebuffer fetch | MSAA |
| ------------------------ | ----------------- | ---- |
| `hero.riv`               | 40                | 29   |
| `rewards.riv`            | 33                | 24   |
| `hunter_x_v2.riv`        | 7                 | 4    |
| `tiger.riv`              | 3                 | 5    |

---

Rive Native is a Dart plugin that interfaces with the [core Rive C++ runtime](https://github.com/rive-app/rive-runtime), powered by the [Rive Renderer](https://rive.app/renderer).

Additional documentation:

- [Rive Flutter getting started guide](https://rive.app/docs/runtimes/flutter/flutter)
- [What is Rive Native](https://rive.app/docs/runtimes/flutter/rive-native)
- [Migration guides](https://rive.app/docs/runtimes/flutter/migration-guide)

For up to date information on Rive Native, see the [official documentation](https://rive.app/docs/runtimes/flutter/rive-native).

## Which Package to use

While you can use `rive_native` on its own, we recommend using the [Rive Flutter package](https://pub.dev/packages/rive) (version `0.14.0+`). The `rive` package includes `rive_native` as a dependency and provides a more intuitive runtime API.

## Getting started

`rive_native` is not yet publicly available on GitHub but will be soon. For now, you can pull the source code and example by running:

```bash
dart pub unpack rive_native # Unpack the package source code and example app
cd rive_native/example      # Navigate to the example folder
flutter create .            # Create the platform folders
flutter pub get             # Fetch dependencies
flutter run                 # Run the example app
```

A higher-level declarative API is under development to simplify working with Rive graphics in Flutter.

For an example implementation, see the `rive_player.dart` file in `rive_native/example/rive_player.dart`.

---

## Platform support

| Platform | Flutter Renderer | Rive Renderer |
| -------- | ---------------- | ------------- |
| iOS      | ✅               | ✅            |
| Android  | ✅               | ✅            |
| macOS    | ✅               | ✅            |
| Windows  | ✅               | ✅            |
| Linux    | ✅               | ✅            |
| Web      | ✅               | ✅            |

---

## Feature support

All core Rive features are supported. See [Feature Support](https://rive.app/docs/feature-support) for more information.

---

## Troubleshooting

The required native libraries should be automatically downloaded during the build step (`flutter run` or `flutter build`). If you encounter issues, try the following:

1. Run `flutter clean`
2. Run `flutter pub get`
3. Run `flutter run`

Alternatively, you can manually run the `rive_native` setup script. In the root of your Flutter app, execute:

```bash
dart run rive_native:setup --verbose --clean --platform macos
```

This will clean the `rive_native` setup and download the platform-specific libraries specified with the `--platform` flag. Refer to the **Platform Support** section above for details.

---

## Building `rive_native`

By default, prebuilt native libraries are downloaded and used. If you prefer to build the libraries yourself, use the `--build` flag with the setup script. In the root of your Flutter app:

```bash
flutter clean # Important
flutter pub get
dart run rive_native:setup --verbose --clean --build --platform macos
```

See [Building rive_native](https://rive.app/docs/runtimes/flutter/rive-native#building-rive_native) in the official docs for the required tooling per platform, supported `--platform` values, web specifics, and how to return to the prebuilt libraries.

### Scripting flavors

The editor library carries a scripting backend chosen at build time with
`--scripting_vm=<luau|wasm|both>` on `native/build.sh`, for every lane the
script builds (native and wasm). The artifact layout, the podspec and the web
glue are the same for every flavor; only the library differs.

| Flavor | Library carries | Scripts run on |
|---|---|---|
| `luau` (default for `flutter-runtime`) | the Luau VM | Luau |
| `wasm` | WAMR; the runtime and bindings carry no Luau, only the analyzer's type function interpreter keeps `libluau_vm.a` | the wasm VM; Luau scripts still type check, complete and report problems, they just do not run |
| `both` (default for the editor) | both VMs | whichever the file's backboard picks |

Each flavor keeps its own intermediate tree under `native/out`, so switching
flavors never needs a `clean`. Every native flavor folds the bake's binaryen
into `librive.a`, and the wasm and both flavors fold WAMR in as well.

The Dart side follows the library through the `RIVE_SCRIPTING` define, read
once as `riveScriptingFlavor` in `rive_native` and defaulting to `luau`. Every
Luau only or wasm only code path branches on it, so the unused backend is tree
shaken and its bindings are never looked up. Build the editor with the define
matching the library. The editor's `run.sh`, local and UAT launch configs and
web builds pass `both`; a `wasm` library needs both sides set:

```bash
cd packages/rive_native/native && ./build.sh --scripting_vm=wasm release
cd packages/editor && flutter run -d macos --dart-define=RIVE_SCRIPTING=wasm
```

Exports bake AnimaScript scripts into one wasm module per file in the
exporting process, written unsigned as the `scripts_as` module asset ahead
of the scripts it serves. Every flavor carries the bake and rasc's std, so a
Luau only library, such as the one peon_worker exports with, bakes AnimaScript
too. Only Luau and WGSL reach the signer, so the scripts compile worker needs
neither the library flavor nor rasc's std tree.

For web: `./build.sh wasm release` then
`flutter build web --dart-define=RIVE_ENVIRONMENT=development --dart-define=RIVE_SCRIPTING=both`.
WAMR has no emscripten platform layer, so the browser lane leaves it out and
runs script modules on the browser's own wasm engine.

With `both`, each file runs on the VM its backboard picks, and the
`ENABLE_WASM_SCRIPTING` feature flag gates choosing the wasm VM and porting to
it. Desktop and web builds ship `both`, with the flag on in UAT and development
and off in early access and prod. AnimaScript sources bake through rasc, whose
std tree the editor finds in a repo checkout or through `RIVE_RASC_STD`.

---

## Testing

Shared libraries are included in the download/build process. If you've done `flutter run` on the native platform, the libraries should already be available.

Otherwise, manually download the prebuilt libraries by doing:

```bash
dart run rive_native:setup --verbose --clean --platform macos
```

Specify the desired `--platform`, options are `macos`, `windows`, and `linux`.

Now you can run `flutter test`.

Optionally build the libraries if desired:

```bash
dart run rive_native:setup --verbose --clean --build --platform macos
```

If you encounter issues using `rive_native` in your tests, please reach out to us for assistance.

## Support

- Reach out to us on our [Community](https://community.rive.app/feed)
- File an issue on the [Rive Flutter repository](https://github.com/rive-app/rive-flutter/issues)
