import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/services/hls_download_service.dart';
import '../../domain/services/hls_master_playlist_parser.dart';
import '../../l10n/app_localizations.dart';

class HlsQualitySelectorSheet extends StatefulWidget {
  const HlsQualitySelectorSheet({
    super.key,
    required this.qualities,
    required this.cellular,
  });

  final List<HlsQuality> qualities;
  final bool cellular;

  @override
  State<HlsQualitySelectorSheet> createState() =>
      _HlsQualitySelectorSheetState();
}

class _HlsQualitySelectorSheetState extends State<HlsQualitySelectorSheet> {
  late HlsQuality _selected = _preferred(_variants(_families.first));

  List<HlsCodecFamily> get _families => [
    for (final family in HlsCodecFamily.values)
      if (widget.qualities.any((quality) => quality.variant.codec == family))
        family,
  ];

  List<HlsQuality> _variants(HlsCodecFamily codec) =>
      widget.qualities
          .where((quality) => quality.variant.codec == codec)
          .toList()
        ..sort(
          (a, b) => (b.variant.height ?? 0).compareTo(a.variant.height ?? 0),
        );

  HlsQuality _preferred(List<HlsQuality> qualities) => qualities.firstWhere(
    (quality) => (quality.variant.height ?? 0) <= 720,
    orElse: () => qualities.last,
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final families = _families;
    final variants = _variants(_selected.variant.codec);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.hlsQualityTitle, style: theme.textTheme.titleLarge),
            const SizedBox(height: 16),
            if (families.contains(HlsCodecFamily.h264) &&
                families.contains(HlsCodecFamily.av1)) ...[
              SegmentedButton<HlsCodecFamily>(
                segments: [
                  ButtonSegment(
                    value: HlsCodecFamily.h264,
                    label: Text(l10n.hlsH264Tab, textAlign: TextAlign.center),
                  ),
                  ButtonSegment(
                    value: HlsCodecFamily.av1,
                    label: Text(l10n.hlsAv1Tab, textAlign: TextAlign.center),
                  ),
                ],
                showSelectedIcon: false,
                selected: {_selected.variant.codec},
                onSelectionChanged: (values) => setState(
                  () => _selected = _preferred(_variants(values.single)),
                ),
              ),
              const SizedBox(height: 8),
            ],
            Flexible(
              child: RadioGroup<HlsQuality>(
                groupValue: _selected,
                onChanged: (quality) {
                  if (quality != null) setState(() => _selected = quality);
                },
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: variants.length,
                  itemBuilder: (context, index) {
                    final quality = variants[index];
                    final height = quality.variant.height;
                    final size = quality.estimatedBytes;
                    final badge = switch (quality.variant.codec) {
                      HlsCodecFamily.h264 => l10n.hlsH264Badge,
                      HlsCodecFamily.av1 => l10n.hlsAv1Badge,
                      HlsCodecFamily.unknown => null,
                    };
                    return RadioListTile<HlsQuality>(
                      value: quality,
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        height == null ? l10n.hlsOriginalQuality : '${height}p',
                      ),
                      subtitle: size == null
                          ? null
                          : Text(hlsFileSize(l10n, size)),
                      secondary: badge == null
                          ? null
                          : Chip(label: Text(badge)),
                    );
                  },
                ),
              ),
            ),
            if (widget.cellular && _selected.isLarge)
              HlsLargeFileWarning(bytes: _selected.estimatedBytes!),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(_selected),
              icon: const Icon(Icons.download_rounded),
              label: Text(l10n.readerVideoSave),
            ),
          ],
        ),
      ),
    );
  }
}

class HlsLargeFileWarning extends StatelessWidget {
  const HlsLargeFileWarning({super.key, required this.bytes});

  final int bytes;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground = dark ? Colors.amber.shade100 : Colors.brown.shade900;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: dark
            ? Colors.amber.shade900.withValues(alpha: 0.28)
            : Colors.amber.shade100,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: foreground),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                l10n.hlsLargeCellular(hlsFileSize(l10n, bytes)),
                style: TextStyle(color: foreground),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

String hlsFileSize(AppLocalizations l10n, int size) {
  final inGb = size >= 1000000000;
  final number = NumberFormat.decimalPatternDigits(
    locale: l10n.localeName,
    decimalDigits: inGb ? 2 : 1,
  ).format(size / (inGb ? 1000000000 : 1000000));
  return inGb ? l10n.hlsGigabytes(number) : l10n.hlsMegabytes(number);
}
