import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import '../api/pushfire_api_client.dart';
import '../exceptions/pushfire_exceptions.dart';
import '../utils/logger.dart';
import '../utils/notification_extension_detector.dart';

/// Reports push `opened` and `delivered` events to PushFire.
///
/// Events go to a queue in SharedPreferences first, then to
/// `track-message-events` in batches. The queue survives an app restart, so an
/// event recorded offline is sent at the next launch or resume.
///
/// No method of this class throws: a reporting failure must not reach the
/// host app.
class MessageAnalyticsService {
  /// The key PushFire adds to the `data` of every push.
  static const String messageIdKey = 'pf_mid';

  static const String endpoint = 'track-message-events';
  static const String typeOpened = 'opened';
  static const String typeDelivered = 'delivered';
  static const String originApp = 'app';

  /// SharedPreferences key of the unsent events (a JSON list).
  static const String queueKey = 'pushfire_message_events';

  /// SharedPreferences key of the last capability report the server accepted.
  static const String reportedCapabilitiesKey =
      'pushfire_reported_capabilities';

  /// The queue keeps the newest [maxQueuedEvents] events.
  static const int maxQueuedEvents = 200;

  /// The API accepts at most [maxEventsPerRequest] events per call.
  static const int maxEventsPerRequest = 100;

  /// The API refuses a longer message ID (`messageId` max 100).
  static const int _maxMessageIdLength = 100;
  static const int _maxSentKeys = 500;

  final PushFireApiClient _apiClient;
  final Future<String?> Function() _getDeviceId;
  final Future<bool?> Function() _detectNotificationExtension;
  final bool _isIOS;
  final DateTime Function() _clock;

  /// True after the server answered `403 feature_disabled`. Stays true until
  /// the next launch, because the service is created once per launch.
  bool _disabled = false;

  /// Events the server accepted in this launch. A second report of the same
  /// tap (the SDK listener and the host app both report it) is not sent again.
  final Set<String> _sentKeys = <String>{};

  bool _extensionDetected = false;
  bool? _hasNotificationExtension;

  Future<void>? _flushing;
  bool _flushRequested = false;
  Future<void> _storageLock = Future<void>.value();

  MessageAnalyticsService(
    this._apiClient, {
    required Future<String?> Function() getDeviceId,
    Future<bool?> Function()? detectNotificationExtension,
    bool? isIOS,
    DateTime Function()? clock,
  })  : _getDeviceId = getDeviceId,
        _detectNotificationExtension =
            detectNotificationExtension ?? NotificationExtensionDetector.detect,
        _isIOS = isIOS ?? Platform.isIOS,
        _clock = clock ?? DateTime.now;

  /// True after the server said push analytics is off for the project.
  bool get isDisabled => _disabled;

  /// Reads the PushFire message ID from the `data` of a push.
  ///
  /// Returns null when [data] is not from PushFire: no `pf_mid`, or a value
  /// that is not a non-empty string of a sane length.
  static String? messageIdFrom(Map<dynamic, dynamic>? data) {
    if (data == null) return null;
    final value = data[messageIdKey];
    if (value is! String) return null;
    final id = value.trim();
    if (id.isEmpty || id.length > _maxMessageIdLength) return null;
    return id;
  }

  /// Records `opened` for a push the user tapped. Ignores a push that is not
  /// from PushFire.
  Future<void> recordOpened(Map<dynamic, dynamic>? data) =>
      _recordFromData(data, typeOpened);

  /// Records `delivered` for a push the app received in the foreground.
  /// Ignores a push that is not from PushFire.
  Future<void> recordDelivered(Map<dynamic, dynamic>? data) =>
      _recordFromData(data, typeDelivered);

  Future<void> _recordFromData(Map<dynamic, dynamic>? data, String type) async {
    String? messageId;
    try {
      messageId = messageIdFrom(data);
    } catch (_) {
      messageId = null;
    }
    if (messageId == null) return;
    await record(messageId, type);
  }

  /// Adds one event to the queue and sends the queue.
  ///
  /// The queue holds one event per ([messageId], [type]). When the queue is
  /// full, the oldest event is dropped.
  Future<void> record(String messageId, String type) async {
    try {
      if (_disabled) return;
      final key = _keyOf(messageId, type);
      if (_sentKeys.contains(key)) return;

      final added = await _locked(() async {
        final queue = await _readQueue();
        if (queue.any((e) => _keyOf(e['messageId'], e['type']) == key)) {
          return false;
        }
        queue.add({
          'messageId': messageId,
          'type': type,
          'occurredAt': _timestamp(),
          'origin': originApp,
        });
        if (queue.length > maxQueuedEvents) {
          queue.removeRange(0, queue.length - maxQueuedEvents);
        }
        await _writeQueue(queue);
        return true;
      });
      if (!added) return;

      PushFireLogger.info('Queued push event: $type $messageId');
      await flush();
    } catch (e) {
      PushFireLogger.warning('Failed to record push event', e);
    }
  }

  /// Sends the queued events, and the capability report when it is due.
  ///
  /// One send runs at a time. A call that arrives during a send joins it, and
  /// the send runs once more for what the call added.
  Future<void> flush() {
    final running = _flushing;
    if (running != null) {
      _flushRequested = true;
      return running;
    }
    final flush = _runFlush().whenComplete(() => _flushing = null);
    _flushing = flush;
    return flush;
  }

  Future<void> _runFlush() async {
    try {
      // A background isolate (see PushFireSDK.handleBackgroundMessage) can
      // have added events. SharedPreferences caches values per isolate, so
      // read them from the platform again.
      try {
        await (await SharedPreferences.getInstance()).reload();
      } catch (_) {
        // Keep the cached values.
      }
      while (true) {
        _flushRequested = false;
        if (_disabled) return;

        final deviceId = await _getDeviceId();
        final batch = await _locked(() async =>
            (await _readQueue()).take(maxEventsPerRequest).toList());

        Map<String, dynamic>? capabilities;
        String? signature;
        var capabilitiesDue = false;
        if (deviceId != null) {
          capabilities = await _capabilities();
          signature = '$deviceId|${json.encode(capabilities)}';
          final prefs = await SharedPreferences.getInstance();
          capabilitiesDue =
              prefs.getString(reportedCapabilitiesKey) != signature;
        }

        if (batch.isEmpty && !capabilitiesDue) {
          if (_flushRequested) continue;
          return;
        }

        final data = <String, dynamic>{
          if (deviceId != null) 'deviceId': deviceId,
          if (capabilitiesDue) 'capabilities': capabilities,
          'events': batch,
        };

        try {
          await _apiClient.post(endpoint, {'data': data});
        } on PushFireApiException catch (e) {
          if (e.statusCode == 403 && e.code == 'feature_disabled') {
            // Push analytics is off for this project. Drop the queue and stay
            // silent until the next launch. The server still recorded the
            // capabilities (decision 049), so do not send them again.
            _disabled = true;
            await _locked(() => _writeQueue(const []));
            if (capabilitiesDue) {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString(reportedCapabilitiesKey, signature!);
            }
            PushFireLogger.info(
                'Push analytics is off for this project - dropped the queue');
            return;
          }
          PushFireLogger.warning(
              'Failed to send push events - kept for the next launch or resume',
              e);
          return;
        } catch (e) {
          PushFireLogger.warning(
              'Failed to send push events - kept for the next launch or resume',
              e);
          return;
        }

        final sent = batch.map((e) => _keyOf(e['messageId'], e['type']));
        _rememberSent(sent);
        await _locked(() async {
          final sentKeys = sent.toSet();
          final queue = await _readQueue();
          queue.removeWhere(
              (e) => sentKeys.contains(_keyOf(e['messageId'], e['type'])));
          await _writeQueue(queue);
        });
        if (capabilitiesDue) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(reportedCapabilitiesKey, signature!);
        }
      }
    } catch (e) {
      PushFireLogger.warning('Failed to send push events', e);
    }
  }

  /// Removes the queue and the stored capability report.
  Future<void> clear() async {
    try {
      await _locked(() async {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(queueKey);
        await prefs.remove(reportedCapabilitiesKey);
      });
      _sentKeys.clear();
    } catch (e) {
      PushFireLogger.warning('Failed to clear push events', e);
    }
  }

  /// What this SDK can report. `notificationExtension` is iOS only, and is
  /// left out when the app bundle cannot be read.
  Future<Map<String, dynamic>> _capabilities() async {
    final capabilities = <String, dynamic>{'pushAnalytics': true};
    if (!_isIOS) return capabilities;
    if (!_extensionDetected) {
      try {
        _hasNotificationExtension = await _detectNotificationExtension();
      } catch (_) {
        _hasNotificationExtension = null;
      }
      _extensionDetected = true;
    }
    final hasExtension = _hasNotificationExtension;
    if (hasExtension != null) {
      capabilities['notificationExtension'] = hasExtension;
    }
    return capabilities;
  }

  static String _keyOf(Object? messageId, Object? type) => '$type|$messageId';

  /// ISO-8601 UTC with milliseconds, for example `2026-12-02T10:00:00.000Z`.
  String _timestamp() {
    final now = _clock().toUtc();
    return DateTime.fromMillisecondsSinceEpoch(now.millisecondsSinceEpoch,
            isUtc: true)
        .toIso8601String();
  }

  void _rememberSent(Iterable<String> keys) {
    _sentKeys.addAll(keys);
    while (_sentKeys.length > _maxSentKeys) {
      _sentKeys.remove(_sentKeys.first);
    }
  }

  /// Runs [action] after every earlier storage action, so two read-then-write
  /// sequences on the queue cannot interleave.
  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _storageLock.then((_) => action());
    _storageLock = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  Future<List<Map<String, dynamic>>> _readQueue() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(queueKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = json.decode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .where((e) => e['messageId'] is String && e['type'] is String)
          .map((e) => e.cast<String, dynamic>())
          .toList();
    } catch (_) {
      // A corrupt queue is dropped, not repaired.
      return [];
    }
  }

  Future<void> _writeQueue(List<Map<String, dynamic>> queue) async {
    final prefs = await SharedPreferences.getInstance();
    if (queue.isEmpty) {
      await prefs.remove(queueKey);
    } else {
      await prefs.setString(queueKey, json.encode(queue));
    }
  }
}
