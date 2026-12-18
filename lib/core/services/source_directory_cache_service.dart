// ignore_for_file: prefer_initializing_formals
import 'dart:convert';
import 'dart:io';

import 'package:logger/logger.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/models/content_model.dart';

/// File-backed JSON cache for source directory lists
/// (`ui.directory` side-menu entries).
///
/// One file per `sourceId` + `patternKey` + `letter` under
/// `<AppCacheDir>/source_directory/`, holding `ContentModel` JSON rows
/// with a `savedAt` timestamp. Freshness is judged against the config's
/// `cacheTtlHours` (`<= 0` disables caching: reads always miss, writes
/// are skipped).
///
/// Deliberately separate from the Crotpedia SQLite `DoujinListDao`:
/// directory data is per-source and ephemeral, so a keyed file cache
/// avoids any database migration risk.
class SourceDirectoryCacheService {
  SourceDirectoryCacheService({Logger? logger, Directory? cacheDirOverride})
    : _logger = logger ?? Logger(),
      _cacheDirOverride = cacheDirOverride;

  static const String subDirName = 'source_directory';
  static const int _version = 1;

  final Logger _logger;
  final Directory? _cacheDirOverride;

  Future<Directory> _directory() async {
    final base = _cacheDirOverride ?? await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/$subDirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static String _safe(String value) {
    final cleaned = value.trim().toLowerCase().replaceAll(
      RegExp(r'[^a-z0-9]+'),
      '_',
    );
    final trimmed = cleaned.replaceAll(RegExp(r'^_+|_+$'), '');
    return trimmed.isEmpty ? 'x' : trimmed;
  }

  /// Cache file name for the given scope. Visible for testing.
  static String fileNameFor({
    required String sourceId,
    required String patternKey,
    required String letter,
  }) {
    return '${_safe(sourceId)}__${_safe(patternKey)}__${_safe(letter)}.json';
  }

  /// Reads cached items, or `null` on miss/expiry/corruption.
  ///
  /// [cacheTtlHours] comes from the `DirectorySpec` (`<= 0` disables).
  /// Corrupt files are deleted so the next load refetches cleanly.
  Future<List<ContentModel>?> read({
    required String sourceId,
    required String patternKey,
    String letter = '',
    required int cacheTtlHours,
  }) async {
    if (cacheTtlHours <= 0) return null;
    try {
      final dir = await _directory();
      final file = File(
        '${dir.path}/${fileNameFor(sourceId: sourceId, patternKey: patternKey, letter: letter)}',
      );
      if (!await file.exists()) return null;

      final raw = await file.readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        await _deleteQuietly(file);
        return null;
      }
      if ((decoded['version'] as num?)?.toInt() != _version) {
        await _deleteQuietly(file);
        return null;
      }
      final savedAt = (decoded['savedAt'] as num?)?.toInt() ?? 0;
      final age = DateTime.now().difference(
        DateTime.fromMillisecondsSinceEpoch(savedAt),
      );
      if (age.inHours >= cacheTtlHours) return null;

      final rows = decoded['items'];
      if (rows is! List) {
        await _deleteQuietly(file);
        return null;
      }
      final items = <ContentModel>[];
      for (final row in rows) {
        if (row is Map<String, dynamic>) {
          try {
            items.add(ContentModel.fromJson(row));
          } catch (_) {
            // Skip one bad row; keep the rest.
          }
        } else if (row is Map) {
          try {
            items.add(ContentModel.fromJson(row.cast<String, dynamic>()));
          } catch (_) {
            // Skip one bad row; keep the rest.
          }
        }
      }
      return items;
    } catch (e) {
      _logger.w('Directory cache read failed ($sourceId/$patternKey): $e');
      return null;
    }
  }

  /// Writes [items] for the given scope. No-op when [cacheTtlHours] <= 0.
  Future<void> write({
    required String sourceId,
    required String patternKey,
    String letter = '',
    required int cacheTtlHours,
    required List<ContentModel> items,
  }) async {
    if (cacheTtlHours <= 0) return;
    try {
      final dir = await _directory();
      final file = File(
        '${dir.path}/${fileNameFor(sourceId: sourceId, patternKey: patternKey, letter: letter)}',
      );
      final payload = {
        'version': _version,
        'savedAt': DateTime.now().millisecondsSinceEpoch,
        'sourceId': sourceId,
        'patternKey': patternKey,
        'letter': letter,
        'items': items.map((e) => e.toJson()).toList(),
      };
      await file.writeAsString(jsonEncode(payload));
    } catch (e) {
      _logger.w('Directory cache write failed ($sourceId/$patternKey): $e');
    }
  }

  /// Deletes cached files for [sourceId] (+ optional [patternKey]/[letter]
  /// scope). Used by pull-to-refresh when the caller wants a clean refetch.
  Future<void> invalidate({
    required String sourceId,
    String? patternKey,
    String? letter,
  }) async {
    try {
      final dir = await _directory();
      if (!await dir.exists()) return;
      final sourcePrefix = '${_safe(sourceId)}__';
      final patternPrefix = patternKey == null
          ? null
          : '$sourcePrefix${_safe(patternKey)}__';
      final exact = patternKey == null || letter == null
          ? null
          : fileNameFor(
              sourceId: sourceId,
              patternKey: patternKey,
              letter: letter,
            );
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        final name = entity.path.split('/').last;
        if (!name.startsWith(sourcePrefix)) continue;
        if (patternPrefix != null && !name.startsWith(patternPrefix)) continue;
        if (exact != null && name != exact) continue;
        await _deleteQuietly(entity);
      }
    } catch (e) {
      _logger.w('Directory cache invalidate failed ($sourceId): $e');
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
