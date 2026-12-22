import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_generic/kuron_generic.dart' show IwaraRelay;
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';

import '../../cubits/settings/settings_cubit.dart';
import 'settings_theme_widgets.dart';

/// Opt-in BYO video relay for Iwara streams (Item 120).
///
/// Disabled by default. When enabled, signed `*.iwara.tv/view` URLs are
/// wrapped in the user's relay template at playback resolution (see
/// `openChapterPlaylist`), for both `iwara` and `iwaraai` sources, without
/// touching kind/headers/`expiresAt`. The template accepts a full
/// `{url}` template or a bare base URL (normalized by [IwaraRelay]).
class VideoRelaySection extends StatefulWidget {
  const VideoRelaySection({super.key});

  @override
  State<VideoRelaySection> createState() => _VideoRelaySectionState();
}

class _VideoRelaySectionState extends State<VideoRelaySection> {
  late final TextEditingController _controller = TextEditingController();
  String _lastKnown = '';

  @override
  void initState() {
    super.initState();
    // Seed from the current state once; later external changes sync via
    // the BlocListener in [build] — never by mutating the controller
    // inside a builder.
    final state = context.read<SettingsCubit>().state;
    if (state is SettingsLoaded) {
      _lastKnown = state.networkSettings?.iwaraProxyUrlTemplate ?? '';
      _controller.text = _lastKnown;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _syncController(String template) {
    if (template == _lastKnown) return;
    _lastKnown = template;
    _controller.text = template;
  }

  void _saveTemplate(String value) {
    final template = value.trim();
    context.read<SettingsCubit>().updateIwaraRelay(template: template);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;
    return BlocListener<SettingsCubit, SettingsState>(
      listener: (context, state) {
        if (state is SettingsLoaded) {
          _syncController(state.networkSettings?.iwaraProxyUrlTemplate ?? '');
        }
      },
      child: BlocBuilder<SettingsCubit, SettingsState>(
        buildWhen: (previous, current) {
          if (previous is! SettingsLoaded || current is! SettingsLoaded) {
            return true;
          }
          return previous.networkSettings?.iwaraProxyEnabled !=
                  current.networkSettings?.iwaraProxyEnabled ||
              previous.networkSettings?.iwaraProxyUrlTemplate !=
                  current.networkSettings?.iwaraProxyUrlTemplate ||
              previous.preferences.videoOrientationMode !=
                  current.preferences.videoOrientationMode;
        },
        builder: (context, state) {
          if (state is! SettingsLoaded) {
            return const SizedBox.shrink();
          }
          // Orientation is independent of relay availability: it stays
          // visible even when no relay repository is configured; only
          // the relay tiles below are gated on networkSettings.
          final settings = state.networkSettings;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              buildSettingsSectionHeader(
                Icons.live_tv_outlined,
                l10n.videoRelaySection,
                theme,
              ),
              SizedBox(height: DesignTokens.spaceMd),
              buildSettingsInfoBanner(
                l10n.videoRelayDescription,
                Icons.info_outline,
                theme,
              ),
              SizedBox(height: DesignTokens.spaceMd),
              buildSettingsCard([
                buildSettingsDropdownTile<String>(
                  context: context,
                  title: l10n.videoOrientationModeTitle,
                  subtitle: l10n.videoOrientationModeDescription,
                  value: state.preferences.videoOrientationMode,
                  items: [
                    DropdownMenuItem(
                      value: 'auto',
                      child: Text(l10n.videoOrientationAuto),
                    ),
                    DropdownMenuItem(
                      value: 'portrait',
                      child: Text(l10n.videoOrientationPortrait),
                    ),
                    DropdownMenuItem(
                      value: 'landscape',
                      child: Text(l10n.videoOrientationLandscape),
                    ),
                  ],
                  onChanged: (mode) {
                    if (mode != null) {
                      context.read<SettingsCubit>().updateVideoOrientationMode(
                        mode,
                      );
                    }
                  },
                  theme: theme,
                ),
                if (settings != null) ...[
                  buildSettingsDivider(theme),
                  buildSettingsSwitchTile(
                    title: l10n.videoRelayEnabled,
                    subtitle: l10n.videoRelayEnabledDescription,
                    value: settings.iwaraProxyEnabled,
                    onChanged: (enabled) {
                      if (enabled && _controller.text.trim().isEmpty) {
                        _controller.text = IwaraRelay.defaultTemplate;
                        _lastKnown = IwaraRelay.defaultTemplate;
                        context.read<SettingsCubit>().updateIwaraRelay(
                          enabled: true,
                          template: IwaraRelay.defaultTemplate,
                        );
                      } else {
                        context.read<SettingsCubit>().updateIwaraRelay(
                          enabled: enabled,
                        );
                      }
                    },
                    theme: theme,
                  ),
                  buildSettingsDivider(theme),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 4,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.videoRelayUrlTemplate,
                          style: TextStyleConst.bodyLarge.copyWith(
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                        SizedBox(height: DesignTokens.spaceXs),
                        Text(
                          l10n.videoRelayUrlTemplateHint,
                          style: TextStyleConst.bodySmall.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                        SizedBox(height: DesignTokens.spaceSm),
                        TextField(
                          controller: _controller,
                          enabled: settings.iwaraProxyEnabled,
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          decoration: InputDecoration(
                            hintText: IwaraRelay.defaultTemplate,
                            filled: true,
                            fillColor:
                                theme.colorScheme.surfaceContainerHighest,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(
                                DesignTokens.radiusLg,
                              ),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            suffixIcon: IconButton(
                              icon: const Icon(Icons.check_rounded),
                              tooltip: l10n.save,
                              onPressed: settings.iwaraProxyEnabled
                                  ? () => _saveTemplate(_controller.text)
                                  : null,
                            ),
                          ),
                          style: TextStyleConst.bodyMedium.copyWith(
                            color: theme.colorScheme.onSurface,
                          ),
                          onSubmitted: settings.iwaraProxyEnabled
                              ? _saveTemplate
                              : null,
                        ),
                        SizedBox(height: DesignTokens.spaceSm),
                        Wrap(
                          spacing: DesignTokens.spaceSm,
                          children: [
                            ActionChip(
                              label: Text(l10n.videoRelayUsePreset),
                              avatar: const Icon(Icons.bolt_outlined, size: 16),
                              onPressed: settings.iwaraProxyEnabled
                                  ? () {
                                      _controller.text =
                                          IwaraRelay.defaultTemplate;
                                      _saveTemplate(IwaraRelay.defaultTemplate);
                                    }
                                  : null,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ], theme),
            ],
          );
        },
      ),
    );
  }
}
