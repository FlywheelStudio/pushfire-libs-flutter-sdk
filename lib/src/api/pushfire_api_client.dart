import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import '../config/pushfire_config.dart';
import '../exceptions/pushfire_exceptions.dart';
import '../utils/logger.dart';

/// HTTP client for PushFire API
class PushFireApiClient {
  final PushFireConfig _config;
  late final http.Client _httpClient;

  PushFireApiClient(this._config, {http.Client? httpClient}) {
    _httpClient = httpClient ?? http.Client();
  }

  /// HTTP header that carries the identity hash (decision 047).
  static const String identityHashHeader = 'X-PushFire-Identity-Hash';

  /// Endpoints that name a subscriber and accept [identityHashHeader].
  ///
  /// `register-device` and `update-device` name no subscriber, so the header
  /// is never sent on them, even when a caller passes a hash.
  static const Set<String> identityEndpoints = {
    'login-subscriber',
    'logout-subscriber',
    'update-subscriber',
    'add-subscriber-tag',
    'update-subscriber-tag',
    'remove-subscriber-tag',
  };

  /// Headers for one request. [identityHash] is attached only on
  /// [identityEndpoints].
  Map<String, String> _headers(String endpoint, String? identityHash) => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': 'Bearer ${_config.apiKey}',
        if (identityHash != null &&
            identityHash.isNotEmpty &&
            identityEndpoints.contains(endpoint))
          identityHashHeader: identityHash,
      };

  /// Make a POST request
  ///
  /// [identityHash] becomes the [identityHashHeader] on [identityEndpoints].
  Future<Map<String, dynamic>> post(
    String endpoint,
    Map<String, dynamic> data, {
    String? identityHash,
  }) async {
    return _makeRequest('POST', endpoint, data, identityHash);
  }

  /// Make a PATCH request
  ///
  /// [identityHash] becomes the [identityHashHeader] on [identityEndpoints].
  Future<Map<String, dynamic>> patch(
    String endpoint,
    Map<String, dynamic> data, {
    String? identityHash,
  }) async {
    return _makeRequest('PATCH', endpoint, data, identityHash);
  }

  /// Make a DELETE request
  ///
  /// [identityHash] becomes the [identityHashHeader] on [identityEndpoints].
  Future<Map<String, dynamic>> delete(
    String endpoint,
    Map<String, dynamic> data, {
    String? identityHash,
  }) async {
    return _makeRequest('DELETE', endpoint, data, identityHash);
  }

  /// Make an HTTP request
  Future<Map<String, dynamic>> _makeRequest(
    String method,
    String endpoint,
    Map<String, dynamic> data,
    String? identityHash,
  ) async {
    final url = Uri.parse('${_config.baseUrl}$endpoint');
    final body = json.encode(data);
    final headers = _headers(endpoint, identityHash);

    // Field names only: bodies carry the FCM token, email, phone and tag
    // values. The identity hash header is never logged.
    PushFireLogger.logApiRequest(method, url.toString(), data);

    try {
      late http.Response response;

      switch (method) {
        case 'POST':
          response = await _httpClient
              .post(url, headers: headers, body: body)
              .timeout(Duration(seconds: _config.timeoutSeconds));
          break;
        case 'PATCH':
          response = await _httpClient
              .patch(url, headers: headers, body: body)
              .timeout(Duration(seconds: _config.timeoutSeconds));
          break;
        case 'DELETE':
          response = await _httpClient
              .delete(url, headers: headers, body: body)
              .timeout(Duration(seconds: _config.timeoutSeconds));
          break;
        default:
          throw PushFireApiException('Unsupported HTTP method: $method');
      }

      PushFireLogger.logApiResponse(
        method,
        url.toString(),
        response.statusCode,
        response.body,
      );

      return _handleResponse(method, endpoint, response);
    } on PushFireException {
      rethrow;
    } on TimeoutException catch (e) {
      final message =
          'Request to $method $endpoint timed out after ${_config.timeoutSeconds}s';
      PushFireLogger.error(message, e);
      throw PushFireNetworkException(message, originalError: e);
    } on SocketException catch (e) {
      PushFireLogger.error(
          'Network error during $method $endpoint: ${e.message}', e);
      throw PushFireNetworkException(
        'Network error: ${e.message}',
        originalError: e,
      );
    } on HttpException catch (e) {
      PushFireLogger.error(
          'HTTP error during $method $endpoint: ${e.message}', e);
      throw PushFireNetworkException(
        'HTTP error: ${e.message}',
        originalError: e,
      );
    } catch (e) {
      PushFireLogger.error('Unexpected error during $method $endpoint', e);
      throw PushFireApiException(
        'Unexpected error: $e',
        originalError: e,
      );
    }
  }

  /// Handle HTTP response
  Map<String, dynamic> _handleResponse(
    String method,
    String endpoint,
    http.Response response,
  ) {
    final statusCode = response.statusCode;
    final body = response.body;

    // Success status codes
    if (statusCode >= 200 && statusCode < 300) {
      if (body.isEmpty) {
        return {'success': true};
      }

      try {
        final decoded = json.decode(body) as Map<String, dynamic>;
        return decoded;
      } catch (e) {
        PushFireLogger.warning(
            'Failed to decode response body (${body.length} characters)', e);
        return {'success': true, 'raw_response': body};
      }
    }

    // Error status codes
    String errorMessage;
    String? errorCode;

    try {
      final decoded = json.decode(body);
      if (decoded is Map<String, dynamic>) {
        final parsed = parseErrorBody(decoded);
        errorMessage = parsed.message ?? body.trim();
        errorCode = parsed.code;
      } else {
        // Valid JSON but not an object (array, string, number) — show it raw.
        errorMessage = body.trim();
      }
    } catch (_) {
      // Body is not JSON (e.g. an HTML gateway page) — show it raw.
      errorMessage = body.trim();
    }

    // Last resort when the response body is empty/blank.
    if (errorMessage.isEmpty) {
      errorMessage = 'API request failed with status $statusCode';
    }

    PushFireLogger.logApiError(
        method, endpoint, statusCode, errorCode, errorMessage);

    // Terminal: the caller must get a new hash from its server. Typed so the
    // app can catch it, and so no retry or device recovery runs on it.
    if (PushFireIdentityVerificationException.matches(statusCode, errorCode)) {
      throw PushFireIdentityVerificationException.fromCode(
        errorCode!,
        errorMessage,
        responseBody: body,
      );
    }

    throw PushFireApiException(
      errorMessage,
      code: errorCode,
      statusCode: statusCode,
      responseBody: body,
    );
  }

  /// Reads the code and message of an API error body.
  ///
  /// The API (backend PR #199 and later) sends
  /// `{"error": "...", "errors": [{"code": "...", "message": "..."}]}`. Older
  /// backends send `{"error": "..."}` or `{"message": "..."}`, and validation
  /// errors `{"errors": [{"path": "...", "message": "..."}]}`.
  ///
  /// Order: `errors[0].code` and the joined `errors[].message`, then `message`,
  /// then `error`. The code falls back to a top-level `code` string. A value of
  /// an unexpected type is ignored, never cast, so an unknown shape cannot
  /// throw.
  @visibleForTesting
  static ({String? code, String? message}) parseErrorBody(
      Map<String, dynamic> decoded) {
    final errors = decoded['errors'];
    String? code;
    if (errors is List) {
      for (final entry in errors) {
        if (entry is Map && entry['code'] is String) {
          code = entry['code'] as String;
          break;
        }
      }
    }
    final topCode = decoded['code'];
    code ??= topCode is String ? topCode : null;

    final message = _extractErrorsList(errors) ??
        _nonEmptyString(decoded['message']) ??
        _nonEmptyString(decoded['error']);
    return (code: code, message: message);
  }

  static String? _nonEmptyString(dynamic value) =>
      value is String && value.isNotEmpty ? value : null;

  /// Extract and join messages from an `errors` array, e.g.
  /// `{"errors":[{"path":"data.phone","message":"Phone is required"}]}`.
  /// Returns null when [errors] is not a non-empty list carrying messages.
  static String? _extractErrorsList(dynamic errors) {
    if (errors is! List || errors.isEmpty) return null;
    final messages = errors
        .whereType<Map>()
        .map((e) => e['message'])
        .whereType<String>()
        .where((m) => m.isNotEmpty)
        .toList();
    return messages.isEmpty ? null : messages.join('; ');
  }

  /// Dispose the HTTP client
  void dispose() {
    _httpClient.close();
  }
}
