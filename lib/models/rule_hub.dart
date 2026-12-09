typedef RuleHubItem = ({
  String id,
  String name,
  String file,
  int version,
  String indexUrl,
  String? baseUrl,
  String? iconUrl,
});

List<RuleHubItem> readRuleHubIndex(
  Map<String, dynamic> json, {
  required String sourceUrl,
}) {
  if (json['format'] != 'anx-rulehub/2') {
    throw const FormatException('Unsupported rule hub format');
  }
  return [
    for (final item in (json['entries'] as List).cast<Map<String, dynamic>>())
      (
        id: item['key'] as String,
        name: item['title'] as String,
        file: item['ref'] as String,
        version: item['rev'] as int,
        indexUrl: sourceUrl,
        baseUrl: item['site'] as String?,
        iconUrl: item['badge'] as String?,
      ),
  ];
}
