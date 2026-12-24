// ignore_for_file: avoid_print, depend_on_referenced_packages

import 'dart:io';
import 'dart:convert';

import 'dart:async';
import 'package:archive/archive_io.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;
import 'package:http/http.dart' as http;
import 'package:args/args.dart';

const packageName = 'rive_native';

// Flags
const flagBuild = 'build';
const flagClean = 'clean';
const flagVerbose = 'verbose';
const flagPlatform = 'platform';

/// Platforms this script manages libraries for.
///
/// Web is deliberately absent: on web `rive_native` loads its WebAssembly
/// module at runtime from a CDN, so there is nothing to download or place in
/// the package.
enum TargetPlatform {
  android,
  ios,
  macos,
  windows,
  linux,
}

// Global state
bool verboseDebugEnabled = false;

ArgParser createArgParser() => ArgParser()
  ..addFlag(flagBuild,
      negatable: false,
      abbr: 'b',
      help: 'Build libraries instead of downloading')
  ..addFlag(flagClean,
      negatable: false, abbr: 'c', help: 'Clean the provided platforms')
  ..addFlag(flagVerbose,
      negatable: false, abbr: 'v', help: 'Enable verbose logging')
  ..addFlag('help',
      negatable: false, abbr: 'h', help: 'Display this help message')
  ..addMultiOption(flagPlatform,
      allowed: TargetPlatform.values.map((p) => p.name),
      abbr: 'p',
      help:
          'Target platforms to setup (${TargetPlatform.values.map((p) => p.name).join(", ")})');

void main(List<String> arguments) async {
  exitCode = 0; // Presume success

  final parser = createArgParser();

  ArgResults results;
  try {
    results = parser.parse(arguments);
  } on FormatException catch (e) {
    Print.error(e.message);
    Print.standard('', showPackage: false);
    Print.standard(parser.usage, showPackage: false);
    exit(1);
  }

  // List of package paths that should not run this setup
  const excludedPaths = [
    'rive/packages/editor',
    'rive/packages/mirror',
    // Add more paths here as needed
  ];
  // Normalize path by removing trailing slashes for consistent matching
  final currentPath = Directory.current.path.replaceAll(RegExp(r'[/\\]+$'), '');
  if (excludedPaths.any((p) => currentPath.endsWith(p))) {
    Print.standard(
      '''Exiting: `rive_native` setup.dart won't run from excluded local packages. Build `rive_native` from the `rive_native/native` directory for local development.''',
      color: Print.green,
      showPackage: false,
    );
    exit(0);
  }

  if (results['help']) {
    Print.standard(
      '\nRive Native Setup Tool\n',
      color: Print.green,
      showPackage: false,
    );
    Print.standard(parser.usage, showPackage: false);
    Print.standard('\nDownload example (comma separated platforms):',
        showPackage: false);
    Print.standard(
        '    dart run rive_native:setup --verbose --clean -p ios,macos',
        color: Print.blue,
        showPackage: false);
    Print.standard('\nBuild example (comma separated platforms):',
        showPackage: false);
    Print.standard(
        '    dart run rive_native:setup --build --verbose --clean -p android,windows',
        color: Print.blue,
        showPackage: false);
    Print.standard('', showPackage: false);

    exit(0);
  }

  Print.standard('Starting Rive Native Setup...\n');

  verboseDebugEnabled = results.flag(flagVerbose);

  try {
    final riveSetup = RiveSetup(
      packagePath: findPackageLocation(),
      flutterAppRoot: findFlutterAppRoot(),
      platforms: results
          .multiOption(flagPlatform)
          .map((p) => TargetPlatform.values.byName(p))
          .toList(),
      buildLibraries: results.flag(flagBuild),
      cleanEnabled: results.flag(flagClean),
    );
    await riveSetup.init();
  } on Exception catch (e, st) {
    Print.error(e.toString());
    Print.error(st.toString());
    exit(1);
  }
}

TargetPlatform get runningPlatform {
  if (Platform.isMacOS) {
    return TargetPlatform.macos;
  } else if (Platform.isWindows) {
    return TargetPlatform.windows;
  } else if (Platform.isLinux) {
    return TargetPlatform.linux;
  }
  throw Exception('$packageName current operating system is not supported');
}

/// Extract [zipFilePath] into [destinationPath].
///
/// Extracts in-process: `powershell Expand-Archive` re-parses its arguments
/// as a script and splits any path containing a space, and `unzip` is not
/// installed on every Linux image.
/// See: https://github.com/rive-app/rive-flutter/issues/647
///
/// On failure the files it extracted are removed: Android's Gradle task skips
/// setup once any library is in place, so a partial extraction would ship.
Future<void> unzipFile(String zipFilePath, String destinationPath) async {
  // Recorded before extracting: extraction clears the entries, and archive
  // releases skip a damaged entry or swallow its write failure without throwing.
  var expected = <String, int>{};
  File extracted(String name) =>
      File(path.join(destinationPath, path.normalize(name)));
  try {
    final archive =
        ZipDecoder().decodeBytes(await File(zipFilePath).readAsBytes());
    expected = {
      for (final entry in archive.files)
        if (entry.isFile && !entry.isSymbolicLink) entry.name: entry.size
    };
    await extractArchiveToDisk(archive, destinationPath);

    for (final MapEntry(key: name, value: expectedSize) in expected.entries) {
      final file = extracted(name);
      final size = await file.exists() ? await file.length() : null;
      if (size != expectedSize) {
        throw Exception('$name did not extract completely '
            '(expected $expectedSize bytes, found ${size ?? 'nothing'})');
      }
    }
  } catch (e) {
    for (final name in expected.keys) {
      try {
        await extracted(name).delete();
      } on FileSystemException {
        // Not written, or held open; the original failure is what matters.
      }
    }
    if (e is Exception) {
      throw Exception('Failed to unzip the file: $e');
    }
    rethrow;
  }
}

/// Locate the `rive_native` package from the package config of the app in the
/// current directory.
String findPackageLocation() {
  // Assumed package root
  var root = Directory.current.uri;

  // Resolved package location running from build scripts
  if (root.path.endsWith('/macos/Pods/') || root.path.endsWith('/ios/Pods/')) {
    root = root.resolve('../..');
  }

  final pubspecFile = File.fromUri(root.resolve('pubspec.yaml'));
  if (pubspecFile.existsSync()) {
    // Check if the pubspec.yaml contains a workspace resolution
    final pubspecContent = pubspecFile.readAsStringSync();
    if (pubspecContent.contains('resolution: workspace')) {
      // The dart running this script: `dart` on PATH may be missing or another
      // SDK's.
      final workspacePackagesOutput = Process.runSync(
        Platform.resolvedExecutable,
        ['pub', 'workspace', 'list'],
        workingDirectory: root.toFilePath(),
      ).stdout.toString();
      final lines = workspacePackagesOutput.split('\n');
      if (lines.length > 1) {
        final tokens = lines[1]
            .split(RegExp(r'\s+'))
            .where((token) => token.isNotEmpty)
            .toList();
        if (tokens.length > 1) {
          final firstPackagePath = tokens[1];
          root = root.resolveUri(Uri.directory(firstPackagePath));
        } else {
          Print.error('Unable to parse workspace package path.');
        }
      } else {
        Print.error('Workspace yaml file not formated correctly.');
      }
      Print.verbose(
          'Workspace project root detected. Building $packageName with adjusted project root in:');
    } else {
      Print.verbose('Building $packageName with assumed project root in:');
    }
  } else {
    Print.error('Pubspec.yaml not found. Please run from the package root.');
  }
  Print.verbose('${root.toFilePath()}\n');

  final packageConfigFile =
      File.fromUri(root.resolve('.dart_tool/package_config.json'));

  if (!packageConfigFile.existsSync()) {
    throw Exception('Package config file not found.');
  }

  Map<String, dynamic> packageConfig;
  try {
    packageConfig = json.decode(packageConfigFile.readAsStringSync());
  } on FileSystemException {
    const errorMessage = '''
Missing .dart_tool/package_config.json
Run `flutter pub get` first.
      ''';
    throw Exception(errorMessage);
  } on FormatException {
    const message = '''
Invalid .dart_tool/package_config.json
Run `flutter pub get` first.
''';
    throw Exception(message);
  }

  final pkg = (packageConfig['packages'] ?? []).firstWhere(
    (e) => e['name'] == packageName,
    orElse: () => null,
  );
  if (pkg == null) {
    throw Exception('dependency on package:$packageName is required');
  }
  final packageRoot = packageConfigFile.uri.resolve(pkg['rootUri'] ?? '');
  Print.verbose('Using package:$packageName from ${packageRoot.toFilePath()}');

  return packageRoot.toFilePath();
}

/// Walk up from the current directory to the Flutter app consuming
/// `rive_native`.
String findFlutterAppRoot() {
  // Start from current directory and walk up to find Flutter app root
  var currentDir = Directory.current;

  while (currentDir.path != currentDir.parent.path) {
    final pubspecFile = File('${currentDir.path}/pubspec.yaml');
    if (pubspecFile.existsSync()) {
      final pubspecContent = pubspecFile.readAsStringSync();
      // Check if this is a Flutter app (not just a package)
      if (pubspecContent.contains('flutter:') &&
          !pubspecContent.contains('resolution: workspace')) {
        Print.verbose('Found Flutter app root at: ${currentDir.path}');
        return currentDir.path;
      }
    }
    currentDir = currentDir.parent;
  }

  // If we can't find a Flutter app root, use current directory
  Print.verbose(
      'Using current directory as Flutter app root: ${Directory.current.path}');
  return Directory.current.path;
}

class RiveSetup {
  /// List of platforms to setup
  final List<TargetPlatform> platforms;

  /// Clean the provided [platforms]
  final bool cleanEnabled;

  /// Build the libraries instead of downloading
  final bool buildLibraries;

  final String _packagePath;
  final String _flutterAppRoot;

  /// Setup Rive Native in a new environment where the Rive binaries have not
  /// been built or donwloaded. This only needs to be called once. However,
  /// it can be called multiple times to rebuild/redownload.
  ///
  /// - [packagePath] is the `rive_native` package, [flutterAppRoot] the app
  ///   consuming it (see [findPackageLocation] and [findFlutterAppRoot]).
  /// - Provide list of [platforms] to setup, or none for the host platform.
  /// - Set [cleanEnabled] to `true` to clean the provided platform.
  /// - Set [buildLibraries] to `true` to build libraries instead of download.
  RiveSetup({
    required String packagePath,
    required String flutterAppRoot,
    required List<TargetPlatform> platforms,
    this.cleanEnabled = false,
    this.buildLibraries = false,
  })  : _packagePath = packagePath,
        _flutterAppRoot = flutterAppRoot,
        platforms = platforms.isEmpty ? [runningPlatform] : platforms;

  Future<void> init() async {
    if (cleanEnabled) {
      List<Future<void>> cleanFutures = [];
      for (final platform in platforms) {
        cleanFutures.add(_clean(platform));
      }
      await Future.wait(cleanFutures);
    }

    for (final platform in platforms) {
      if (!cleanEnabled && await _isSetUp(platform)) {
        Print.standard(
            '$packageName libraries already present for ${platform.name}. Not building/downloading libraries.',
            color: Print.yellow);
        Print.standard('', color: Print.yellow);
        Print.standard('To force a rebuild/download, run with `--clean`',
            color: Print.yellow);
        // `flutter clean` wipes the app's copy of downloaded libraries while
        // the marker survives, so restore it for `flutter test`.
        if (await _downloadMarkerFile(platform).exists()) {
          await _copySharedLibrariesToFlutterApp(platform,
              onlyIfMissing: true);
        }
        continue;
      }

      Print.verbose(
          '''Initializing Rive Native for $platform. This may take some time the first time it is run.''');

      if (buildLibraries) {
        await buildBinaries(platform);
      } else {
        await downloadBinaries(platform);
      }

      // Copy macOS/Windows/Linux libraries to Flutter app's build directory
      // These are used for running flutter tests.
      await _copySharedLibrariesToFlutterApp(platform);
    }

    Print.standard(
        'Setup complete. You can now use Rive Native in your project.',
        color: Print.green);
  }

  Future<void> _clean(TargetPlatform platform) async {
    Print.standard('Cleaning $packageName ${platform.name}', color: Print.cyan);

    if (await _downloadMarkerFile(platform).exists()) {
      await _downloadMarkerFile(platform).delete();
    }

    if (await _developerMarkerFile(platform).exists()) {
      await _developerMarkerFile(platform).delete();
    }

    if (await destinationDirectory(platform).exists()) {
      await destinationDirectory(platform).delete(recursive: true);
    }
  }

  /// Overridden in tests to record which platforms the loop reaches.
  @visibleForTesting
  Future<void> buildBinaries(TargetPlatform platform) async {
    Print.standard('Building $packageName ${platform.name}');
    _renameShaderMakefile();

    try {
      _validatePlatformBuild(platform);
      await _runBuildScript(platform);
      await _markComplete(platform);
    } on Exception catch (e, st) {
      Print.error(e.toString());
      Print.error(st.toString());
      exit(1);
    }
  }

  /// Rename the runtime shader makefile to the correct name.
  ///
  /// Pub publishing is stripping out this particular makefile when
  /// named `shaders/Makefile`.
  ///
  /// Before publishing, we rename it to `shaders/Makefile.rive` so that
  /// it is not stripped out. When running the build script, we rename it back
  /// to `shaders/Makefile` so that it can be used by the build scripts.
  void _renameShaderMakefile() {
    final shadersDir = Directory('$_packagePath/runtime/renderer/src/shaders');
    if (!shadersDir.existsSync()) {
      Print.error('Shaders directory not found at ${shadersDir.path}');
      // exit(1); // Not force exiting, just returning. Things may still work.
      return;
    }
    final shaderMakeFile = File('${shadersDir.path}/Makefile');
    if (!shaderMakeFile.existsSync()) {
      Print.standard(
          'Shader Makefile not found at ${shaderMakeFile.path}. Renaming from Makefile.rive');
      final renamedFile = File('${shadersDir.path}/Makefile.rive');
      if (renamedFile.existsSync()) {
        Print.standard(
            'Renaming Makefile.rive to Makefile at ${shaderMakeFile.path}');
        renamedFile.renameSync(shaderMakeFile.path);
      } else {
        Print.error(
            'Makefile.rive not found at ${renamedFile.path}. Cannot rename.');
        // exit(1);  // Not force exiting, just returning. Things may still work.
        return;
      }
    } else {
      Print.standard(
          'Shader Makefile already exists at ${shaderMakeFile.path}. No need to rename.');
    }
  }

  void _validatePlatformBuild(TargetPlatform platform) {
    switch (platform) {
      case TargetPlatform.macos:
        if (!Platform.isMacOS) {
          throw Exception('You can only build for macOS on macOS');
        }
      case TargetPlatform.ios:
        if (!Platform.isMacOS) {
          throw Exception('You can only build for iOS on macOS');
        }
      case TargetPlatform.linux:
        if (!Platform.isLinux) {
          throw Exception('You can only build for Linux on Linux');
        }
      case TargetPlatform.windows:
        if (!Platform.isWindows) {
          throw Exception('You can only build for Windows on Windows');
        }
      // Can build android on any OS
      case TargetPlatform.android:
    }
  }

  Future<void> _runBuildScript(TargetPlatform platform) async {
    Print.verbose('Running build script for ${platform.name}');
    const String setup = 'cd native';
    final clean = cleanEnabled ? 'clean' : '';

    List<String> buildCommands = [];

    var flags = "flutter-runtime $clean";

    switch (platform) {
      case TargetPlatform.macos:
        buildCommands.add('$setup && ./build.sh release $flags');
        buildCommands.add('$setup && ./build.sh shared $flags');
        break;
      case TargetPlatform.ios:
        buildCommands.add('$setup && ./build.sh release ios $flags');
        buildCommands.add('$setup && ./build.sh release ios emulator $flags');
        break;
      case TargetPlatform.windows:
        buildCommands.add('$setup && ./build.sh $flags');
        buildCommands.add('$setup && ./build.sh release $flags');
      case TargetPlatform.linux:
        buildCommands.add('$setup && ./build.sh release $flags');
        buildCommands.add('$setup && ./build.sh shared $flags');
      case TargetPlatform.android:
        buildCommands.add('$setup && ./build.sh release android $flags');
    }

    Print.verbose('Running build commands for ...');
    for (final command in buildCommands) {
      Print.verbose(command);
    }
    Print.standard('');
    Print.standard('This may take some time.');

    for (final command in buildCommands) {
      final process = await Process.start(
        'bash',
        ['-c', command],
        workingDirectory: _packagePath,
      );

      process.stdout.transform(utf8.decoder).listen((data) {
        if (verboseDebugEnabled) {
          stdout.write(data);
        }
      });

      process.stderr.transform(utf8.decoder).listen((data) {
        stderr.write(data);
      });

      // Wait for the process to complete
      final exitCode = await process.exitCode;
      if (exitCode != 0) {
        throw Exception('Failed to run build script. Exit code: $exitCode');
      }
    }
  }

  /// Overridden in tests to record which platforms the loop reaches.
  @visibleForTesting
  Future<void> downloadBinaries(TargetPlatform platform) async {
    final versionFile = File('$_packagePath/version.txt');
    if (!versionFile.existsSync()) {
      throw Exception('$packageName version file not found.');
    }
    final version = (await versionFile.readAsString()).trim();

    final encodedVersion = Uri.encodeComponent(version);
    final encodedPlatform = Uri.encodeComponent(platform.name);
    final zipUrl =
        'https://rive-flutter-artifacts.rive.app/rive_native_versions/$encodedVersion/rive_native_artifacts_$encodedPlatform.zip';
    Print.standard(
        'Downloading "${platform.name}" libraries for version "$version"',
        color: Print.cyan);
    Print.verbose('URL: $zipUrl');

    final hashJsonFile = File('$_packagePath/hash.txt');
    if (!hashJsonFile.existsSync()) {
      throw Exception('Hash file not found.');
    }
    final hashJson = json.decode(await hashJsonFile.readAsString());
    final expectedHash = hashJson[platform.name];

    if (expectedHash == null) {
      throw Exception(
          'Hash for platform ${platform.name} not found in hash.txt.');
    }

    Directory destinationDir = destinationDirectory(platform);

    // Use a unique temp directory per run so concurrent CI jobs (or multiple
    // setup invocations) do not overwrite or delete each other's zip file.
    // See: https://github.com/rive-app/rive-flutter/issues/609
    final tempDir = await Directory.systemTemp.createTemp('rive_native_');
    Print.verbose('Using temporary directory: ${tempDir.path}');
    try {
      final zipFile = File('${tempDir.path}/file.zip');
      final zipResponse = await http.get(Uri.parse(zipUrl));
      await zipFile.writeAsBytes(zipResponse.bodyBytes);

      // Compute and verify hashes
      final computedHash = await _calculateShaSum(zipFile.path);
      if (computedHash != expectedHash.trim()) {
        throw Exception('Hash verification failed. Exiting script.');
      }

      await destinationDir.create(recursive: true);
      await unzipFile(zipFile.path, destinationDir.path);

      await _markComplete(platform);
    } finally {
      await tempDir.delete(recursive: true);
    }

    Print.standard(
        'Downloaded and unzipped "${platform.name}" libraries for version "$version"',
        color: Print.green);
  }

  /// Mark setup as complete
  Future<void> _markComplete(TargetPlatform platform) async {
    final name = platform.name;
    final setupCompleteMarker =
        File('$_packagePath/$name/rive_marker_${name}_setup_complete');
    await setupCompleteMarker.create();
  }

  Future<String> _calculateShaSum(String filePath,
      {int algorithm = 512}) async {
    ProcessResult result;

    if (Platform.isWindows) {
      String algoFlag;
      switch (algorithm) {
        case 256:
          algoFlag = 'SHA256';
          break;
        case 512:
          algoFlag = 'SHA512';
          break;
        default:
          throw UnsupportedError(
              'Algorithm not supported on Windows: SHA-$algorithm');
      }
      result = await Process.run('CertUtil', ['-hashfile', filePath, algoFlag]);
      if (result.exitCode != 0) {
        throw Exception(
            'Failed to calculate SHA checksum on Windows: ${result.stderr}');
      }
      // The output is in the form:
      // SHA<algo> hash of filePath:
      // <checksum>
      // CertUtil: -hashfile command completed successfully.
      // We need to extract the checksum from the second line of the output.
      String checksum = result.stdout.toString().split('\n')[1].trim();
      return checksum;
    } else {
      result = await Process.run('shasum', ['-a', '$algorithm', filePath]);
      if (result.exitCode != 0) {
        throw Exception(
            'Failed to calculate SHA checksum on Unix-like systems: ${result.stderr}');
      }
      String checksum = result.stdout.toString().split(' ').first.trim();
      return checksum;
    }
  }

  File _developerMarkerFile(TargetPlatform platform) {
    final name = platform.name;
    return File('$_packagePath/$name/rive_marker_${name}_development');
  }

  File _downloadMarkerFile(TargetPlatform platform) {
    final name = platform.name;
    return File('$_packagePath/$name/rive_marker_${name}_setup_complete');
  }

  /// Whether [platform] needs nothing fetched: a development build, or a
  /// completed setup whose libraries are still in the package. A marker left
  /// without libraries is deleted, so an interrupted re-download is retried.
  Future<bool> _isSetUp(TargetPlatform platform) async {
    if (await _developerMarkerFile(platform).exists()) {
      return true;
    }
    final marker = _downloadMarkerFile(platform);
    if (!await marker.exists()) {
      return false;
    }
    final libraries = destinationDirectory(platform);
    if (await libraries.exists() &&
        await libraries.list(recursive: true).any((e) => e is File)) {
      return true;
    }
    Print.standard(
        '$packageName setup marker found for ${platform.name}, but no '
        'libraries in ${libraries.path}. Setting up again.',
        color: Print.yellow);
    try {
      await marker.delete();
    } on PathNotFoundException {
      // Another setup run on this package removed it first.
    }
    return false;
  }

  /// Where the libraries for [platform] live inside the package.
  ///
  /// Exhaustive over [TargetPlatform] so adding a platform is a compile error
  /// rather than a throw partway through a setup run.
  @visibleForTesting
  Directory destinationDirectory(TargetPlatform platform) {
    String packagePath =
        _packagePath.endsWith('/') || _packagePath.endsWith('\\')
            ? _packagePath.substring(0, _packagePath.length - 1)
            : _packagePath;

    return Directory(switch (platform) {
      TargetPlatform.macos => '$packagePath/native/build/macosx/bin/',
      TargetPlatform.windows => '$packagePath/windows/bin/',
      TargetPlatform.linux => '$packagePath/linux/bin/',
      TargetPlatform.ios => '$packagePath/native/build/iphoneos/bin/',
      TargetPlatform.android => '$packagePath/android/src/main/jniLibs/',
    });
  }

  /// Copy the libraries for [platform] into the Flutter app's build directory,
  /// where `flutter test` loads them from.
  ///
  /// Set [onlyIfMissing] to leave an existing copy alone - the libraries are
  /// large, and re-copying them briefly leaves the app with none.
  Future<void> _copySharedLibrariesToFlutterApp(
    TargetPlatform platform, {
    bool onlyIfMissing = false,
  }) async {
    // iOS and Android are not used for running Flutter tests, so their
    // libraries are never copied out of the package.
    final targetName = switch (platform) {
      TargetPlatform.macos => 'macosx',
      TargetPlatform.windows => 'windows',
      TargetPlatform.linux => 'linux',
      TargetPlatform.ios || TargetPlatform.android => null,
    };
    if (targetName == null) {
      return;
    }

    final targetDir = Directory(
        '$_flutterAppRoot/build/rive_native/native/build/$targetName/bin/');
    if (onlyIfMissing && await targetDir.exists()) {
      Print.verbose('Libraries already in the app build directory: '
          '${targetDir.path}');
      return;
    }

    final sourceDir = destinationDirectory(platform);
    if (!await sourceDir.exists()) {
      Print.error('Source directory does not exist: ${sourceDir.path}');
      return;
    }

    if (await targetDir.exists()) {
      Print.verbose('Removing existing target directory: ${targetDir.path}');
      await targetDir.delete(recursive: true);
    }

    Print.verbose('Creating target directory: ${targetDir.path}');
    await targetDir.create(recursive: true);

    Print.standard(
        'Copying ${platform.name} libraries to Flutter app build directory',
        color: Print.cyan);

    await _copyDirectory(sourceDir, targetDir);

    Print.verbose(
        'Successfully copied ${platform.name} libraries to: ${targetDir.path}');
  }

  Future<void> _copyDirectory(Directory source, Directory destination) async {
    if (!await destination.exists()) {
      await destination.create(recursive: true);
    }

    await for (final entity in source.list(recursive: false)) {
      final newPath = path.join(destination.path, path.basename(entity.path));
      if (entity is File) {
        await entity.copy(newPath);
      } else if (entity is Directory) {
        await _copyDirectory(entity, Directory(newPath));
      }
    }
  }
}

abstract class Print {
  // ANSI Color Codes
  static const _reset = '\x1B[0m';
  static const _red = '\x1B[31m';
  static const _white = '\x1B[37m';

  // Optional colors for standard print
  static const none = '';
  static const cyan = '\x1B[36m';
  static const yellow = '\x1B[33m';
  static const green = '\x1B[32m';
  static const blue = '\x1B[34m';
  static const magenta = '\x1B[35m';

  static bool get _supportsColor {
    if (stdout.hasTerminal) {
      return stdout.supportsAnsiEscapes;
    }
    return false;
  }

  static String _withColor(String message, String color) {
    if (_supportsColor && color.isNotEmpty) {
      return '$color$message$_reset';
    }
    return message;
  }

  static void verbose(String message) {
    if (verboseDebugEnabled) {
      standard(message, color: _white);
    }
  }

  static void standard(String message,
      {String color = '', bool showPackage = true}) {
    final prefix = showPackage ? '[$packageName]   ' : '';
    print(_withColor('$prefix$message', color));
  }

  static void error(String message) {
    standard(message, color: _red);
  }
}
