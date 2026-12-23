import 'app_language.dart';

class PythonDependencyInfo {
  const PythonDependencyInfo({
    required this.id,
    required this.name,
    this.version = '',
    this.sha256 = '',
    this.bytes = 0,
    this.imports = const [],
    this.requiresPython = '',
    this.requires = const [],
    this.requiresCount = 0,
    this.error = '',
  });

  factory PythonDependencyInfo.fromJson(Map<String, dynamic> json) =>
      PythonDependencyInfo(
        id: json['id'] as String? ?? '',
        name: json['name'] as String? ?? '',
        version: json['version'] as String? ?? '',
        sha256: json['sha256'] as String? ?? '',
        bytes: json['bytes'] as int? ?? 0,
        imports: (json['imports'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        requiresPython: json['requiresPython'] as String? ?? '',
        requires: (json['requires'] as List? ?? const [])
            .whereType<String>()
            .toList(),
        requiresCount: json['requiresCount'] as int? ?? 0,
        error: tr(json['error'] as String? ?? ''),
      );

  final String id;
  final String name;
  final String version;
  final String sha256;
  final int bytes;
  final List<String> imports;
  final String requiresPython;
  final List<String> requires;
  final int requiresCount;
  final String error;

  String get label => version.isEmpty ? name : '$name $version';
}

class PythonDependencyPreview {
  const PythonDependencyPreview({
    required this.dependency,
    required this.token,
    this.filename = '',
    this.fromPyPI = false,
    this.previous = '',
  });

  factory PythonDependencyPreview.fromJson(Map<String, dynamic> json) =>
      PythonDependencyPreview(
        dependency: PythonDependencyInfo.fromJson(json),
        token: json['token'] as String? ?? '',
        filename: json['filename'] as String? ?? '',
        fromPyPI: json['origin'] == 'pypi',
        previous: json['previous'] as String? ?? '',
      );

  final PythonDependencyInfo dependency;
  final String token;
  final String filename;
  final bool fromPyPI;
  final String previous;
}
