/// Whether [host] refers to the local machine (`localhost`, `::1`, `127.0.0.0/8`).
bool isLoopbackHost(String host) =>
    host == 'localhost' || host == '::1' || host.startsWith('127.');

/// Parses [value] as an HTTP(S) URI with a non-empty host, or returns `null`.
Uri? tryParseHttpUri(String? value) {
  if (value == null) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || uri.host.isEmpty) return null;
  return (uri.isScheme('http') || uri.isScheme('https')) ? uri : null;
}

/// Whether [value] is a valid HTTP(S) URL with a non-empty host.
bool isHttpUrl(String? value) => tryParseHttpUri(value) != null;

/// Whether [value] is a valid non-loopback HTTP(S) URL.
bool isRemoteHttpUrl(String? value) {
  final uri = tryParseHttpUri(value);
  return uri != null && !isLoopbackHost(uri.host);
}

/// Fast prefix check for HTTP(S) URL strings.
bool hasHttpScheme(String value) =>
    value.startsWith('http://') || value.startsWith('https://');
