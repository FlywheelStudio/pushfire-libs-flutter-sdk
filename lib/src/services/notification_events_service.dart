import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;

import '../models/notification_opened.dart';
import '../utils/logger.dart';
import 'message_analytics_service.dart';

/// Connects the FirebaseMessaging message streams to the app and to push
/// analytics (issue #22 and backend decision 051; push receipts, backend decision 049).
///
/// - A tap while the app runs in the background ([onMessageOpenedApp]):
///   report `opened` and emit [onNotificationOpened].
/// - A tap that started the app: [initialNotification] reads it on request,
///   reports `opened` once, and returns the same value on every call.
/// - A push received while the app is in the foreground ([onMessage]):
///   report `delivered` (origin `app`).
///
/// Takes the streams as arguments so tests run with no Firebase. Nothing
/// here throws into the host app.
class NotificationEventsService {
  final MessageAnalyticsService _analytics;
  final Future<RemoteMessage?> Function() _getInitialMessage;
  final _opened = StreamController<PushFireNotificationOpened>.broadcast();
  final List<StreamSubscription<RemoteMessage>> _subscriptions = [];
  Future<PushFireNotificationOpened?>? _initial;

  NotificationEventsService(
    this._analytics, {
    required Stream<RemoteMessage> onMessage,
    required Stream<RemoteMessage> onMessageOpenedApp,
    required Future<RemoteMessage?> Function() getInitialMessage,
  }) : _getInitialMessage = getInitialMessage {
    _subscriptions.add(onMessage.listen(
      (message) => unawaited(_analytics.recordDelivered(message.data)),
      onError: (Object e) => PushFireLogger.warning('onMessage error', e),
    ));
    _subscriptions.add(onMessageOpenedApp.listen(
      _handleOpened,
      onError: (Object e) =>
          PushFireLogger.warning('onMessageOpenedApp error', e),
    ));
  }

  /// Taps on a notification while the app runs in the background.
  Stream<PushFireNotificationOpened> get onNotificationOpened => _opened.stream;

  void _handleOpened(RemoteMessage message) {
    unawaited(_analytics.recordOpened(message.data));
    if (_opened.isClosed) return;
    _opened.add(PushFireNotificationOpened.fromRemoteMessage(message));
  }

  /// The notification whose tap started the app, or null.
  ///
  /// FirebaseMessaging returns the initial message once. This reads it on the
  /// first call, reports `opened`, and returns the same value on every later
  /// call. The SDK never reads it on its own (decision 007).
  Future<PushFireNotificationOpened?> initialNotification() =>
      _initial ??= _readInitial();

  Future<PushFireNotificationOpened?> _readInitial() async {
    try {
      final message = await _getInitialMessage();
      if (message == null) return null;
      unawaited(_analytics.recordOpened(message.data));
      return PushFireNotificationOpened.fromRemoteMessage(message);
    } catch (e) {
      PushFireLogger.warning('Could not read the initial message', e);
      return null;
    }
  }

  /// Report `opened` for a message the app read itself, for example from
  /// `FirebaseMessaging.instance.getInitialMessage()` or a local
  /// notification. A second report of the same message is not sent twice.
  Future<void> reportOpened(RemoteMessage message) =>
      _analytics.recordOpened(message.data);

  /// Report `delivered` for a message the app received on another path.
  Future<void> reportDelivered(RemoteMessage message) =>
      _analytics.recordDelivered(message.data);

  void dispose() {
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _subscriptions.clear();
    _opened.close();
  }
}
