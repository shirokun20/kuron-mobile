// Canonical JNIgen binding generator for `kuron_native` (Fase 0).
//
// Generates tracked bindings at `lib/src/jni/kuron_jni_bindings.dart` from
// the compiled plugin JAR — no `jnigen.yaml`, no deprecated YAML path.
//
// Prerequisites (from the repo root `nhasixapp`):
//   1. `fvm flutter pub get` (workspace resolution, pulls in `jnigen`)
//   2. `cd android && ./gradlew :kuron_native:bundleLibCompileToJarDebug`
//      (rebuild the JAR whenever a bound Kotlin signature changes)
// Then run from `packages/kuron_native`:
//   `fvm dart run tool/jnigen.dart`
//
// (Dev-only tool: ships no runtime code, adds no app size.)

import 'dart:io';

import 'package:jnigen/jnigen.dart';

/// Plugin classes bound via JNI. Keep this list minimal: only the `jni`
/// facade package is bound; everything else stays on the MethodChannel.
const _boundClasses = <String>[
  'id.nhasix.kuron_native.kuron_native.jni.JniBridge',
];

/// Compile SDK pinned in `packages/kuron_native/android/build.gradle`.
const _androidApi = 37;

Future<void> main() async {
  final packageRoot = File(Platform.script.toFilePath()).parent.parent;
  final repoRoot = Directory(
    '${packageRoot.path}${Platform.pathSeparator}..${Platform.pathSeparator}..',
  );

  final jar = File(
    '${repoRoot.path}${Platform.pathSeparator}build${Platform.pathSeparator}kuron_native'
    '${Platform.pathSeparator}intermediates${Platform.pathSeparator}compile_library_classes_jar'
    '${Platform.pathSeparator}debug${Platform.pathSeparator}bundleLibCompileToJarDebug'
    '${Platform.pathSeparator}classes.jar',
  );
  if (!jar.existsSync()) {
    stderr.writeln(
      'Plugin classes JAR missing: ${jar.path}\n'
      'Build it first: cd android && ./gradlew :kuron_native:bundleLibCompileToJarDebug',
    );
    exit(2);
  }

  final sdkDir = _resolveSdkDir(repoRoot);
  final androidJar = File(
    '$sdkDir${Platform.pathSeparator}platforms${Platform.pathSeparator}android-$_androidApi${Platform.pathSeparator}android.jar',
  );
  if (!androidJar.existsSync()) {
    stderr.writeln(
      'android.jar for API $_androidApi missing: ${androidJar.path}\n'
      'Install "Android $_androidApi" platform via the SDK manager.',
    );
    exit(2);
  }

  final output = File(
    '${packageRoot.path}${Platform.pathSeparator}lib${Platform.pathSeparator}src'
    '${Platform.pathSeparator}jni${Platform.pathSeparator}kuron_jni_bindings.dart',
  );

  final config = JniGenerator(
    input: Input(
      classes: _boundClasses,
      classPath: [Uri.file(jar.path)],
      // ASM reads the compiled JAR above; no java/kotlin sources needed.
      backend: SummarizerBackend.asm,
      androidSdk: AndroidSdk(
        versions: [_androidApi],
        sdkRoot: Uri.directory(sdkDir),
      ),
    ),
    output: Output(
      dart: DartOutput(
        path: Uri.file(output.path),
        structure: OutputStructure.singleFile,
      ),
    ),
  );

  stdout.writeln('Generating ${output.path} ...');
  await config.generate();
  stdout.writeln('Done.');
}

/// Reads `sdk.dir` from `<repo>/android/local.properties`, falling back to
/// `ANDROID_SDK_ROOT`. Throws a clear error when neither is set.
String _resolveSdkDir(Directory repoRoot) {
  final localProps = File(
    '${repoRoot.path}${Platform.pathSeparator}android${Platform.pathSeparator}local.properties',
  );
  if (localProps.existsSync()) {
    for (final line in localProps.readAsLinesSync()) {
      const prefix = 'sdk.dir=';
      if (line.startsWith(prefix)) {
        final dir = line.substring(prefix.length).trim();
        if (dir.isNotEmpty) return dir;
      }
    }
  }
  final env = Platform.environment['ANDROID_SDK_ROOT'];
  if (env != null && env.isNotEmpty) return env;
  stderr.writeln(
    'Android SDK not found: no sdk.dir in android/local.properties '
    'and ANDROID_SDK_ROOT is unset.',
  );
  exit(2);
}
