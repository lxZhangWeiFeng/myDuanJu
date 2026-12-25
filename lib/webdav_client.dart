import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'package:crypto/crypto.dart';

import 'app_device.dart';

import 'app_language.dart';
import 'webdav_sync_data.dart';

class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class WebDavDownload {
  const WebDavDownload({
    this.content,
    this.bytes,
    this.etag,
    this.notFound = false,
    this.notModified = false,
  });

  final String? content;
  final List<int>? bytes;
  final String? etag;
  final bool notFound;
  final bool notModified;
}

String? webDavDigestAuthorization({
  required String challenge,
  required String method,
  required Uri uri,
  required String username,
  required String password,
  List<int>? body,
  String? clientNonce,
}) {
  final values = <String, String>{};
  for (final match in RegExp(
    r'([a-zA-Z0-9_-]+)\s*=\s*(?:"((?:\\.|[^"])*)"|([^,\s]+))',
  ).allMatches(challenge)) {
    values[match[1]!.toLowerCase()] = (match[2] ?? match[3] ?? '')
        .replaceAllMapped(RegExp(r'\\(.)'), (escape) => escape[1]!);
  }
  final realm = values['realm'], nonce = values['nonce'];
  if (realm == null ||
      nonce == null ||
      realm.length > 1024 ||
      nonce.length > 1024) {
    return null;
  }
  final algorithm = (values['algorithm'] ?? 'MD5').toUpperCase();
  if (!{'MD5', 'MD5-SESS', 'SHA-256', 'SHA-256-SESS'}.contains(algorithm)) {
    return null;
  }
  final hash = algorithm.startsWith('SHA-256') ? sha256 : md5;
  String digest(String value) => hash.convert(utf8.encode(value)).toString();
  String quote(String value) =>
      value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  final random = Random.secure();
  final cnonce =
      clientNonce ??
      List.generate(
        16,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
  final qops = (values['qop'] ?? '')
      .split(',')
      .map((value) => value.trim().toLowerCase())
      .toSet();
  final qop = qops.contains('auth')
      ? 'auth'
      : qops.contains('auth-int')
      ? 'auth-int'
      : '';
  if (values['qop'] != null && qop.isEmpty) return null;
  final target =
      '${uri.path.isEmpty ? '/' : uri.path}${uri.hasQuery ? '?${uri.query}' : ''}';
  var ha1 = digest('$username:$realm:$password');
  if (algorithm.endsWith('-SESS')) ha1 = digest('$ha1:$nonce:$cnonce');
  final ha2 = digest(
    '$method:$target${qop == 'auth-int' ? ':${hash.convert(body ?? const <int>[])}' : ''}',
  );
  const nc = '00000001';
  final response = digest(
    qop.isEmpty ? '$ha1:$nonce:$ha2' : '$ha1:$nonce:$nc:$cnonce:$qop:$ha2',
  );
  return 'Digest username="${quote(username)}", realm="${quote(realm)}", nonce="${quote(nonce)}", uri="${quote(target)}", response="$response", algorithm=$algorithm${values['opaque'] != null ? ', opaque="${quote(values['opaque']!)}"' : ''}${qop.isNotEmpty
      ? ', qop=$qop, nc=$nc, cnonce="$cnonce"'
      : algorithm.endsWith('-SESS')
      ? ', cnonce="$cnonce"'
      : ''}';
}

class WebDavClient {
  WebDavClient(
    this.config, {
    Duration? timeout,
    HttpClient Function()? httpClientFactory,
    this.proxyMode = 'auto',
    this.proxyUrl = '',
    Future<Map<String, dynamic>> Function(
      String,
      Uri,
      Map<String, String>,
      List<int>?,
      int?,
    )?
    coreRequest,
  }) : _timeout = timeout ?? const Duration(seconds: 20),
       _httpClientFactory = httpClientFactory ?? HttpClient.new,
       _coreRequest = httpClientFactory == null ? coreRequest : null;

  final WebDavConfig config;
  final Duration _timeout;
  final HttpClient Function() _httpClientFactory;
  final String proxyMode;
  final String proxyUrl;
  final Future<Map<String, dynamic>> Function(
    String,
    Uri,
    Map<String, String>,
    List<int>?,
    int?,
  )?
  _coreRequest;

  bool get _hasCredentials =>
      config.username.isNotEmpty || config.password.isNotEmpty;

  String get _basicHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';

  Future<void> testConnection() async {
    config.validate();
    await _withClient((client) async {
      final base = config.baseUri();
      final probe = await _send(
        client,
        'PROPFIND',
        base,
        headers: const {'Depth': '0'},
      );
      if (probe.status == HttpStatus.methodNotAllowed ||
          probe.status == HttpStatus.notImplemented) {
        final fallback = await _send(client, 'OPTIONS', base);
        _expectStatus(fallback.status, const {200, 204, 207});
      } else {
        _expectStatus(probe.status, const {200, 204, 207});
      }
      await _ensureDirectory(client);
    });
  }

  Future<WebDavDownload> download(
    String fileName, {
    String? ifNoneMatch,
    bool binary = false,
  }) async {
    config.validate();
    return _withClient((client) async {
      final uri = config.fileUri(fileName);
      final response = await _send(
        client,
        'GET',
        uri,
        headers: {
          if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
            HttpHeaders.ifNoneMatchHeader: ifNoneMatch,
        },
        readLimit: webDavMaxSyncBytes,
      );
      if (response.status == HttpStatus.notModified) {
        return WebDavDownload(
          notModified: true,
          etag: response.etag ?? ifNoneMatch,
        );
      }
      if (response.status == HttpStatus.notFound ||
          response.status == HttpStatus.gone) {
        return const WebDavDownload(notFound: true);
      }
      _expectStatus(response.status, const {200});
      final bytes = response.body;
      if (bytes == null) {
        throw WebDavException(tr('云端同步文件过大'));
      }
      try {
        return WebDavDownload(
          content: binary ? null : utf8.decode(bytes),
          bytes: bytes,
          etag: response.etag,
        );
      } on FormatException {
        throw WebDavException(tr('云端同步文件编码无效'));
      }
    });
  }

  Future<WebDavDownload> downloadBytes(
    String fileName, {
    String? ifNoneMatch,
  }) => download(fileName, ifNoneMatch: ifNoneMatch, binary: true);

  Future<String?> upload(
    String fileName,
    String content, {
    String? ifMatch,
    String? ifNoneMatch,
  }) => uploadBytes(
    fileName,
    utf8.encode(content),
    ifMatch: ifMatch,
    ifNoneMatch: ifNoneMatch,
  );

  Future<String?> uploadBytes(
    String fileName,
    List<int> bytes, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    config.validate();
    if (bytes.length > webDavMaxSyncBytes) {
      throw WebDavException(tr('同步数据超过 8 MiB 上限，请先整理记录'));
    }
    return _withClient((client) async {
      final uri = config.fileUri(fileName);
      final headers = {
        'Content-Type': fileName.endsWith('.gz')
            ? 'application/gzip'
            : 'application/json; charset=utf-8',
        if (ifMatch != null && ifMatch.isNotEmpty)
          HttpHeaders.ifMatchHeader: ifMatch,
        if (ifNoneMatch != null && ifNoneMatch.isNotEmpty)
          HttpHeaders.ifNoneMatchHeader: ifNoneMatch,
      };
      var response = await _send(
        client,
        'PUT',
        uri,
        headers: headers,
        body: bytes,
      );
      if (response.status == HttpStatus.notFound ||
          response.status == HttpStatus.conflict) {
        await _ensureDirectory(client, fileName: fileName);
        response = await _send(
          client,
          'PUT',
          uri,
          headers: headers,
          body: bytes,
        );
      }
      _expectStatus(response.status, const {200, 201, 204});
      return response.etag;
    });
  }

  Future<void> delete(String fileName) async {
    config.validate();
    await _withClient((client) async {
      final uri = config.fileUri(fileName);
      final response = await _send(client, 'DELETE', uri);
      _expectStatus(response.status, const {200, 202, 204, 404, 410});
    });
  }

  Future<void> _ensureDirectory(HttpClient client, {String? fileName}) async {
    final directories = config.directoryUris();
    if (fileName != null) {
      config.fileUri(fileName);
      final base = config.targetDirectoryUri();
      final segments = base.pathSegments
          .where((part) => part.isNotEmpty)
          .toList();
      final parts = fileName.split('/');
      for (var index = 1; index < parts.length; index++) {
        directories.add(
          base.replace(pathSegments: [...segments, ...parts.take(index), '']),
        );
      }
    }
    for (final dirUri in directories) {
      final res = await _send(client, 'MKCOL', dirUri);
      if (const {200, 201, 204, 301, 302, 405}.contains(res.status)) {
        continue;
      }
      _expectStatus(res.status, const {201});
    }
  }

  Future<T> _withClient<T>(Future<T> Function(HttpClient client) action) async {
    final client = _httpClientFactory();
    client.connectionTimeout = _timeout;
    if (_coreRequest != null || proxyMode == 'direct') {
      client.findProxy = (_) => 'DIRECT';
    } else if (proxyMode == 'manual') {
      final proxy = Uri.tryParse(proxyUrl);
      final scheme = proxy?.scheme.toLowerCase();
      if (proxy != null &&
          proxy.host.isNotEmpty &&
          (scheme == 'http' || scheme == 'https')) {
        final port = proxy.hasPort
            ? proxy.port
            : (scheme == 'https' ? 443 : 80);
        client.findProxy = (_) => 'PROXY ${proxy.host}:$port';
        if (proxy.userInfo.isNotEmpty) {
          final separator = proxy.userInfo.indexOf(':');
          final username = separator < 0
              ? proxy.userInfo
              : proxy.userInfo.substring(0, separator);
          final password = separator < 0
              ? ''
              : proxy.userInfo.substring(separator + 1);
          client.addProxyCredentials(
            proxy.host,
            port,
            '',
            HttpClientBasicCredentials(
              Uri.decodeComponent(username),
              Uri.decodeComponent(password),
            ),
          );
        }
      } else {
        client.close(force: true);
        throw WebDavException(tr('当前 WebDAV 网络不支持此代理，请使用核心网络或 HTTP 代理'));
      }
    } else if (proxyMode == 'auto') {
      try {
        final system = await AppDevice.channel
            .invokeMapMethod<String, dynamic>('systemProxy')
            .timeout(const Duration(seconds: 2));
        client.findProxy = (uri) {
          final bypass = (system?['bypass'] as List? ?? const [])
              .whereType<String>();
          if (bypass.any(
            (pattern) =>
                uri.host == pattern ||
                pattern.startsWith('*.') &&
                    uri.host.endsWith(pattern.substring(1)),
          )) {
            return 'DIRECT';
          }
          final raw = system?[uri.scheme] ?? system?['http'];
          final proxy = raw is String ? Uri.tryParse(raw) : null;
          return proxy != null &&
                  {'http', 'https'}.contains(proxy.scheme) &&
                  proxy.host.isNotEmpty
              ? 'PROXY ${proxy.host}:${proxy.port}'
              : 'DIRECT';
        };
      } catch (_) {}
    }
    try {
      return await action(client).timeout(_timeout);
    } on WebDavException {
      rethrow;
    } on TimeoutException {
      throw WebDavException(tr('连接 WebDAV 超时，请检查网络与服务器地址'));
    } on HandshakeException {
      throw WebDavException(tr('WebDAV TLS/HTTPS 证书校验失败'));
    } on SocketException catch (error) {
      throw WebDavException(tr('无法连接 WebDAV 服务器：{0}', [error.message]));
    } on HttpException catch (error) {
      throw WebDavException(tr('WebDAV 网络请求失败：{0}', [error.message]));
    } on FormatException catch (error) {
      throw WebDavException(error.message);
    } finally {
      client.close(force: true);
    }
  }

  Future<({int status, String? etag, List<int>? body})> _send(
    HttpClient client,
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
    int? readLimit,
    bool useDigestFallback = false,
    int redirects = 0,
  }) async {
    if (_coreRequest != null) {
      return _sendCore(
        method,
        uri,
        headers: headers,
        body: body,
        readLimit: readLimit,
        redirects: redirects,
      );
    }
    final request = await client.openUrl(method, uri);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    for (final entry in headers.entries) {
      request.headers.set(entry.key, entry.value);
    }
    if (!useDigestFallback && _hasCredentials) {
      request.headers.set(HttpHeaders.authorizationHeader, _basicHeader);
    }
    if (body != null) {
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close();
    if (redirects < 3 &&
        const {301, 302, 307, 308}.contains(response.statusCode)) {
      final location = response.headers.value(HttpHeaders.locationHeader);
      if (location != null && location.isNotEmpty) {
        final next = uri.resolve(location);
        final sameHost =
            next.host == uri.host &&
            (next.port == uri.port ||
                uri.scheme == 'http' &&
                    next.scheme == 'https' &&
                    uri.port == 80 &&
                    next.port == 443);
        final safeScheme =
            next.scheme == uri.scheme ||
            (uri.scheme == 'http' && next.scheme == 'https');
        if (sameHost && safeScheme) {
          if (await _readLimited(response, 65536) == null) {
            throw WebDavException(tr('云端同步文件过大'));
          }
          return _send(
            client,
            method,
            next,
            headers: headers,
            body: body,
            readLimit: readLimit,
            useDigestFallback: useDigestFallback,
            redirects: redirects + 1,
          );
        }
      }
    }
    final wwwAuth = response.headers.value(HttpHeaders.wwwAuthenticateHeader);
    if (!useDigestFallback &&
        _hasCredentials &&
        response.statusCode == HttpStatus.unauthorized &&
        wwwAuth != null &&
        wwwAuth.toLowerCase().contains('digest')) {
      if (await _readLimited(response, 65536) == null) {
        throw WebDavException(tr('云端同步文件过大'));
      }
      final attempted = <String>{};
      client.authenticate = (authUri, scheme, realm) async {
        final key = '${authUri.origin}|$scheme|$realm';
        if (!attempted.add(key)) return false;
        if (scheme.toLowerCase() == 'digest') {
          client.addCredentials(
            authUri,
            realm ?? '',
            HttpClientDigestCredentials(config.username, config.password),
          );
          return true;
        }
        client.addCredentials(
          authUri,
          realm ?? '',
          HttpClientBasicCredentials(config.username, config.password),
        );
        return true;
      };
      return _send(
        client,
        method,
        uri,
        headers: headers,
        body: body,
        readLimit: readLimit,
        useDigestFallback: true,
        redirects: redirects,
      );
    }
    if (readLimit == null) {
      if (await _readLimited(response, 65536) == null) {
        throw WebDavException(tr('云端同步文件过大'));
      }
      return (
        status: response.statusCode,
        etag: response.headers.value(HttpHeaders.etagHeader),
        body: const <int>[],
      );
    }
    final bytes = await _readLimited(response, readLimit);
    return (
      status: response.statusCode,
      etag: response.headers.value(HttpHeaders.etagHeader),
      body: bytes,
    );
  }

  Future<({int status, String? etag, List<int>? body})> _sendCore(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    List<int>? body,
    int? readLimit,
    int redirects = 0,
    int authRetry = 0,
  }) async {
    final requestHeaders = <String, String>{
      ...headers,
      if (_hasCredentials &&
          !headers.containsKey(HttpHeaders.authorizationHeader))
        HttpHeaders.authorizationHeader: _basicHeader,
    };
    final data = await _coreRequest!(
      method,
      uri,
      requestHeaders,
      body,
      readLimit,
    );
    final status = data['status'];
    final rawBody = data['body'];
    final rawHeaders = data['headers'];
    if (status is! int ||
        status < 100 ||
        status > 599 ||
        rawBody is! String ||
        rawBody.length > ((readLimit ?? 65536) + 2) ~/ 3 * 4) {
      throw WebDavException(tr('WebDAV 核心响应无效'));
    }
    final responseHeaders = rawHeaders is Map ? rawHeaders : const {};
    final bytes = base64Decode(rawBody);
    if (bytes.length > (readLimit ?? 65536)) {
      throw WebDavException(tr('云端同步文件过大'));
    }
    final location = responseHeaders['location'];
    if (redirects < 3 &&
        {301, 302, 307, 308}.contains(status) &&
        location is String) {
      final next = uri.resolve(location);
      final sameHost =
          next.host == uri.host &&
          (next.port == uri.port ||
              uri.scheme == 'http' &&
                  next.scheme == 'https' &&
                  uri.port == 80 &&
                  next.port == 443);
      if (sameHost &&
          (next.scheme == uri.scheme ||
              uri.scheme == 'http' && next.scheme == 'https') &&
          next.userInfo.isEmpty) {
        return _sendCore(
          method,
          next,
          headers: headers,
          body: body,
          readLimit: readLimit,
          redirects: redirects + 1,
          authRetry: authRetry,
        );
      }
    }
    final auth = responseHeaders['www-authenticate'];
    if (status == 401 &&
        authRetry == 0 &&
        _hasCredentials &&
        auth is String &&
        auth.toLowerCase().contains('digest')) {
      final digest = webDavDigestAuthorization(
        challenge: auth,
        method: method,
        uri: uri,
        username: config.username,
        password: config.password,
        body: body,
      );
      if (digest != null) {
        return _sendCore(
          method,
          uri,
          headers: {...headers, HttpHeaders.authorizationHeader: digest},
          body: body,
          readLimit: readLimit,
          redirects: redirects,
          authRetry: authRetry + 1,
        );
      }
    }
    return (
      status: status,
      etag: responseHeaders['etag'] is String
          ? responseHeaders['etag'] as String
          : null,
      body: readLimit == null ? const <int>[] : bytes,
    );
  }

  Future<List<int>?> _readLimited(
    HttpClientResponse response,
    int limit,
  ) async {
    if (response.contentLength > limit) return null;
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (buffer.length + chunk.length > limit) return null;
      buffer.add(chunk);
    }
    return buffer.takeBytes();
  }

  void _expectStatus(int status, Set<int> allowed) {
    if (allowed.contains(status)) return;
    switch (status) {
      case HttpStatus.unauthorized:
        throw WebDavException(
          tr('WebDAV 账号或密码错误'),
          statusCode: HttpStatus.unauthorized,
        );
      case HttpStatus.forbidden:
        throw WebDavException(
          tr('WebDAV 没有访问或写入权限'),
          statusCode: HttpStatus.forbidden,
        );
      case HttpStatus.notFound:
        throw WebDavException(
          tr('WebDAV 路径不存在，请检查服务器地址'),
          statusCode: HttpStatus.notFound,
        );
      case HttpStatus.preconditionFailed:
        throw WebDavException(
          tr('云端文件已被其他设备更新，正在重新合并'),
          statusCode: HttpStatus.preconditionFailed,
        );
      case HttpStatus.tooManyRequests:
        throw WebDavException(
          tr('WebDAV 请求过于频繁，请稍后再试'),
          statusCode: HttpStatus.tooManyRequests,
        );
      case HttpStatus.insufficientStorage:
        throw WebDavException(
          tr('WebDAV 云端存储空间不足'),
          statusCode: HttpStatus.insufficientStorage,
        );
      default:
        throw WebDavException(
          tr('WebDAV 请求失败（HTTP {0}）', [status]),
          statusCode: status,
        );
    }
  }
}
