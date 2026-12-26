import 'package:logger/logger.dart';
import 'package:kuron_core/kuron_core.dart';

import '../network/http_client_manager.dart';
import 'remote_config_service.dart';

// Applies the remote manifest to the [ContentSourceRegistry].
///
// ### Responsibilities
// - After [RemoteConfigService.smartInitialize] completes, call
//   [applyManifest] to reconcile the registry against manifest data.
// - Sources flagged `enabled: false` in the manifest remain registered so
//   Installed Sources can display their Disabled badge and allow uninstalling,
//   while their IDs are tracked in [disabledSourceIds] and scoped HTTP clients
//   are disposed.
// - Sources flagged `maintenance.active: true` (but still enabled) remain registered
//   but are tracked in [maintenanceSourceIds] so the UI can show a banner.
///
// ### Usage (in splash / initialization flow)
// ```dart
// await remoteConfigService.smartInitialize();
// sourceLoader.applyManifest(registry);
// ```
class SourceLoader {
  final RemoteConfigService _configService;
  final Logger _logger;

  // Source IDs currently under maintenance (enabled but unavailable).
  final Set<String> _maintenanceSourceIds = {};

  // Source IDs currently flagged disabled in the manifest.
  final Set<String> _disabledSourceIds = {};

  SourceLoader({required this._configService, required this._logger});

  // ── Public API ────────────────────────────────────────────────────────────

  // Reconcile [registry] against the loaded manifest.
  ///
  // Call this **after** [RemoteConfigService.smartInitialize] so manifest
  // data is available. Safe to call multiple times (idempotent).
  void applyManifest(ContentSourceRegistry registry) {
    final manifest = _configService.manifest;

    if (manifest == null) {
      _logger.w('SourceLoader: no manifest loaded — skipping reconciliation');
      return;
    }

    _maintenanceSourceIds.clear();
    _disabledSourceIds.clear();

    for (final entry in manifest.installableSources) {
      final sourceId = entry.id;

      if (!entry.enabled) {
        // Keep registered so Installed Sources can display & uninstall it.
        _disabledSourceIds.add(sourceId);
        HttpClientManager.disposeScopedClient(sourceId);
        _logger.i('SourceLoader: marked disabled source "$sourceId"');
        continue;
      }

      if (entry.effectiveMaintenance?.active ?? false) {
        _maintenanceSourceIds.add(sourceId);
        _logger.w('SourceLoader: source "$sourceId" is under maintenance');
      }
    }

    _logger.i(
      'SourceLoader: manifest applied — '
      '${registry.sourceCount} active sources, '
      '${_maintenanceSourceIds.length} under maintenance',
    );
  }

  // Returns `true` if the given source is currently under maintenance.
  bool isUnderMaintenance(String sourceId) =>
      _maintenanceSourceIds.contains(sourceId);

  // Returns `true` if the given source is flagged disabled in the manifest.
  bool isDisabled(String sourceId) => _disabledSourceIds.contains(sourceId);

  // Returns the maintenance message for a source, if any.
  ///
  // Returns `null` if the source is not under maintenance or no message
  // is defined in its [SourceConfig] or manifest entry.
  String? getMaintenanceMessage(String sourceId) {
    if (!isUnderMaintenance(sourceId)) return null;
    final fromConfig = _configService.getConfig(sourceId)?.maintenanceMessage;
    if (fromConfig != null && fromConfig.isNotEmpty) return fromConfig;
    for (final entry
        in _configService.manifest?.installableSources ?? const []) {
      if (entry.id == sourceId) {
        return entry.effectiveMaintenance?.reason;
      }
    }
    return null;
  }

  // All source IDs currently flagged as under maintenance.
  Set<String> get maintenanceSourceIds =>
      Set.unmodifiable(_maintenanceSourceIds);

  // All source IDs currently flagged as disabled in the manifest.
  Set<String> get disabledSourceIds => Set.unmodifiable(_disabledSourceIds);
}
