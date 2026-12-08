import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pushfire_sdk/src/utils/notification_extension_detector.dart';

const _servicePlist = '''
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.usernotifications.service</string>
    <key>NSExtensionPrincipalClass</key>
    <string>NotificationService</string>
  </dict>
</dict></plist>
''';

const _contentPlist = '''
<plist version="1.0"><dict>
  <key>NSExtension</key>
  <dict>
    <key>NSExtensionPointIdentifier</key>
    <string>com.apple.usernotifications.content-extension</string>
  </dict>
</dict></plist>
''';

/// The strings of a binary property list: raw ASCII between marker bytes.
Uint8List _binaryPlist(String extensionPoint) => Uint8List.fromList([
      ...ascii.encode('bplist00'),
      0xD1,
      0x01,
      0x02,
      0x5B,
      ...ascii.encode('NSExtension'),
      0xD1,
      0x03,
      0x04,
      0x5F,
      0x10,
      0x1A,
      ...ascii.encode('NSExtensionPointIdentifier'),
      0x5F,
      0x10,
      0x23,
      ...ascii.encode(extensionPoint),
      0x00,
      0x08,
      0x0B,
    ]);

void main() {
  late Directory temp;
  late Directory bundle;
  late String executable;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('pushfire_bundle_');
    bundle = await Directory('${temp.path}/Runner.app').create();
    executable = '${bundle.path}/Runner';
    await File(executable).writeAsString('');
    await File('${bundle.path}/Info.plist').writeAsString('<plist/>');
  });

  tearDown(() => temp.delete(recursive: true));

  Future<void> addExtension(String name, List<int> plist) async {
    final appex =
        await Directory('${bundle.path}/PlugIns/$name').create(recursive: true);
    await File('${appex.path}/Info.plist').writeAsBytes(plist);
  }

  group('isServiceExtensionPlist', () {
    test('matches an XML plist of a service extension', () {
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(
              Uint8List.fromList(utf8.encode(_servicePlist))),
          isTrue);
    });

    test('matches a binary plist of a service extension', () {
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(
              _binaryPlist('com.apple.usernotifications.service')),
          isTrue);
    });

    test('does not match a content extension', () {
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(
              Uint8List.fromList(utf8.encode(_contentPlist))),
          isFalse);
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(
              _binaryPlist('com.apple.usernotifications.content-extension')),
          isFalse);
    });

    test('does not match an empty or short file', () {
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(Uint8List(0)),
          isFalse);
      expect(
          NotificationExtensionDetector.isServiceExtensionPlist(
              Uint8List.fromList([1, 2, 3])),
          isFalse);
    });
  });

  group('detect', () {
    test('true when PlugIns holds a service extension', () async {
      await addExtension('Share.appex', utf8.encode(_contentPlist));
      await addExtension('NotificationService.appex',
          _binaryPlist('com.apple.usernotifications.service'));

      expect(
          await NotificationExtensionDetector.detect(
              executablePath: executable),
          isTrue);
    });

    test('false when the bundle has no PlugIns folder', () async {
      expect(
          await NotificationExtensionDetector.detect(
              executablePath: executable),
          isFalse);
    });

    test('false when PlugIns holds other extensions only', () async {
      await addExtension('Content.appex', utf8.encode(_contentPlist));
      await addExtension('NoPlist.appex', const []);
      await File('${bundle.path}/PlugIns/NoPlist.appex/Info.plist').delete();

      expect(
          await NotificationExtensionDetector.detect(
              executablePath: executable),
          isFalse);
    });

    test('ignores a folder that is not an .appex', () async {
      await addExtension('NotAnExtension', utf8.encode(_servicePlist));

      expect(
          await NotificationExtensionDetector.detect(
              executablePath: executable),
          isFalse);
    });

    test('null when the path is not an app bundle', () async {
      expect(
          await NotificationExtensionDetector.detect(
              executablePath: '${temp.path}/missing/Runner'),
          isNull);
    });
  });
}
