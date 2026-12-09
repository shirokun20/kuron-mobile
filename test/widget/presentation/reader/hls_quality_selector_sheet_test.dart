import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nhasixapp/core/services/hls_download_service.dart';
import 'package:nhasixapp/domain/services/hls_master_playlist_parser.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/reader/hls_quality_selector_sheet.dart';

HlsQuality quality(HlsCodecFamily codec, int height, int bytes) => (
  variant: (
    uri: Uri.parse('https://example.com/${codec.name}/$height.m3u8'),
    audioUri: null,
    codec: codec,
    height: height,
    bandwidth: null,
  ),
  estimatedBytes: bytes,
);

Widget app(List<HlsQuality> qualities, {required bool cellular}) => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: Scaffold(
    body: HlsQualitySelectorSheet(qualities: qualities, cellular: cellular),
  ),
);

void main() {
  testWidgets(
    '720p H.264 starts selected and warns only for large cellular selection',
    (tester) async {
      await tester.pumpWidget(
        app([
          quality(HlsCodecFamily.h264, 1080, 2000000000),
          quality(HlsCodecFamily.h264, 720, 1500000000),
          quality(HlsCodecFamily.av1, 720, 1000000000),
        ], cellular: true),
      );
      await tester.pumpAndSettle();

      final radios = tester.widget<RadioGroup<HlsQuality>>(
        find.byType(RadioGroup<HlsQuality>),
      );
      expect(radios.groupValue?.variant.height, 720);
      expect(radios.groupValue?.variant.codec, HlsCodecFamily.h264);
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);

      await tester.tap(find.text('Data saver AV1'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    },
  );

  testWidgets('falls back to 480p AV1 and omits the warning on Wi-Fi', (
    tester,
  ) async {
    await tester.pumpWidget(
      app([
        quality(HlsCodecFamily.av1, 480, 1500000000),
        quality(HlsCodecFamily.av1, 1080, 2700000000),
      ], cellular: false),
    );
    await tester.pumpAndSettle();
    final radios = tester.widget<RadioGroup<HlsQuality>>(
      find.byType(RadioGroup<HlsQuality>),
    );
    expect(radios.groupValue?.variant.height, 480);
    expect(find.text('Compatible H.264'), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
  });
}
