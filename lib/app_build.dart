const appName = 'WYKDJ';
const appSlug = 'guoapp';
const appBuildChannel = String.fromEnvironment('BUILD_CHANNEL');

String formatDisplayVersion(
  String version, {
  String channel = appBuildChannel,
}) {
  final trimmedVersion = version.trim();
  if (trimmedVersion.isEmpty) return '';
  final trimmedChannel = channel.trim();
  if (trimmedChannel.isEmpty) return trimmedVersion;
  return '$trimmedVersion ($trimmedChannel)';
}
