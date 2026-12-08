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
/// - A tap that started the app: [start] reads it once at initialize
///   (decision 007), reports `opened` once, and emits it on
///   [onNotificationOpened]. When nobody listens yet, the event waits for the
///   first listener. [initialNotification] returns the same value on every
///   call and sends no second receipt.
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

  /// The cold-start tap, kept until the first listener subscribes.
  PushFireNotificationOpened? _pendingInitial;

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

  /// Every notification tap: the one that started the app and each tap
  /// while the app runs in the background.
  ///
  /// The cold-start tap goes to the first listener, also when it subscribes
  /// after [start]. Later listeners get only later taps.
  Stream<PushFireNotificationOpened> get onNotificationOpened =>
      Stream<PushFireNotificationOpened>.multi((controller) {
        final pending = _pendingInitial;
        _pendingInitial = null;
        if (pending != null) controller.add(pending);
        final subscription = _opened.stream.listen(controller.add,
            onError: controller.addError, onDone: controller.close);
        controller.onCancel = subscription.cancel;
      });

  void _handleOpened(RemoteMessage message) {
    unawaited(_analytics.recordOpened(message.data));
    if (_opened.isClosed) return;
    _opened.add(PushFireNotificationOpened.fromRemoteMessage(message));
  }

  /// Read the tap that started the app, report `opened`, and emit it on
  /// [onNotificationOpened] (decision 007). Called once by initialize.
  Future<void> start() async {
    final initial = await initialNotification();
    if (initial == null || _opened.isClosed) return;
    if (_opened.hasListener) {
      _opened.add(initial);
    } else {
      _pendingInitial = initial;
    }
  }

  /// The notification whose tap started the app, or null.
  ///
  /// FirebaseMessaging returns the initial message once. The SDK reads it at
  /// initialize ([start]), reports `opened` once, and returns the same value
  /// on every call.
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
    _pendingInitial = null;
    _opened.close();
  }
}
