import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/presentation/downloads/state/download_bloc.dart';
import 'package:nhasixapp/presentation/widgets/kuron_slider_fling.dart';

import 'settings_theme_widgets.dart';

/// Centralized download slider ranges (single source of truth instead
/// of per-call-site literals).
abstract final class DownloadSliderRanges {
  static const double concurrentMin = 1;
  static const double concurrentMax = 10;
  static const double retryAttemptsMin = 1;
  static const double retryAttemptsMax = 10;
  static const double timeoutMinutesMin = 1;
  static const double timeoutMinutesMax = 30;
}

/// Slider with smooth local preview: [onChanged] ticks only update the
/// in-widget preview value, and persistence is committed once via
/// [onCommit] on drag end — never a full-settings write per tick.
class DownloadSettingsSlider extends StatefulWidget {
  const DownloadSettingsSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    required this.labelBuilder,
    required this.onCommit,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double preview) labelBuilder;
  final ValueChanged<double> onCommit;

  @override
  State<DownloadSettingsSlider> createState() => _DownloadSettingsSliderState();
}

class _DownloadSettingsSliderState extends State<DownloadSettingsSlider> {
  late double _preview = widget.value;
  bool _dragging = false;

  /// External [DownloadSettingsSlider.value] captured when the current
  /// drag started. If it changes mid-drag (reset/reload), the external
  /// value wins and the stale drag preview is discarded on drag end.
  double? _externalAtDragStart;

  @override
  void didUpdateWidget(covariant DownloadSettingsSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_dragging && widget.value != oldWidget.value) {
      _preview = widget.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final preview = _preview.clamp(widget.min, widget.max);
    return Slider(
      value: preview,
      min: widget.min,
      max: widget.max,
      divisions: widget.divisions,
      label: widget.labelBuilder(preview),
      onChanged: (value) {
        setState(() {
          if (!_dragging) {
            _dragging = true;
            _externalAtDragStart = widget.value;
          }
          _preview = value;
        });
      },
      onChangeEnd: (value) {
        final externalChanged =
            _externalAtDragStart != null &&
            widget.value != _externalAtDragStart;
        _dragging = false;
        _externalAtDragStart = null;
        if (externalChanged) {
          // Reset/reload landed mid-drag: snap to the external value
          // instead of committing the stale preview over it.
          setState(() {
            _preview = widget.value;
          });
          return;
        }
        widget.onCommit(value);
      },
    ).withKuronSliderFx();
  }
}

Widget buildDownloadSection(
  BuildContext context,
  ThemeData theme,
  AppLocalizations l10n,
) {
  return BlocBuilder<DownloadBloc, DownloadBlocState>(
    buildWhen: (previous, current) {
      if (previous.runtimeType != current.runtimeType) return true;
      if (previous is DownloadLoaded && current is DownloadLoaded) {
        return previous.settings != current.settings;
      }
      return true;
    },
    builder: (context, state) {
      if (state is DownloadError) {
        return buildSettingsCard([
          ListTile(
            title: Text(
              l10n.failedToLoad,
              style: TextStyleConst.bodyMedium.copyWith(
                color: theme.colorScheme.onSurface,
                fontWeight: FontWeight.w600,
              ),
            ),
            subtitle: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                state.message,
                style: TextStyleConst.bodySmall.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            trailing: state.canRetry
                ? IconButton(
                    onPressed: () => context.read<DownloadBloc>().add(
                      const DownloadInitializeEvent(),
                    ),
                    icon: const Icon(Icons.refresh_rounded),
                    tooltip: l10n.retry,
                  )
                : null,
          ),
        ], theme);
      }

      if (state is DownloadInitial || state is DownloadInitializing) {
        return buildSettingsCard([
          ListTile(
            leading: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: theme.colorScheme.primary,
              ),
            ),
            title: Text(
              l10n.loadingDownloads,
              style: TextStyleConst.bodyMedium.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ], theme);
      }

      if (state is! DownloadLoaded) {
        return const SizedBox.shrink();
      }

      final settings = state.settings;

      return buildSettingsCard([
        // Max Concurrent Downloads
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          title: Text(
            l10n.maxConcurrentDownloads,
            style: TextStyleConst.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: DesignTokens.spaceSm),
              DownloadSettingsSlider(
                value: settings.maxConcurrentDownloads.toDouble(),
                min: DownloadSliderRanges.concurrentMin,
                max: DownloadSliderRanges.concurrentMax,
                divisions:
                    (DownloadSliderRanges.concurrentMax -
                            DownloadSliderRanges.concurrentMin)
                        .toInt(),
                labelBuilder: (preview) => '${preview.round()}',
                onCommit: (value) {
                  context.read<DownloadBloc>().add(
                    DownloadSettingsUpdateEvent(
                      maxConcurrentDownloads: value.toInt(),
                    ),
                  );
                },
              ),
              Text(
                l10n.concurrentDownloadsWarning,
                style: TextStyleConst.bodySmall.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        buildSettingsDivider(theme),

        // Image Quality
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          title: Text(
            l10n.imageQualityLabel,
            style: TextStyleConst.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
          subtitle: DropdownButton<String>(
            value: settings.imageQuality,
            isExpanded: true,
            items: [
              DropdownMenuItem(value: 'low', child: Text(l10n.lowQuality)),
              DropdownMenuItem(
                value: 'medium',
                child: Text(l10n.mediumQuality),
              ),
              DropdownMenuItem(value: 'high', child: Text(l10n.highQuality)),
              DropdownMenuItem(
                value: 'original',
                child: Text(l10n.originalQuality),
              ),
            ],
            onChanged: (value) {
              if (value != null) {
                context.read<DownloadBloc>().add(
                  DownloadSettingsUpdateEvent(imageQuality: value),
                );
              }
            },
          ),
        ),
        buildSettingsDivider(theme),

        // Auto Retry
        buildSettingsSwitchTile(
          title: l10n.autoRetryFailedDownloads,
          subtitle: l10n.autoRetryDescription,
          value: settings.autoRetry,
          onChanged: (value) {
            context.read<DownloadBloc>().add(
              DownloadSettingsUpdateEvent(autoRetry: value),
            );
          },
          theme: theme,
        ),

        if (settings.autoRetry) ...[
          buildSettingsDivider(theme),
          ListTile(
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 16,
              vertical: 4,
            ),
            title: Text(
              l10n.maxRetryAttempts,
              style: TextStyleConst.bodyLarge.copyWith(
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
              ),
            ),
            subtitle: DownloadSettingsSlider(
              value: settings.retryAttempts.toDouble(),
              min: DownloadSliderRanges.retryAttemptsMin,
              max: DownloadSliderRanges.retryAttemptsMax,
              divisions:
                  (DownloadSliderRanges.retryAttemptsMax -
                          DownloadSliderRanges.retryAttemptsMin)
                      .toInt(),
              labelBuilder: (preview) => '${preview.round()}',
              onCommit: (value) {
                context.read<DownloadBloc>().add(
                  DownloadSettingsUpdateEvent(retryAttempts: value.toInt()),
                );
              },
            ),
          ),
        ],
        buildSettingsDivider(theme),

        // WiFi Only
        buildSettingsSwitchTile(
          title: l10n.wifiOnlyLabel,
          subtitle: l10n.wifiOnlyDescription,
          value: settings.wifiOnly,
          onChanged: (value) {
            context.read<DownloadBloc>().add(
              DownloadSettingsUpdateEvent(wifiOnly: value),
            );
          },
          theme: theme,
        ),
        buildSettingsDivider(theme),

        // Download Timeout
        ListTile(
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          title: Text(
            l10n.downloadTimeoutLabel,
            style: TextStyleConst.bodyLarge.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: DesignTokens.spaceSm),
              Text(
                '${settings.timeoutDuration.inMinutes} ${l10n.minutesUnit}',
                style: TextStyleConst.bodyMedium.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              DownloadSettingsSlider(
                value: settings.timeoutDuration.inMinutes.toDouble(),
                min: DownloadSliderRanges.timeoutMinutesMin,
                max: DownloadSliderRanges.timeoutMinutesMax,
                divisions:
                    (DownloadSliderRanges.timeoutMinutesMax -
                            DownloadSliderRanges.timeoutMinutesMin)
                        .toInt(),
                labelBuilder: (preview) =>
                    AppLocalizations.of(context)!
                        .timeoutMinutes(preview.round()),
                onCommit: (value) {
                  context.read<DownloadBloc>().add(
                    DownloadSettingsUpdateEvent(
                      timeoutDuration: Duration(minutes: value.toInt()),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
        buildSettingsDivider(theme),

        // Enable Notifications
        buildSettingsSwitchTile(
          title: l10n.enableNotificationsLabel,
          subtitle: l10n.enableNotificationsDescription,
          value: settings.enableNotifications,
          onChanged: (value) {
            context.read<DownloadBloc>().add(
              DownloadSettingsUpdateEvent(enableNotifications: value),
            );
          },
          theme: theme,
        ),
        buildSettingsDivider(theme),

        // Pause on online reader only
        buildSettingsSwitchTile(
          title: l10n.pauseOnOnlineReaderOnlyTitle,
          subtitle: l10n.pauseOnOnlineReaderOnlyDescription,
          value: settings.pauseOnOnlineReaderOnly,
          onChanged: (value) {
            context.read<DownloadBloc>().add(
              DownloadSettingsUpdateEvent(pauseOnOnlineReaderOnly: value),
            );
          },
          theme: theme,
        ),
      ], theme);
    },
  );
}
