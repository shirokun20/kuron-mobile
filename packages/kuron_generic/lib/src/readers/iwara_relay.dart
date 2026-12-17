/// Opt-in BYO video relay for Iwara `*.iwara.tv/view` progressive streams.
///
/// Pure Dart, isolate-safe: only string inputs are inspected, no network runs
/// here. The relay wraps a signed `view` URL inside a user-supplied template
/// (self-hosted Cloudflare Worker or a public instance such as
/// `https://ss.ixq.pp.ua/view?url={url}`) so regions/networks that throttle
/// the Iwara CDN can still stream.
///
/// Wrapping rewrites only the URL string: callers must wrap **after**
/// inferring [VideoStreamKind] and `expiresAt` from the raw `view` URL, so a
/// `/view?url=...` URL is still classified as progressive with a valid
/// expiry, and headers (notably per-source `X-Site`) pass through untouched.
class IwaraRelay {
  IwaraRelay._();

  /// Suggested public relay instance, disabled by default.
  static const String defaultTemplate =
      'https://ss.ixq.pp.ua/view?url={url}';

  /// Fallback CDN nodes tried when the origin `*.iwara.tv` host stalls.
  static const List<String> defaultCdnFallbackHosts = <String>[
    'mikoto.iwara.tv',
    'hime.iwara.tv',
  ];

  /// True for signed Iwara progressive stream URLs (`https://<cdn>.iwara.tv/view?...`).
  static bool isViewUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !uri.hasAuthority) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    final host = uri.host.trim().toLowerCase();
    if (host.isEmpty) return false;
    final isIwara =
        host == 'iwara.tv' || host.endsWith('.iwara.tv');
    return isIwara && uri.path.contains('/view');
  }

  /// Normalizes a user-supplied relay template. Accepts both a full template
  /// (`https://host/view?url={url}`) and a bare base URL (`https://host`,
  /// with or without trailing slash) which is expanded to
  /// `<base>/view?url={url}`, so pasting just the domain cannot misconfigure
  /// the relay. Returns null for blank input.
  static String? normalizeTemplate(String? raw) {
    final template = raw?.trim() ?? '';
    if (template.isEmpty) return null;
    if (template.contains('{url}')) return template;
    final base = template.endsWith('/')
        ? template.substring(0, template.length - 1)
        : template;
    if (base.isEmpty) return null;
    return '$base/view?url={url}';
  }

  /// Wraps [viewUrl] inside [template] (a normalized `{url}` template).
  /// Non-Iwara URLs pass through untouched, and an already-relayed URL
  /// (same relay host carrying a `url` query param) is never double-wrapped.
  static String wrap(String viewUrl, String template) {
    final raw = viewUrl.trim();
    if (raw.isEmpty || !isViewUrl(raw)) return viewUrl;
    final normalized = normalizeTemplate(template);
    if (normalized == null) return viewUrl;
    final relayHost = Uri.tryParse(normalized)?.host.trim().toLowerCase() ?? '';
    final current = Uri.tryParse(raw);
    if (relayHost.isNotEmpty &&
        current != null &&
        current.host.trim().toLowerCase() == relayHost &&
        current.queryParameters.containsKey('url')) {
      return viewUrl;
    }
    return normalized.replaceAll('{url}', Uri.encodeComponent(raw));
  }

  /// Extracts the direct Iwara `view` URL carried inside a relayed URL's
  /// `?url=<encoded_iwara_view>` query param, or null when absent/not Iwara.
  /// Used by the native range transport for bounded relay→direct fallback.
  static String? directUrlOf(String relayedUrl) {
    final uri = Uri.tryParse(relayedUrl.trim());
    if (uri == null || !uri.hasAuthority) return null;
    final inner = uri.queryParameters['url']?.trim() ?? '';
    if (inner.isEmpty || !isViewUrl(inner)) return null;
    return inner;
  }
}
