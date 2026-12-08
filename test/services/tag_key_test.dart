import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pushfire_sdk/src/models/subscriber.dart';
import 'package:pushfire_sdk/src/models/subscriber_tag.dart';
import 'package:pushfire_sdk/src/services/device_service.dart';
import 'package:pushfire_sdk/src/services/subscriber_service.dart';
import 'package:pushfire_sdk/src/services/tag_service.dart';
import 'package:pushfire_sdk/src/storage/identity_hash_store.dart';

import '../support/test_server.dart';

const _hash =
    'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

/// Issue #25, decision 004: tag calls accept a tag key.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestServer server;
  late TagService tags;

  setUp(() async {
    const subscriber =
        Subscriber(id: 'sub-1', deviceId: 'dev-1', externalId: 'user-1');
    SharedPreferences.setMockInitialValues({
      'pushfire_device_id': 'dev-1',
      'pushfire_subscriber_id': 'sub-1',
      'pushfire_subscriber_data': json.encode(subscriber.toJson()),
    });
    server = TestServer();
    final secure = MemorySecureStore();
    await secure.write(IdentityHashStore.storageKey,
        json.encode({'externalId': 'user-1', 'hash': _hash}));
    final devices = DeviceService(server.client, testConfig);
    final subscribers = SubscriberService(server.client, devices,
        identityHashStore: IdentityHashStore(secure), secureStore: secure);
    tags = TagService(server.client, subscribers);
  });

  test('addTagByKey sends tagKey and no tagId, with the identity hash',
      () async {
    final tag = await tags.addTagByKey('paid_plan', 'pro');
    final call = server.calls.single;
    expect(call.method, 'POST');
    expect(call.endpoint, 'add-subscriber-tag');
    expect(call.data,
        {'tagKey': 'paid_plan', 'subscriberId': 'sub-1', 'value': 'pro'});
    expect(call.identityHash, _hash);
    expect(tag.tagKey, 'paid_plan');
    expect(tag.tagId, isEmpty);
    expect(tag.value, 'pro');
  });

  test('updateTagByKey sends PATCH with tagKey', () async {
    await tags.updateTagByKey('paid_plan', 'team');
    final call = server.calls.single;
    expect(call.method, 'PATCH');
    expect(call.endpoint, 'update-subscriber-tag');
    expect(call.data,
        {'tagKey': 'paid_plan', 'subscriberId': 'sub-1', 'value': 'team'});
  });

  test('removeTagByKey sends DELETE with tagKey and no value', () async {
    await tags.removeTagByKey('paid_plan');
    final call = server.calls.single;
    expect(call.method, 'DELETE');
    expect(call.endpoint, 'remove-subscriber-tag');
    expect(call.data, {'tagKey': 'paid_plan', 'subscriberId': 'sub-1'});
  });

  test('the tag-ID calls are unchanged: tagId and no tagKey', () async {
    final tag = await tags.addTag('5f0c0000-0000-4000-8000-000000000001', 'x');
    expect(server.calls.single.data, {
      'tagId': '5f0c0000-0000-4000-8000-000000000001',
      'subscriberId': 'sub-1',
      'value': 'x',
    });
    expect(tag.tagKey, isNull);
    await tags.removeTag('5f0c0000-0000-4000-8000-000000000001');
    expect(server.calls.last.data.keys,
        unorderedEquals(['tagId', 'subscriberId']));
  });

  test('an empty key or one over 64 characters is refused before any call',
      () async {
    expect(() => tags.addTagByKey('', 'x'), throwsArgumentError);
    expect(() => tags.removeTagByKey('k' * 65), throwsArgumentError);
    await tags.addTagByKey('k' * 64, 'x');
    expect(server.calls, hasLength(1));
  });

  test('the bulk calls stay and take tag IDs', () async {
    await tags.addTags({'id-1': 'a', 'id-2': 'b'});
    await tags.updateTags({'id-1': 'c'});
    await tags.removeTags(['id-1', 'id-2']);
    expect(server.calls.map((c) => c.data.containsKey('tagId')),
        everyElement(isTrue));
    expect(server.calls, hasLength(5));
  });

  test('SubscriberTag keeps tagKey through JSON, and reads JSON without it',
      () {
    const tag = SubscriberTag(
        tagId: '', tagKey: 'paid_plan', subscriberId: 's', value: 'v');
    expect(SubscriberTag.fromJson(tag.toJson()), tag);
    final old = SubscriberTag.fromJson(
        {'tagId': 'id-1', 'subscriberId': 's', 'value': 'v'});
    expect(old.tagKey, isNull);
    expect(old.toJson().containsKey('tagKey'), isFalse);
  });
}
