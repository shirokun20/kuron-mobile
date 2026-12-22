// kuron_generic — Config-driven generic HTTP source for Kuron app.
///
// Provides [GenericHttpSource] which implements [ContentSource] based on
// a JSON config file (template URLs, JSONPath/CSS selector parsers,
// filter transformers). No Dart code changes needed to add a new provider —
// only a new JSON config.
library;

export 'src/adapters/generic_adapter.dart';
export 'src/adapters/generic_rest_adapter.dart';
export 'src/adapters/generic_scraper_adapter.dart';
export 'src/adapters/fetch_error_hook.dart';
export 'src/readers/reader_image_resolver.dart';
export 'src/readers/reader_content_filter.dart';
export 'src/readers/reader_text_chapter_rule.dart';
export 'src/network/rate_limit_retry.dart';
export 'src/routing/search_query_routing.dart';
export 'src/readers/base64_html_shell_decoder.dart';
export 'src/readers/image_bytes_decryptor.dart';
export 'src/readers/rest_attachment_media.dart';
export 'src/readers/iwara_relay.dart';
export 'src/nhentai/nhentai_shapes.dart';
export 'src/filters/generic_filter_transformer.dart';
export 'src/generic_http_source.dart';
export 'src/cancel_token_bridge.dart';
export 'src/generic_source_factory.dart';
export 'src/models/source_config_runtime.dart';
export 'src/parsers/generic_html_parser.dart';
export 'src/parsers/generic_json_parser.dart';
export 'src/parsers/html_field_extract.dart';
export 'src/parsers/html_isolate_parse.dart';
export 'src/parsers/secondary_fetch.dart';
export 'src/url_builder/generic_url_builder.dart';

// Config Contract v2 parsing (revamp-kuron-config-runtime §3)
export 'src/config/source_config_parser.dart';
export 'src/config/typed_config/dynamic_search_form.dart';
export 'src/config/typed_config/network_rules.dart';

// Validation report writers + CLI (§4)
export 'src/validation/report_writers.dart';

// Shared Resolution Pipeline (§5)
export 'src/pipeline/page_resolution_pipeline.dart';

// Plugin Architecture (§6)
export 'src/plugins/source_plugin.dart';

// Secure cookie storage + challenge clearance (platform ports in kuron_core)
export 'src/storage/generic_cookie_storage.dart';
export 'src/clearance/clearance_service.dart';
