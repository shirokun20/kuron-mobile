import 'dart:async';
import 'dart:io';

import 'package:nhasixapp/core/services/source_installer_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart' show ValueNotifier, kDebugMode;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:kuron_native/kuron_native.dart';
import 'package:logger/logger.dart';
import 'package:nhasixapp/core/constants/colors_const.dart' show AppColors;
import 'package:nhasixapp/core/constants/design_tokens.dart';
import 'package:nhasixapp/core/constants/text_style_const.dart';
import 'package:nhasixapp/core/routing/app_router.dart';
import 'package:nhasixapp/l10n/app_localizations.dart';
import 'package:nhasixapp/core/di/service_locator.dart';
import 'package:nhasixapp/core/network/source_health_monitor.dart';

import 'package:kuron_core/kuron_core.dart' show ContentSource;

import '../../../domain/entities/user_preferences.dart';
import '../../../core/utils/source_language_utils.dart';
import '../../../core/utils/source_version_utils.dart';
import '../../../core/utils/source_shelf_badges.dart';
import '../../../core/services/tag_blacklist_service.dart';
import '../../cubits/settings/settings_cubit.dart';
import '../../cubits/source/source_cubit.dart';
import '../../cubits/source/source_state.dart';
import '../../cubits/source_installer/source_installer_cubit.dart';
import '../../cubits/source_installer/source_installer_state.dart';
import '../../downloads/state/download_bloc.dart';
import '../../../core/utils/app_update_test.dart';
import '../../widgets/app_main_drawer_widget.dart';
import '../../widgets/app_scaffold_with_offline.dart';
import '../../widgets/kuro_mascot.dart';
import '../../widgets/kuron_checkbox.dart';
import '../../utils/kuron_motion_policy.dart';
import 'settings_theme_widgets.dart';
import 'settings_video_relay_widgets.dart';
import 'settings_download_widgets.dart';
import 'settings_privacy_widgets.dart';
import 'settings_app_lock_widgets.dart';
import 'settings_kuron_backup.dart';
import 'settings_nclient_import.dart';
import 'settings_anomaly_widgets.dart';
import 'ai_settings_screen.dart';
import 'ai_model_download_screen.dart';

part 'settings_source_install.dart';
part 'settings_source_manager.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen>
    with WidgetsBindingObserver {
  late final TagBlacklistService _tagBlacklistService;
  // Scoped to the DNS card only: diagnostics refreshes must not setState
  // (and rebuild) the whole Settings screen.
  final ValueNotifier<Map<String, dynamic>?> _deviceDnsState = ValueNotifier(
    null,
  );

  void _ensureDownloadBlocInitialized() {
    final downloadBloc = context.read<DownloadBloc>();
    if (downloadBloc.state is DownloadInitial) {
      downloadBloc.add(const DownloadInitializeEvent());
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tagBlacklistService = getIt<TagBlacklistService>();
    _ensureDownloadBlocInitialized();

    unawaited(
      Future.wait([
        _tagBlacklistService.syncOnlineEntries('nhentai'),
        _tagBlacklistService.syncOnlineRules('nhentai'),
      ]),
    );
    _loadDnsDiagnostics();
  }

  Future<void> _loadDnsDiagnostics() async {
    // Private DNS channel only exists on Android (kuron_native Kotlin).
    // Skip elsewhere instead of throwing MissingPluginException every resume.
    if (!Platform.isAndroid) return;
    try {
      final deviceState = await KuronNative.instance.getPrivateDnsDiagnostics();
      if (mounted) {
        _deviceDnsState.value = deviceState;
      }
    } catch (e) {
      getIt<Logger>().w('DNS diagnostics failed', error: e);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadDnsDiagnostics();
    }
  }

  @override
  void dispose() {
    _deviceDnsState.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context)!;

    return AppScaffoldWithOffline(
      title: l10n.settings,
      appBar: AppBar(
        title: Text(l10n.settings),
        centerTitle: true,
        elevation: DesignTokens.elevationNone,
        backgroundColor: Colors.transparent,
      ),
      drawer: AppMainDrawerWidget(context: context),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              theme.colorScheme.surface,
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
            ],
          ),
        ),
        // Gate on state type only: once loaded, each section subscribes to
        // its own preference slice via BlocSelector below, so toggling one
        // setting never rebuilds unrelated sections.
        child: BlocBuilder<SettingsCubit, SettingsState>(
          buildWhen: (previous, current) =>
              previous.runtimeType != current.runtimeType ||
              (previous is SettingsLoaded &&
                  current is SettingsLoaded &&
                  previous.transientError != current.transientError),
          builder: (context, state) {
            if (state is SettingsLoaded) {
              final content = _buildSettingsContent(context, theme, l10n);
              final error = state.transientError;
              if (error == null) return content;
              // Recoverable field-level failure: keep the full Settings
              // body usable and surface the error above it instead of
              // replacing everything with text.
              return Column(
                children: [
                  MaterialBanner(
                    leading: Icon(
                      Icons.error_outline,
                      color: theme.colorScheme.error,
                    ),
                    content: Text(error),
                    actions: const [SizedBox.shrink()],
                  ),
                  Expanded(child: content),
                ],
              );
            } else if (state is SettingsError) {
              return Center(child: Text(state.getUserFriendlyMessage(l10n)));
            } else {
              return const Center(child: CircularProgressIndicator());
            }
          },
        ),
      ),
    );
  }

  Widget _buildSettingsContent(
    BuildContext context,
    ThemeData theme,
    AppLocalizations l10n,
  ) {
    // Body sits below the AppBar (extendBodyBehindAppBar is off), so this
    // top-unpadded SafeArea + list padding is the single correct inset:
    // no overlap with the bar, no double void when the download banner shows.
    return SafeArea(
      top: false,
      child: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          // Display Settings Card
          buildSettingsSectionHeader(Icons.palette_outlined, 'DISPLAY', theme),
          SizedBox(height: DesignTokens.spaceMd),
          BlocSelector<
            SettingsCubit,
            SettingsState,
            (String, String, String, String, bool)
          >(
            selector: (state) {
              if (state is! SettingsLoaded) {
                return ('dark', 'english', 'high', 'quiet', true);
              }
              final p = state.preferences;
              return (
                p.theme,
                p.defaultLanguage,
                p.imageQuality,
                p.kuronFxMode,
                p.blurThumbnails,
              );
            },
            builder: (context, slice) {
              final (
                themeValue,
                languageValue,
                qualityValue,
                fxModeValue,
                blurValue,
              ) = slice;
              return buildSettingsCard([
                buildSettingsDropdownTile(
                  context: context,
                  title: l10n.theme,
                  subtitle: l10n.themeDescription,
                  value: themeValue,
                  items: ThemeOption.all
                      .map(
                        (t) => DropdownMenuItem(
                          value: t,
                          child: Text(ThemeOption.getDisplayName(t)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) =>
                      context.read<SettingsCubit>().updateTheme(v!),
                  theme: theme,
                ),
                buildSettingsDivider(theme),
                buildSettingsDropdownTile(
                  context: context,
                  title: l10n.appLanguage,
                  subtitle: l10n.selectLanguageDescription,
                  value: languageValue,
                  items: [
                    DropdownMenuItem(
                      value: 'english',
                      child: Text(l10n.english),
                    ),
                    DropdownMenuItem(
                      value: 'indonesian',
                      child: Text(l10n.indonesian),
                    ),
                    DropdownMenuItem(
                      value: 'chinese',
                      child: Text(l10n.chinese),
                    ),
                  ],
                  onChanged: (v) =>
                      context.read<SettingsCubit>().updateDefaultLanguage(v!),
                  theme: theme,
                ),
                buildSettingsDivider(theme),
                buildSettingsDropdownTile(
                  context: context,
                  title: l10n.imageQuality,
                  subtitle: l10n.imageQualityDescription,
                  value: qualityValue,
                  items: ImageQuality.all
                      .map(
                        (q) => DropdownMenuItem(
                          value: q,
                          child: Text(ImageQuality.getDisplayName(q)),
                        ),
                      )
                      .toList(),
                  onChanged: (v) =>
                      context.read<SettingsCubit>().updateImageQuality(v!),
                  theme: theme,
                ),
                buildSettingsDivider(theme),
                buildSettingsSwitchTile(
                  title: l10n.kuronFxMode,
                  subtitle: l10n.kuronFxModeDescription,
                  value: fxModeValue != KuronFxMode.quiet.storageValue,
                  onChanged: (enabled) {
                    context.read<SettingsCubit>().updateKuronFxMode(
                      enabled
                          ? KuronFxMode.satire.storageValue
                          : KuronFxMode.quiet.storageValue,
                    );
                  },
                  theme: theme,
                ),
                buildSettingsDivider(theme),
                buildSettingsSwitchTile(
                  title: l10n.blurThumbnails,
                  subtitle: l10n.blurThumbnailsDescription,
                  value: blurValue,
                  onChanged: (v) =>
                      context.read<SettingsCubit>().updateBlurThumbnails(v),
                  theme: theme,
                ),
              ], theme);
            },
          ),

          SizedBox(height: DesignTokens.spaceXl),

          buildSettingsSectionHeader(
            Icons.visibility_off_outlined,
            AppLocalizations.of(context)!.contentFilters,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsInfoBanner(
            AppLocalizations.of(context)!.blurCoversDescription,
            Icons.shield_moon_outlined,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          BlocSelector<SettingsCubit, SettingsState, List<String>>(
            selector: (state) => state is SettingsLoaded
                ? state.preferences.blacklistedTags
                : const <String>[],
            builder: (context, tags) {
              final base =
                  (context.read<SettingsCubit>().state as SettingsLoaded)
                      .preferences;
              return buildTagBlacklistSection(
                context,
                base.copyWith(blacklistedTags: tags),
                theme,
                tagBlacklistService: _tagBlacklistService,
              );
            },
          ),

          SizedBox(height: DesignTokens.spaceXl),

          // Storage Settings Card
          buildSettingsSectionHeader(Icons.folder_outlined, 'STORAGE', theme),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsInfoBanner(
            l10n.storageDescription,
            Icons.info_outline,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          const SettingsStorageSection(),

          SizedBox(height: DesignTokens.spaceXl),

          // Download Settings Card
          buildSettingsSectionHeader(
            Icons.download_outlined,
            'DOWNLOAD',
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsInfoBanner(
            l10n.imageQualityDescription,
            Icons.info_outline,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildDownloadSection(context, theme, l10n),

          SizedBox(height: DesignTokens.spaceXl),

          const VideoRelaySection(),

          SizedBox(height: DesignTokens.spaceXl),

          // Reader Settings Card
          buildSettingsSectionHeader(
            Icons.auto_stories_outlined,
            'READER',
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsInfoBanner(
            l10n.autoCleanupDescription,
            Icons.info_outline,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          BlocSelector<
            SettingsCubit,
            SettingsState,
            (bool, int, int, bool, int)
          >(
            selector: (state) {
              if (state is! SettingsLoaded) return (false, 24, 30, true, 7);
              final p = state.preferences;
              return (
                p.autoCleanupHistory,
                p.historyCleanupIntervalHours,
                p.maxHistoryDays,
                p.cleanupOnInactivity,
                p.inactivityCleanupDays,
              );
            },
            builder: (context, slice) {
              final (
                autoCleanup,
                cleanupInterval,
                maxHistoryDays,
                cleanupOnInactivity,
                inactivityDays,
              ) = slice;
              return buildSettingsCard([
                buildSettingsSwitchTile(
                  title: l10n.autoCleanupHistory,
                  subtitle: l10n.automaticallyCleanOldReadingHistory,
                  value: autoCleanup,
                  onChanged: (v) =>
                      context.read<SettingsCubit>().updateAutoCleanupHistory(v),
                  theme: theme,
                ),
                if (autoCleanup) ...[
                  buildSettingsDivider(theme),
                  buildSettingsDropdownTile(
                    context: context,
                    title: l10n.cleanupInterval,
                    subtitle: l10n.howOftenToCleanupHistory,
                    value: cleanupInterval,
                    items: [6, 12, 24, 48, 168].map((h) {
                      final String label = h < 24
                          ? '${h}h'
                          : h == 24
                          ? l10n.oneDay
                          : h == 48
                          ? l10n.twoDays
                          : l10n.oneWeek;
                      return DropdownMenuItem(value: h, child: Text(label));
                    }).toList(),
                    onChanged: (v) => context
                        .read<SettingsCubit>()
                        .updateHistoryCleanupInterval(v!),
                    theme: theme,
                  ),
                  buildSettingsDivider(theme),
                  buildSettingsDropdownTile(
                    context: context,
                    title: l10n.maxHistoryDays,
                    subtitle: l10n.maximumDaysToKeepHistory,
                    value: maxHistoryDays,
                    items: [0, 7, 14, 30, 60, 90]
                        .map(
                          (d) => DropdownMenuItem(
                            value: d,
                            child: Text(
                              d == 0 ? l10n.unlimited : l10n.daysValue(d),
                            ),
                          ),
                        )
                        .toList(),
                    onChanged: (v) =>
                        context.read<SettingsCubit>().updateMaxHistoryDays(v!),
                    theme: theme,
                  ),
                  buildSettingsDivider(theme),
                  buildSettingsSwitchTile(
                    title: l10n.cleanupOnInactivity,
                    subtitle: l10n.cleanHistoryWhenAppUnused,
                    value: cleanupOnInactivity,
                    onChanged: (v) => context
                        .read<SettingsCubit>()
                        .updateCleanupOnInactivity(v),
                    theme: theme,
                  ),
                  if (cleanupOnInactivity) ...[
                    buildSettingsDivider(theme),
                    buildSettingsDropdownTile(
                      context: context,
                      title: l10n.inactivityThreshold,
                      subtitle: l10n.daysOfInactivityBeforeCleanup,
                      value: inactivityDays,
                      items: [3, 5, 7, 14, 30]
                          .map(
                            (d) => DropdownMenuItem(
                              value: d,
                              child: Text(l10n.daysValue(d)),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => context
                          .read<SettingsCubit>()
                          .updateInactivityCleanupDays(v!),
                      theme: theme,
                    ),
                  ],
                ],
              ], theme);
            },
          ),

          SizedBox(height: DesignTokens.spaceXl),

          // App Lock Section
          buildAppLockSection(context, theme),

          SizedBox(height: DesignTokens.spaceXl),

          // App Disguise Card
          buildSettingsSectionHeader(
            Icons.visibility_off_outlined,
            AppLocalizations.of(context)!.appDisguise,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          BlocSelector<SettingsCubit, SettingsState, (String, bool)>(
            selector: (state) => state is SettingsLoaded
                ? (state.preferences.disguiseMode, state.isUpdatingDisguiseMode)
                : ('default', false),
            builder: (context, slice) => buildSettingsCard([
              buildDisguiseModeTile(slice.$1, theme, l10n),
            ], theme),
          ),

          SizedBox(height: DesignTokens.spaceXl),

          // DNS Status Section
          buildSettingsSectionHeader(Icons.dns_outlined, 'DNS', theme),
          SizedBox(height: DesignTokens.spaceMd),
          ValueListenableBuilder<Map<String, dynamic>?>(
            valueListenable: _deviceDnsState,
            builder: (context, deviceDnsState, _) => buildDnsStatusCard(
              context,
              theme,
              l10n,
              deviceDnsState: deviceDnsState,
            ),
          ),

          SizedBox(height: DesignTokens.spaceXl),

          // Available Sources Section
          _buildSourcesShortcut(this, theme, l10n),

          SizedBox(height: DesignTokens.spaceXl),

          // Developer Tools Card
          buildSettingsSectionHeader(
            Icons.bug_report_outlined,
            AppLocalizations.of(context)!.developerTools,
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsCard([
            if (kDebugMode) ...[
              ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                leading: const Icon(Icons.dns_outlined),
                title: Text(l10n.dohTestTitle),
                subtitle: Text(l10n.dohTestSubtitle),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => AppRouter.goToDohTest(context),
              ),
            ],
            if (kDebugMode) ...[
              buildSettingsActionTile(
                title: l10n.testCacheClearing,
                subtitle: l10n.testCacheClearingDescription,
                actionLabel: l10n.runTest,
                onTap: () => AppUpdateTest.runTests(context),
                theme: theme,
              ),
              buildSettingsDivider(theme),
              buildSettingsActionTile(
                title: l10n.forceClearCache,
                subtitle: l10n.forceClearCacheDescription,
                actionLabel: l10n.clearCacheButton,
                onTap: () => AppUpdateTest.forceClearCache(context),
                isDestructive: true,
                theme: theme,
              ),
            ],
          ], theme),

          SizedBox(height: DesignTokens.spaceXl),

          // Anomaly & Error Log Section
          buildAnomalySection(context, theme, l10n),

          SizedBox(height: DesignTokens.spaceXl),

          // AI Translation Card
          buildSettingsSectionHeader(
            Icons.auto_awesome_outlined,
            'AI TRANSLATION',
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsActionTile(
            title: AppLocalizations.of(context)!.aiSettings,
            subtitle: AppLocalizations.of(context)!.aiProvidersSubtitle,
            actionLabel: AppLocalizations.of(context)!.aiOpen,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(builder: (_) => const AiSettingsScreen()),
            ),
            theme: theme,
          ),
          buildSettingsDivider(theme),
          buildSettingsActionTile(
            title: AppLocalizations.of(context)!.aiModelTitle,
            subtitle: AppLocalizations.of(context)!.aiModelSubtitle,
            actionLabel: AppLocalizations.of(context)!.aiOpen,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute<void>(
                builder: (_) => const AiModelDownloadScreen(),
              ),
            ),
            theme: theme,
          ),

          SizedBox(height: DesignTokens.spaceXl),

          // Backup & Restore Section
          buildSettingsSectionHeader(
            Icons.backup_outlined,
            'BACKUP & RESTORE',
            theme,
          ),
          SizedBox(height: DesignTokens.spaceMd),
          buildSettingsCard([
            buildKuronBackupTile(context, theme, l10n),
            buildKuronRestoreTile(context, theme, l10n),
            buildNclientImportTile(context, theme, l10n),
          ], theme),

          SizedBox(height: DesignTokens.spaceXl),

          // Reset Button
          buildResetButton(context, theme, l10n),

          SizedBox(height: DesignTokens.space2xl),
        ],
      ),
    );
  }
}
