import 'package:firebase_messaging/firebase_messaging.dart' show RemoteMessage;

/// A notification that the user tapped (issue #22).
///
/// The SDK does not open [link]. The app decides what to do with it: its
/// router, `url_launcher`, or ULink.
class PushFireNotificationOpened {
  /// The FCM data key that carries the push link (backend decision 051).
  static const String linkKey = 'link';

  /// The FCM data key that carries the PushFire message ID.
  static const String messageIdKey = 'pf_mid';

  /// The push link, for example `myapp://workout/42` or an `https` universal
  /// link. Null when the push has no link.
  final String? link;

  /// The FCM `data` of the push, including [linkKey] and [messageIdKey].
  final Map<String, dynamic> data;

  /// The PushFire message ID (`pf_mid`). Null for a push that PushFire did
  /// not send.
  final String? messageId;

  const PushFireNotificationOpened({
    required this.data,
    this.link,
    this.messageId,
  });

  /// Reads [link] and [messageId] from the `data` of a push.
  factory PushFireNotificationOpened.fromData(Map<String, dynamic> data) {
    return PushFireNotificationOpened(
      data: Map<String, dynamic>.unmodifiable(data),
      link: _nonEmpty(data[linkKey]),
      messageId: _nonEmpty(data[messageIdKey]),
    );
  }

  /// Reads a tapped [RemoteMessage].
  factory PushFireNotificationOpened.fromRemoteMessage(RemoteMessage message) =>
      PushFireNotificationOpened.fromData(message.data);

  static String? _nonEmpty(Object? value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @override
  String toString() =>
      'PushFireNotificationOpened(link: $link, messageId: $messageId)';
}
