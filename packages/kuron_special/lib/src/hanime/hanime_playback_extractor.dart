import 'package:dio/dio.dart';
import 'package:kuron_core/kuron_core.dart';

/// Host-supplied extractor that resolves playable streams (e.g. extensionless
/// AES-128 HLS manifests captured from the offscreen guest player) for a
/// Hanime episode.
typedef HanimePlaybackExtractor =
    Future<List<VideoStreamSource>> Function({
      required String episodeUrl,
      required String slug,
      Map<String, dynamic>? rawConfig,
      CancelToken? cancelToken,
    });
