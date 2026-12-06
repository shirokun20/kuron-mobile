// Hanime.tv source factory — creates [GenericHttpSource] with HanimeAdapter.
library;

import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';
import 'package:kuron_generic/kuron_generic.dart';
import 'package:logger/logger.dart';

import 'hanime_adapter.dart';

class HanimeSourceFactory implements SourceFactory {
  final Dio _dio;
  final Logger _logger;

  HanimeSourceFactory({required this._dio, required this._logger});

  @override
  String get sourceId => 'hanime';

  @override
  ContentSource create(Map<String, dynamic> config) {
    final adapter = HanimeAdapter(dio: _dio, logger: _logger);

    return GenericHttpSource(
      rawConfig: config,
      dio: _dio,
      logger: _logger,
      adapterOverride: adapter,
    );
  }
}
