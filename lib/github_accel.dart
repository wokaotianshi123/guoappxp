const githubAccelPrefixes = <String>[
  'https://gh-proxy.com/',
  'https://gh-proxy.org/',
  'https://xsadwsd.kdns.fr/',
  'https://fastgit.cc/',
  'https://githubproxy.cc/',
];

String? _lastGoodPrefix;

bool _isGitHubHost(String host) {
  final value = host.toLowerCase();
  return value == 'github.com' ||
      value == 'raw.githubusercontent.com' ||
      value == 'api.github.com' ||
      value == 'codeload.github.com';
}

bool _isGitHubUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return false;
  }
  return _isGitHubHost(uri.host);
}

String? _embeddedGitHubTarget(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  var rest = uri.path;
  if (rest.startsWith('/')) rest = rest.substring(1);
  if (!rest.startsWith('http://') && !rest.startsWith('https://')) {
    return null;
  }
  if (uri.hasQuery) rest = '$rest?${uri.query}';
  if (uri.hasFragment) rest = '$rest#${uri.fragment}';
  return _isGitHubUrl(rest) ? rest : null;
}

List<String> _withCandidates(String target, bool directFirst) {
  final proxied = [
    for (final prefix in githubAccelPrefixes) '$prefix$target',
  ];
  return directFirst ? [target, ...proxied] : [...proxied, target];
}

List<String> githubAccelCandidateUrls(
  String url, {
  bool directFirst = false,
  String? preferredPrefix,
}) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return const [];
  String? target;
  if (_isGitHubUrl(trimmed)) {
    target = trimmed;
  } else {
    target = _embeddedGitHubTarget(trimmed);
  }
  if (target == null) return [trimmed];
  final candidates = _withCandidates(target, directFirst);
  final preferred = preferredPrefix ?? _lastGoodPrefix;
  if (!directFirst && preferred != null && preferred.isNotEmpty) {
    final preferredUrl = '$preferred$target';
    if (candidates.remove(preferredUrl)) candidates.insert(0, preferredUrl);
  }
  return candidates;
}

String? githubAccelPrefixOf(String url) {
  for (final prefix in githubAccelPrefixes) {
    if (url.startsWith(prefix)) return prefix;
  }
  return null;
}

void githubAccelRememberSuccess(String url) {
  final prefix = githubAccelPrefixOf(url);
  if (prefix != null) {
    _lastGoodPrefix = prefix;
    return;
  }
  if (_isGitHubUrl(url)) _lastGoodPrefix = null;
}
