import 'app_language.dart';

enum PythonImportStatus {
  provided,
  bridge,
  shared,
  missing,
  relative,
  unchecked,
}

class PythonImportCheck {
  const PythonImportCheck(this.name, this.status, {this.conditional = false});

  factory PythonImportCheck.fromJson(Map<String, dynamic> json) =>
      PythonImportCheck(json['name'] as String? ?? '', switch (json['status']) {
        'provided' => PythonImportStatus.provided,
        'bridge' => PythonImportStatus.bridge,
        'shared' => PythonImportStatus.shared,
        'missing' => PythonImportStatus.missing,
        'relative' => PythonImportStatus.relative,
        _ => PythonImportStatus.unchecked,
      }, conditional: json['conditional'] == true);

  final String name;
  final PythonImportStatus status;
  final bool conditional;

  bool get unavailable =>
      status == PythonImportStatus.missing ||
      status == PythonImportStatus.relative;
}

class PythonCompatibility {
  const PythonCompatibility({
    required this.runtimeVersion,
    required this.inventoryReady,
    this.imports = const [],
    this.hasDynamicImports = false,
    this.incomplete = false,
  });

  factory PythonCompatibility.fromJson(Map<String, dynamic> json) =>
      PythonCompatibility(
        runtimeVersion: json['runtimeVersion'] as String? ?? '',
        inventoryReady: json['inventoryReady'] == true,
        imports: [
          for (final item in (json['imports'] as List? ?? const []))
            if (item is Map<String, dynamic>) PythonImportCheck.fromJson(item),
        ],
        hasDynamicImports: json['dynamic'] == true,
        incomplete: json['incomplete'] == true,
      );

  static PythonCompatibility? read(Object? data) =>
      data is Map<String, dynamic> ? PythonCompatibility.fromJson(data) : null;

  final String runtimeVersion;
  final bool inventoryReady;
  final List<PythonImportCheck> imports;
  final bool hasDynamicImports;
  final bool incomplete;

  Iterable<String> unavailable({required bool conditional}) => imports
      .where((item) => item.unavailable && item.conditional == conditional)
      .map((item) => item.name);

  bool get hasUnavailable => imports.any((item) => item.unavailable);
}

class PythonDiagnostic {
  const PythonDiagnostic(this.code, {this.dependency = ''});

  static const runtimeMissing = 'python_runtime_missing';
  static const runtimeInvalid = 'python_runtime_invalid';

  static PythonDiagnostic? read(Object? code, Object? dependency) =>
      switch (code) {
        'python_dependency_missing' ||
        'python_import_failed' ||
        'python_native_extension' ||
        'python_syntax' ||
        runtimeMissing ||
        runtimeInvalid ||
        'python_unsupported' => PythonDiagnostic(
          code as String,
          dependency: dependency is String ? dependency : '',
        ),
        _ => null,
      };

  final String code;
  final String dependency;

  bool get isSourceIssue => switch (code) {
    'python_dependency_missing' ||
    'python_import_failed' ||
    'python_native_extension' ||
    'python_syntax' => true,
    _ => false,
  };

  String get message => switch (code) {
    'python_dependency_missing' =>
      dependency.isEmpty
          ? tr('PY 沙箱缺少站源依赖，请安装兼容的依赖或更换站源版本。')
          : tr('PY 沙箱缺少模块「{0}」，请安装兼容的依赖或更换站源版本。', [dependency]),
    'python_import_failed' => tr('Python 模块导入失败，可能使用了沙箱未提供的接口。'),
    'python_native_extension' => tr('Python 站源需要当前 WASI 环境无法加载的原生扩展。'),
    'python_syntax' => tr('Python 站源存在语法错误。'),
    runtimeMissing => tr('请在「模块 → 手动 → PY 沙箱」下载 Python 运行环境'),
    runtimeInvalid => tr('Python 运行环境校验失败，请重新下载'),
    'python_unsupported' => tr('iOS 暂不支持 Python 站源'),
    _ => '',
  };
}

class PythonSourceCheck {
  const PythonSourceCheck({
    required this.id,
    required this.name,
    this.compatibility,
    this.lastIssue,
    this.error = '',
  });

  factory PythonSourceCheck.fromJson(Map<String, dynamic> json) {
    final issue = json['lastIssue'];
    return PythonSourceCheck(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      compatibility: PythonCompatibility.read(json['compatibility']),
      lastIssue: issue is Map<String, dynamic>
          ? PythonDiagnostic.read(issue['code'], issue['dependency'])
          : null,
      error: tr(json['error'] as String? ?? ''),
    );
  }

  final String id;
  final String name;
  final PythonCompatibility? compatibility;
  final PythonDiagnostic? lastIssue;
  final String error;

  bool get hasIssue =>
      error.isNotEmpty ||
      lastIssue != null ||
      compatibility?.hasUnavailable == true;
}
