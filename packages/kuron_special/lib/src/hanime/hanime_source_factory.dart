// Hanime.tv source factory — creates [GenericHttpSource] with HanimeAdapter.
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';

import 'hanime_adapter.dart';
import 'hanime_playback_extractor.dart';

class HanimeSourceFactory implements SourceFactory {
  final Dio _dio;
  final Logger _logger;
  final HanimePlaybackExtractor? playbackExtractor;

  HanimeSourceFactory({
    required this._dio,
    required this._logger,
    this.playbackExtractor,
  });

  @override
  String get sourceId => 'hanime';

  @override
  ContentSource create(Map<String, dynamic> config) {
    final adapter = HanimeAdapter(
      dio: _dio,
      logger: _logger,
      playbackExtractor: playbackExtractor,
    );

    return GenericHttpSource(
      rawConfig: config,
      dio: _dio,
      logger: _logger,
      adapterOverride: adapter,
    );
  }
}
