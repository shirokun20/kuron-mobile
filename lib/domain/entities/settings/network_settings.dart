// Network settings entities
// Extracted from settings_repository.dart
library;

// Network settings configuration
class NetworkSettings {
  const NetworkSettings({
    required this.connectionTimeout,
    required this.readTimeout,
    required this.maxRetries,
    required this.useProxy,
    this.userAgent,
    this.iwaraProxyEnabled = false,
    this.iwaraProxyUrlTemplate,
  });

  final int connectionTimeout;
  final int readTimeout;
  final int maxRetries;
  final bool useProxy;
  final String? userAgent;

  /// Opt-in BYO video relay for Iwara streams (default off). When enabled,
  /// signed `*.iwara.tv/view` URLs are wrapped in [iwaraProxyUrlTemplate]
  /// at playback resolution.
  final bool iwaraProxyEnabled;

  /// Relay template containing `{url}` (e.g.
  /// `https://ss.ixq.pp.ua/view?url={url}`), or a bare base URL which the
  /// relay helper normalizes. Null/blank disables wrapping.
  final String? iwaraProxyUrlTemplate;
}

// Network status information
class NetworkStatus {
  const NetworkStatus({
    required this.isConnected,
    required this.connectionType,
    required this.responseTime,
    this.error,
  });

  final bool isConnected;
  final String connectionType;
  final int responseTime;
  final String? error;
}

// Proxy settings configuration
class ProxySettings {
  const ProxySettings({
    required this.enabled,
    this.host,
    this.port,
    this.username,
    this.password,
    this.type = 'HTTP',
  });

  final bool enabled;
  final String? host;
  final int? port;
  final String? username;
  final String? password;
  final String type;

  bool get isConfigured => enabled && host != null && port != null;
}
