// Widget tests for the metadata slot in [VideoDetailView]: the full
// creator metadata section (Groups / Uploader / Uploaded) renders exactly
// once, and the legacy chips row no longer duplicates Groups or Uploaded.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/di/service_locator.dart' show getIt;
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/detail/state/detail_video_state.dart';
import 'package:nhasixapp/presentation/detail/widgets/detail_info_sections.dart';
import 'package:nhasixapp/presentation/detail/widgets/video_detail_view.dart';

Content _content() => Content(
  id: '123/some-dir',
  sourceId: 'somevideo',
  title: 'Some Video',
  coverUrl: 'https://cdn.example.com/cover.jpg',
  tags: const [
    Tag(id: 1, name: 'alice', type: 'uploader', count: 1),
  ],
  artists: const [],
  characters: const [],
  parodies: const [],
  groups: const ['Studio A'],
  language: 'en',
  pageCount: 1,
  imageUrls: const [],
  uploadDate: DateTime(2026, 1, 2),
  subTitle: 'A synopsis.',
);

Widget _metadataSection({required bool withUploader}) {
  return DetailMetadataSection(
    title: 'Information',
    items: [
      const DetailMetadataItem(
        label: 'Groups',
        value: 'Studio A',
        icon: Icons.group,
      ),
      if (withUploader)
        DetailMetadataItem(
          label: 'Uploader',
          value: 'alice',
          icon: Icons.upload_outlined,
          links: [
            DetailMetadataLink(
              text: 'alice',
              onTap: () {},
              type: 'uploader',
              resolveColor: (_) => Colors.black,
            ),
          ],
        ),
      const DetailMetadataItem(
        label: 'Uploaded',
        value: '2026-01-02',
        icon: Icons.schedule,
      ),
    ],
  );
}

Widget _pump({required bool withUploader}) {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: VideoDetailView(
        scrollController: controller,
        isOfflineMode: false,
        content: _content(),
        headerImageUrl: 'https://cdn.example.com/cover.jpg',
        videoState: const DetailVideoState(),
        onBack: () {},
        onGoOnline: () {},
        appBarActions: const [],
        onPlayCta: (_) {},
        onEpisodeTap: (_) {},
        onInspectEpisodeServers: (_) {},
        onToggleEpisodeSort: () {},
        onSelectServerIndex: (_) {},
        canDownload: false,
        metadataSection: _metadataSection(withUploader: withUploader),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    if (!getIt.isRegistered<Logger>()) {
      getIt.registerSingleton<Logger>(Logger(level: Level.off));
    }
  });

  testWidgets('renders metadata section once; no duplicate Groups/Uploaded chips', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(_pump(withUploader: true));
    await tester.pump();

    expect(find.byType(DetailMetadataSection), findsOneWidget);
    expect(find.text('Studio A'), findsOneWidget);
    expect(find.textContaining('2026-01-02'), findsOneWidget);
    expect(find.text('Uploader'), findsOneWidget);
    expect(find.text('alice'), findsOneWidget);
    // Synopsis still renders after the metadata section.
    expect(find.text('A synopsis.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('absent uploader row when metadata has none', (tester) async {
    await tester.pumpWidget(_pump(withUploader: false));
    await tester.pump();

    expect(find.byType(DetailMetadataSection), findsOneWidget);
    expect(find.text('Uploader'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no overflow at 360dp width with 1.3x text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          body: VideoDetailView(
            scrollController: controller,
            isOfflineMode: false,
            content: _content(),
            headerImageUrl: 'https://cdn.example.com/cover.jpg',
            videoState: const DetailVideoState(),
            onBack: () {},
            onGoOnline: () {},
            appBarActions: const [],
            onPlayCta: (_) {},
            onEpisodeTap: (_) {},
            onInspectEpisodeServers: (_) {},
            onToggleEpisodeSort: () {},
            onSelectServerIndex: (_) {},
            canDownload: false,
            metadataSection: _metadataSection(withUploader: true),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(DetailMetadataSection), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
