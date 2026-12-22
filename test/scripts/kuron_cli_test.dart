// KURON CLI runner tests: direct mode never hangs, help/version exit 0,
// no-arg non-TTY exits 1 without prompting.
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../../scripts/kuron.dart' as kuron;

const _cli = 'scripts/kuron.dart';

Future<ProcessResult> _run(List<String> args, {Map<String, String>? env}) {
  final extra = <String, String>{};
  if (env != null) extra.addAll(env);
  return Process.run(
    'fvm',
    ['dart', _cli, ...args],
    environment: {...Platform.environment, ...extra},
  );
}

String _fakeAdbPath = '';
String _fakeDevices = '';

Future<ProcessResult> _runFake(List<String> args) => Process.run(
  'fvm',
  ['dart', _cli, ...args],
  environment: {
    ...Platform.environment,
    'KURON_ADB': _fakeAdbPath,
    'KURON_FAKE_DEVICES': _fakeDevices,
  },
);

void main() {
  test('help exits 0 and shows KURON brand', () async {
    final r = await _run(['help']);
    expect(r.exitCode, 0);
    expect(r.stdout as String, contains('Kuron Utility Runner & Optimizer'));
    expect(r.stdout as String, contains('build'));
  });

  test('version exits 0 with KURON name', () async {
    final r = await _run(['version']);
    expect(r.exitCode, 0);
    expect(r.stdout as String, contains('KURON v1.1.0'));
  });

  test('unknown command exits 1', () async {
    final r = await _run(['ngawur']);
    expect(r.exitCode, 1);
  });

  test('no-arg in CI exits 1 without hanging (direct mode)', () async {
    final r = await _run(
      [],
      env: {'CI': 'true'},
    ).timeout(const Duration(seconds: 60));
    expect(r.exitCode, 1);
    expect(r.stdout as String, contains('Usage:'));
  });

  group('parseAdbDevices', () {
    const sample = '''
List of devices attached
R58M1234567 device product:a52xq model:SM_A525F device:a52xq transport_id:3
192.168.0.6:5555 device product:duchamp_global model:2311DRK48G device:duchamp transport_id:1
emulator-5554 offline transport_id:2
X123 unauthorized transport_id:4

''';

    test('parses model/serial/transport, strictly filters usable', () {
      final all = kuron.parseAdbDevices(sample);
      expect(all, hasLength(4));
      final usable = all.where((d) => d.isUsable).toList();
      expect(usable, hasLength(2));
      expect(
        kuron.formatAdbDevice(usable[0]),
        contains('SM_A525F · R58M1234567 · USB'),
      );
      expect(
        kuron.formatAdbDevice(usable[1]),
        contains('2311DRK48G · 192.168.0.6:5555 · Wi-Fi'),
      );
    });

    test('empty output → no devices', () {
      expect(kuron.parseAdbDevices('List of devices attached\n\n'), isEmpty);
    });
  });

  group('findBuiltApks', () {
    test('0 APKs → empty; multiple sorted newest-first, spaces kept', () async {
      final root = await Directory.systemTemp.createTemp('kuron_apks_');
      addTearDown(() => root.delete(recursive: true));
      expect(kuron.findBuiltApks(root.path), isEmpty);

      final flutterDir = Directory('${root.path}/build/app/outputs/flutter-apk')
        ..createSync(recursive: true);
      final outDir = Directory('${root.path}/apk-output')
        ..createSync(recursive: true);
      final older = File('${flutterDir.path}/app-prod-release.apk')
        ..writeAsBytesSync([1, 2, 3]);
      final newer = File('${outDir.path}/my app release.apk')
        ..writeAsBytesSync([1]);
      File('${outDir.path}/notes.txt').writeAsStringSync('x');
      older.setLastModifiedSync(DateTime(2026, 1, 1));
      newer.setLastModifiedSync(DateTime(2026, 6, 1));

      final found = kuron.findBuiltApks(root.path);
      expect(found.map((f) => f.uri.pathSegments.last), [
        'my app release.apk',
        'app-prod-release.apk',
      ]);
      expect(
        kuron.formatApk(newer),
        contains('my app release.apk · 1B · 2026-06-01'),
      );
    });
  });

  group('install e2e (fake adb via KURON_ADB)', () {
    Future<Directory> fakeAdb(String devicesOutput) async {
      final dir = await Directory.systemTemp.createTemp('kuron_fake_adb_');
      addTearDown(() => dir.delete(recursive: true));
      final script = File('${dir.path}/adb')
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'if [ "\$1" = "devices" ]; then printf \'%s\\n\' "\$KURON_FAKE_DEVICES"; '
          'elif [ "\$1" = "-s" ]; then echo "FAKE-INSTALL \$@"; '
          'else echo "unexpected: \$@" >&2; exit 9; fi\n',
        );
      await Process.run('chmod', ['+x', script.path]);
      _fakeDevices = devicesOutput;
      _fakeAdbPath = script.path;
      return dir;
    }

    test('--help exits 0 and mentions --device/--apk', () async {
      final r = await _run(['install', '--help']);
      expect(r.exitCode, 0);
      expect(r.stdout as String, contains('--device'));
      expect(r.stdout as String, contains('--apk'));
    });

    test('0 devices → exit 1 with clear message', () async {
      await fakeAdb('List of devices attached\n\n');
      final r = await _runFake(['install', '--dry-run']);
      expect(r.exitCode, 1);
      // fail() writes to stderr by CLI convention.
      expect('${r.stdout}${r.stderr}', contains('No usable Android device'));
    });

    test('1 device auto-select + APK path with spaces + --dry-run', () async {
      await fakeAdb(
        'List of devices attached\n'
        'R58M1234567 device product:a52xq model:SM_A525F device:a52xq transport_id:3\n\n',
      );
      final dir = await Directory.systemTemp.createTemp('kuron_apk_space_');
      addTearDown(() => dir.delete(recursive: true));
      final apk = File('${dir.path}/my app.apk')..writeAsBytesSync([1, 2]);
      final r = await _runFake(['install', '--apk', apk.path, '--dry-run']);
      expect(r.exitCode, 0, reason: '${r.stdout}\n${r.stderr}');
      expect(r.stdout as String, contains('install -r'));
      expect(r.stdout as String, contains("'${apk.path}'"));
      expect(r.stdout as String, contains('Dry run'));
      expect(r.stdout as String, isNot(contains('FAKE-INSTALL')));
    });

    test('multiple devices: numbered pick on stdin selects 2nd', () async {
      await fakeAdb(
        'List of devices attached\n'
        'AAA device product:p1 model:PhoneOne device:p1 transport_id:1\n'
        'BBB offline transport_id:2\n'
        'CCC device product:p2 model:PhoneTwo device:p2 transport_id:3\n\n',
      );
      final dir = await Directory.systemTemp.createTemp('kuron_apk_pick_');
      addTearDown(() => dir.delete(recursive: true));
      final apk = File('${dir.path}/app.apk')..writeAsBytesSync([1]);
      final proc = await Process.start(
        'fvm',
        ['dart', _cli, 'install', '--apk', apk.path, '--dry-run'],
        environment: {
          ...Platform.environment,
          'KURON_ADB': _fakeAdbPath,
          'KURON_FAKE_DEVICES': _fakeDevices,
        },
      );
      proc.stdin.write('2\n');
      await proc.stdin.close();
      final out = await proc.stdout.transform(utf8.decoder).join();
      final err = await proc.stderr.transform(utf8.decoder).join();
      expect(await proc.exitCode, 0, reason: '$out\n$err');
      expect(out, contains('PhoneTwo · CCC · USB'));
      expect(out, contains('-s CCC install -r'));
      expect(out, isNot(contains('BBB')));
    });

    test('--device unknown serial → exit 1', () async {
      await fakeAdb(
        'List of devices attached\n'
        'AAA device product:p1 model:PhoneOne device:p1 transport_id:1\n\n',
      );
      final r = await _runFake(['install', '--device', 'ZZZ', '--dry-run']);
      expect(r.exitCode, 1);
      expect(
        '${r.stdout}${r.stderr}',
        contains('--device "ZZZ" is not a usable'),
      );
    });
  });

  test('search usage exits 1 with mode list', () async {
    final r = await _run(['search']);
    expect(r.exitCode, 1);
    expect(r.stdout as String, contains('text | ast | audit'));
  });
}
