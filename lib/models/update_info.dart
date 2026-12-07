class UpdateInfo {
  final bool hasUpdate;
  final bool forceUpdate;
  final String changelog;
  final String downloadUrl;
  final String latestVersion;
  final bool openExternally;

  const UpdateInfo({
    required this.hasUpdate,
    required this.latestVersion,
    this.forceUpdate = false,
    this.changelog = '',
    this.openExternally = false,
    this.downloadUrl = 'https://app.anibaka.com',
  });
}
