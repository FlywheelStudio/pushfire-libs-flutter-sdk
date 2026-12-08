import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Finds a Notification Service Extension in the iOS app bundle.
///
/// The package has no native iOS code, so the check runs in Dart:
///
/// 1. `Platform.resolvedExecutable` is `<App>.app/<Executable>`. Its parent
///    folder is the main bundle.
/// 2. Each `<main bundle>/PlugIns/*.appex/Info.plist` is read as bytes.
/// 3. An extension matches when its `Info.plist` holds both the key
///    `NSExtensionPointIdentifier` and the value
///    `com.apple.usernotifications.service`.
///
/// Xcode writes `Info.plist` as a binary property list in a built app. A
/// binary property list stores an ASCII string as its raw bytes, and an XML
/// property list stores it as text, so one byte search covers both formats.
/// The value is not a prefix of another extension point: a Notification
/// Content Extension uses `com.apple.usernotifications.content-extension`.
class NotificationExtensionDetector {
  NotificationExtensionDetector._();

  /// The extension point of a Notification Service Extension.
  static const String serviceExtensionPoint =
      'com.apple.usernotifications.service';

  static const String _extensionPointKey = 'NSExtensionPointIdentifier';

  /// Returns true when the app bundle has a Notification Service Extension,
  /// false when it has none, and null when the bundle cannot be read.
  ///
  /// Never throws. [executablePath] replaces `Platform.resolvedExecutable` in
  /// tests.
  static Future<bool?> detect({String? executablePath}) async {
    try {
      final bundle = File(executablePath ?? Platform.resolvedExecutable).parent;
      // Without the main Info.plist this is not an app bundle, so the answer
      // is unknown, not "no extension".
      if (!await File('${bundle.path}/Info.plist').exists()) return null;

      final plugIns = Directory('${bundle.path}/PlugIns');
      if (!await plugIns.exists()) return false;

      await for (final entry in plugIns.list(followLinks: false)) {
        if (entry is! Directory || !entry.path.endsWith('.appex')) continue;
        final plist = File('${entry.path}/Info.plist');
        if (!await plist.exists()) continue;
        if (isServiceExtensionPlist(await plist.readAsBytes())) return true;
      }
      return false;
    } catch (_) {
      return null;
    }
  }

  /// True when [plist] (binary or XML) declares the service extension point.
  static bool isServiceExtensionPlist(Uint8List plist) =>
      _contains(plist, ascii.encode(_extensionPointKey)) &&
      _contains(plist, ascii.encode(serviceExtensionPoint));

  static bool _contains(Uint8List haystack, List<int> needle) {
    final last = haystack.length - needle.length;
    for (var i = 0; i <= last; i++) {
      var j = 0;
      while (j < needle.length && haystack[i + j] == needle[j]) {
        j++;
      }
      if (j == needle.length) return true;
    }
    return false;
  }
}
