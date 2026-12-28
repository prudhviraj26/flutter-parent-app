import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'device_info_service.dart';

class NetworkUnavailable implements Exception {
  @override
  String toString() =>
      'Unable to connect to server. Please check your internet connection.';
}

class ApiFailure implements Exception {
  final int status;
  final String message;
  const ApiFailure(this.status, this.message);
  bool get denied => status == 401 || status == 403;
  @override
  String toString() => 'Exception: $message';
}

class ApiService {
  // Base URL for API
  static String get baseUrl {
    if (kDebugMode && const bool.fromEnvironment('LOCAL_EXAM_REVIEW')) {
      return 'http://10.0.2.2:3310/v1';
    }
    return 'https://school.veyho.com/v1';
  }

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );
  static const String _tokenKey = 'veyho_parent_access_token';
  static const String _refreshTokenKey = 'veyho_parent_refresh_token';

  static Completer<bool>? _refreshCompleter;

  // A login or logout ends ownership of outstanding retries and token renewals.
  static Object _session = Object();

  static void _changeSession() {
    _session = Object();
    for (final client in _clients.toList()) {
      if (_clients.remove(client)) client.close();
    }
    _refreshCompleter = null;
  }

  // Save Tokens securely
  static Future<void> saveTokens({
    required String accessToken,
    String? refreshToken,
  }) async {
    _changeSession();
    await _writeTokens(accessToken, refreshToken);
  }

  static Future<void> _writeTokens(
    String accessToken,
    String? refreshToken,
  ) async {
    final owner = _session;
    try {
      await _storage.write(key: _tokenKey, value: accessToken);
      if (owner != _session) return;
      if (refreshToken != null && refreshToken.isNotEmpty) {
        await _storage.write(key: _refreshTokenKey, value: refreshToken);
      }
    } catch (e) {
      debugPrint('[ApiService] Keystore saveTokens error: $e');
    }
  }

  // Get Access Token
  static Future<String?> getToken() async {
    try {
      return await _storage.read(key: _tokenKey);
    } catch (e) {
      debugPrint('[ApiService] Keystore getToken error: $e');
      return null;
    }
  }

  // Get Refresh Token
  static Future<String?> getRefreshToken() async {
    try {
      return await _storage.read(key: _refreshTokenKey);
    } catch (e) {
      debugPrint('[ApiService] Keystore getRefreshToken error: $e');
      return null;
    }
  }

  // Clear Tokens
  static Future<void> clearTokens() async {
    _changeSession();
    final owner = _session;
    try {
      await _storage.delete(key: _tokenKey);
      if (owner != _session) return;
      await _storage.delete(key: _refreshTokenKey);
    } catch (e) {
      debugPrint('[ApiService] Keystore clearTokens error: $e');
    }
  }

  // Silent Token Renewal
  static Future<bool> refreshTokenSilently() async {
    // If a refresh is already in progress, await its completion
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<bool>();
    _refreshCompleter = completer;
    final owner = _session;

    try {
      final refreshToken = await getRefreshToken();
      if (owner != _session || refreshToken == null || refreshToken.isEmpty) {
        if (!completer.isCompleted) completer.complete(false);
        return false;
      }

      final url = Uri.parse('$baseUrl/auth/refresh');
      final res = await transfer(
        const Duration(seconds: 12),
        (client) => client.post(
          url,
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'x-refresh-token': refreshToken,
            'x-app-context': 'parent',
          },
          body: jsonEncode({'refreshToken': refreshToken, 'app': 'parent'}),
        ),
      );

      if (owner != _session) return false;
      if (res.statusCode >= 200 && res.statusCode < 300) {
        final body = jsonDecode(res.body);
        if (body is Map<String, dynamic> && body['accessToken'] != null) {
          final newAccess = body['accessToken'] as String;
          final newRefresh = body['refreshToken'] as String? ?? refreshToken;
          await _writeTokens(newAccess, newRefresh);
          if (owner != _session) return false;
          debugPrint('Parent App silent token refresh succeeded');
          if (!completer.isCompleted) completer.complete(true);
          return true;
        }
      } else if (res.statusCode == 401 || res.statusCode == 403) {
        debugPrint('Parent App refresh rejected: ${res.statusCode}');
        try {
          final errBody = jsonDecode(res.body);
          final msg = (errBody['message'] ?? errBody['error'] ?? '')
              .toString()
              .toLowerCase();
          if (msg.contains('session expired or revoked') ||
              msg.contains('invalid or expired refresh token')) {
            await clearTokens();
          }
        } catch (_) {}
      }
    } catch (e) {
      debugPrint(
        'Parent App silent token refresh network issue (tokens kept): $e',
      );
    } finally {
      if (!completer.isCompleted) {
        completer.complete(false);
      }
      if (_refreshCompleter == completer) _refreshCompleter = null;
    }
    return false;
  }

  // Headers Helper
  static Future<Map<String, String>> _getHeaders({
    bool requireAuth = true,
  }) async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };

    if (requireAuth) {
      final token = await getToken();
      if (token != null && token.isNotEmpty) {
        headers['Authorization'] = 'Bearer $token';
      }
    }

    try {
      final telemetry = await DeviceInfoService.getDeviceTelemetry();
      if (telemetry.deviceUuid.isNotEmpty) {
        headers['x-device-uuid'] = telemetry.deviceUuid;
      }
    } catch (_) {}

    return headers;
  }

  static Future<dynamic> get(
    String endpoint, {
    bool requireAuth = true,
    bool isRetry = false,
  }) => _request('GET', endpoint, requireAuth, isRetry);

  static Future<dynamic> post(
    String endpoint,
    Map<String, dynamic> body, {
    bool requireAuth = true,
    bool isRetry = false,
  }) => _request('POST', endpoint, requireAuth, isRetry, body);

  static Future<dynamic> patch(
    String endpoint,
    Map<String, dynamic> body, {
    bool requireAuth = true,
    bool isRetry = false,
  }) => _request('PATCH', endpoint, requireAuth, isRetry, body);

  static Future<dynamic> delete(
    String endpoint, {
    bool requireAuth = true,
    bool isRetry = false,
  }) => _request('DELETE', endpoint, requireAuth, isRetry);

  static final _clients = <http.Client>{};

  // Bound the whole transfer, including reading the response body. Closing
  // the dedicated client also stops socket work after a timeout on mobile.
  static Future<http.Response> transfer(
    Duration limit,
    Future<http.Response> Function(http.Client) send,
  ) async {
    final client = http.Client();
    _clients.add(client);
    try {
      return await send(client).timeout(limit);
    } on TimeoutException {
      throw NetworkUnavailable();
    } on IOException {
      throw NetworkUnavailable();
    } on http.ClientException {
      throw NetworkUnavailable();
    } finally {
      if (_clients.remove(client)) client.close();
    }
  }

  static Future<dynamic> _request(
    String method,
    String endpoint,
    bool requireAuth,
    bool isRetry, [
    Map<String, dynamic>? body,
  ]) async {
    final url = Uri.parse('$baseUrl$endpoint');
    final owner = _session;
    final encoded = body == null ? null : jsonEncode(body);
    final read = method == 'GET';
    final large =
        url.path.endsWith('/broadcasts') || url.path.endsWith('/gallery');
    final limit = Duration(
      seconds: !read
          ? 30
          : large
          ? 45
          : 20,
    );
    // Polling already has a retry cadence. Avoid replaying downloads, large
    // feeds, authentication, mutations or requests with server-directed waits.
    final transientRetry =
        read &&
        !isRetry &&
        const {
          'me',
          'academic-years',
          'holidays',
          'attendance',
          'events',
          'health',
          'teachers',
          'exam-results',
          'fees',
          'my-books',
        }.contains(url.pathSegments.last);
    var renewed = isRetry;
    var retried = false;
    while (true) {
      final headers = await _getHeaders(requireAuth: requireAuth);
      if (owner != _session) throw StateError('Session ended');
      final response = await transfer(limit, (client) {
        switch (method) {
          case 'GET':
            return client.get(url, headers: headers);
          case 'POST':
            return client.post(url, headers: headers, body: encoded);
          case 'PATCH':
            return client.patch(url, headers: headers, body: encoded);
          case 'DELETE':
            return client.delete(url, headers: headers);
          default:
            throw UnsupportedError(method);
        }
      });
      if (owner != _session) throw StateError('Session ended');
      if (response.statusCode == 401 && requireAuth && !renewed) {
        renewed = true;
        if (await refreshTokenSilently() && owner == _session) continue;
      }
      if (transientRetry &&
          !retried &&
          !renewed &&
          const {502, 503, 504}.contains(response.statusCode) &&
          !response.headers.containsKey('retry-after')) {
        retried = true;
        await Future<void>.delayed(
          Duration(milliseconds: 400 + Random().nextInt(401)),
        );
        if (owner != _session) throw StateError('Session ended');
        continue;
      }
      return _processResponse(response);
    }
  }

  // Response Processing
  static dynamic _processResponse(http.Response response) {
    final statusCode = response.statusCode;
    final responseBody = response.body;

    dynamic jsonBody;
    try {
      jsonBody = jsonDecode(responseBody);
    } catch (_) {
      jsonBody = responseBody;
    }

    if (statusCode >= 200 && statusCode < 300) {
      return jsonBody;
    } else {
      String errorMessage = 'An error occurred';
      if (jsonBody is Map<String, dynamic>) {
        errorMessage =
            jsonBody['message']?.toString() ??
            jsonBody['error']?.toString() ??
            errorMessage;
      }
      throw ApiFailure(
        statusCode,
        statusCode >= 500 ? 'Service temporarily unavailable.' : errorMessage,
      );
    }
  }

  // Legal & Clickwrap Endpoints
  static Future<Map<String, dynamic>?> fetchActiveLegalDocuments() async {
    try {
      final res = await get('/legal/active', requireAuth: false);
      if (res is Map<String, dynamic>) {
        return res;
      }
    } catch (e) {
      debugPrint('[ApiService] Failed to fetch active legal documents: $e');
    }
    return null;
  }

  static Future<bool> recordLegalConsent({
    required List<Map<String, dynamic>> consents,
    String? deviceUuid,
    String? deviceToken,
  }) async {
    try {
      final payload = <String, dynamic>{'consents': consents};
      if (deviceUuid != null) payload['deviceUuid'] = deviceUuid;
      if (deviceToken != null) payload['deviceToken'] = deviceToken;

      final res = await post('/legal/consent', payload, requireAuth: true);
      return res != null && res['success'] == true;
    } catch (e) {
      debugPrint('[ApiService] Failed to record legal consent: $e');
      return false;
    }
  }

  // Device Token & Push Registration
  static Future<bool> registerDeviceToken({
    required String deviceToken,
    required String platform,
    String? deviceUuid,
    String? deviceModel,
    String? deviceManufacturer,
    String? osVersion,
    String? appVersion,
    String? locale,
    String? timezone,
  }) async {
    try {
      final payload = <String, dynamic>{
        'deviceToken': deviceToken,
        'platform': platform,
      };
      if (deviceUuid != null) payload['deviceUuid'] = deviceUuid;
      if (deviceModel != null) payload['deviceModel'] = deviceModel;
      if (deviceManufacturer != null) {
        payload['deviceManufacturer'] = deviceManufacturer;
      }
      if (osVersion != null) payload['osVersion'] = osVersion;
      if (appVersion != null) payload['appVersion'] = appVersion;
      if (locale != null) payload['locale'] = locale;
      if (timezone != null) payload['timezone'] = timezone;

      await post('/communication/device-token', payload, requireAuth: true);
      return true;
    } catch (e) {
      debugPrint('[ApiService] Failed to register device token: $e');
      return false;
    }
  }

  static Future<bool> removeDeviceToken(String deviceToken) async {
    try {
      await post('/communication/device-token/remove', {
        'deviceToken': deviceToken,
      }, requireAuth: true);
      return true;
    } catch (e) {
      debugPrint('[ApiService] Failed to remove device token: $e');
      return false;
    }
  }

  // Upload Multipart File
  static Future<dynamic> uploadMultipart(
    String endpoint, {
    required File file,
    String fieldName = 'file',
    bool requireAuth = true,
    bool isRetry = false,
  }) async {
    try {
      final url = Uri.parse('$baseUrl$endpoint');
      final owner = _session;
      final request = http.MultipartRequest('POST', url);

      if (requireAuth) {
        final token = await getToken();
        if (token != null && token.isNotEmpty) {
          request.headers['Authorization'] = 'Bearer $token';
        }
      }

      final filename = file.path.split(Platform.pathSeparator).last;
      request.files.add(
        await http.MultipartFile.fromPath(
          fieldName,
          file.path,
          filename: filename,
        ),
      );

      if (requireAuth && owner != _session) throw StateError('Session ended');
      final response = await transfer(const Duration(seconds: 60), (
        client,
      ) async {
        return http.Response.fromStream(await client.send(request));
      });
      if (owner != _session) return null;

      if (owner == _session &&
          response.statusCode == 401 &&
          requireAuth &&
          !isRetry) {
        final renewed = await refreshTokenSilently();
        if (renewed && owner == _session) {
          return await uploadMultipart(
            endpoint,
            file: file,
            fieldName: fieldName,
            requireAuth: requireAuth,
            isRetry: true,
          );
        }
      }

      if (response.statusCode >= 200 && response.statusCode < 300) {
        if (response.body.isNotEmpty) {
          return jsonDecode(response.body);
        }
        return {'success': true};
      }
      return null;
    } catch (e) {
      debugPrint('[ApiService] uploadMultipart error: $e');
      return null;
    }
  }
}
