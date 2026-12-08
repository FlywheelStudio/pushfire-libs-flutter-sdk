import '../api/pushfire_api_client.dart';
import '../exceptions/pushfire_exceptions.dart';
import '../models/subscriber_tag.dart';
import '../utils/logger.dart';
import 'subscriber_service.dart';

/// Service for managing subscriber tags
class TagService {
  final PushFireApiClient _apiClient;
  final SubscriberService _subscriberService;

  TagService(this._apiClient, this._subscriberService);

  /// Add a tag to the current subscriber
  Future<SubscriberTag> addTag(String tagId, String value) =>
      _send(_TagCall.add, tagId: tagId, value: value);

  /// Update a tag value for the current subscriber
  Future<SubscriberTag> updateTag(String tagId, String value) =>
      _send(_TagCall.update, tagId: tagId, value: value);

  /// Remove a tag from the current subscriber
  Future<void> removeTag(String tagId) => _send(_TagCall.remove, tagId: tagId);

  /// Add a tag to the current subscriber, named by its tag key (decision
  /// 004). [tagKey] has 1 to 64 characters.
  Future<SubscriberTag> addTagByKey(String tagKey, String value) =>
      _send(_TagCall.add, tagKey: tagKey, value: value);

  /// Update a tag value, named by its tag key.
  Future<SubscriberTag> updateTagByKey(String tagKey, String value) =>
      _send(_TagCall.update, tagKey: tagKey, value: value);

  /// Remove a tag, named by its tag key.
  Future<void> removeTagByKey(String tagKey) =>
      _send(_TagCall.remove, tagKey: tagKey);

  /// The longest tag key the API accepts.
  static const int maxTagKeyLength = 64;

  /// Sends one tag call. Exactly one of [tagId] and [tagKey] is set: the API
  /// refuses a body with both or neither.
  Future<SubscriberTag> _send(
    _TagCall call, {
    String? tagId,
    String? tagKey,
    String? value,
  }) async {
    assert((tagId == null) != (tagKey == null));
    if (tagKey != null && (tagKey.isEmpty || tagKey.length > maxTagKeyLength)) {
      throw ArgumentError.value(
          tagKey, 'tagKey', 'must have 1 to $maxTagKeyLength characters');
    }
    final name = tagId ?? tagKey!;
    try {
      // Value omitted: tag values routinely hold an email, plan or region.
      PushFireLogger.info('${call.label} tag: $name');

      // Get current subscriber ID
      final subscriberId = await _subscriberService.getSubscriberId();
      if (subscriberId == null) {
        throw const PushFireTagException(
          'No subscriber logged in. Call loginSubscriber() first.',
        );
      }

      final tagData = {
        'data': {
          if (tagId != null) 'tagId': tagId,
          if (tagKey != null) 'tagKey': tagKey,
          'subscriberId': subscriberId,
          if (value != null) 'value': value,
        },
      };
      final hash = await _subscriberService.currentIdentityHash();

      switch (call) {
        case _TagCall.add:
          await _apiClient.post(call.endpoint, tagData, identityHash: hash);
        case _TagCall.update:
          await _apiClient.patch(call.endpoint, tagData, identityHash: hash);
        case _TagCall.remove:
          await _apiClient.delete(call.endpoint, tagData, identityHash: hash);
      }

      PushFireLogger.info('Tag ${call.done} successfully: $name');
      return SubscriberTag(
        tagId: tagId ?? '',
        tagKey: tagKey,
        subscriberId: subscriberId,
        value: value ?? '',
      );
    } on PushFireException {
      rethrow;
    } catch (e) {
      PushFireLogger.error('Unexpected error ${call.verbIng} tag', e);
      throw PushFireTagException(
        'Failed to ${call.verb.toLowerCase()} tag: $e',
        originalError: e,
      );
    }
  }

  /// Add multiple tags at once
  Future<List<SubscriberTag>> addTags(Map<String, String> tags) async {
    final results = <SubscriberTag>[];
    final errors = <String, dynamic>{};

    for (final entry in tags.entries) {
      try {
        final tag = await addTag(entry.key, entry.value);
        results.add(tag);
      } on PushFireIdentityVerificationException {
        // Terminal: every other tag in the batch would fail the same way.
        rethrow;
      } catch (e) {
        errors[entry.key] = e;
        PushFireLogger.warning('Failed to add tag ${entry.key}: $e');
      }
    }

    if (errors.isNotEmpty && results.isEmpty) {
      throw PushFireTagException(
        'Failed to add all tags: ${errors.keys.join(", ")}',
      );
    }

    if (errors.isNotEmpty) {
      PushFireLogger.warning(
        'Some tags failed to add: ${errors.keys.join(", ")}',
      );
    }

    return results;
  }

  /// Update multiple tags at once
  Future<List<SubscriberTag>> updateTags(Map<String, String> tags) async {
    final results = <SubscriberTag>[];
    final errors = <String, dynamic>{};

    for (final entry in tags.entries) {
      try {
        final tag = await updateTag(entry.key, entry.value);
        results.add(tag);
      } on PushFireIdentityVerificationException {
        // Terminal: every other tag in the batch would fail the same way.
        rethrow;
      } catch (e) {
        errors[entry.key] = e;
        PushFireLogger.warning('Failed to update tag ${entry.key}: $e');
      }
    }

    if (errors.isNotEmpty && results.isEmpty) {
      throw PushFireTagException(
        'Failed to update all tags: ${errors.keys.join(", ")}',
      );
    }

    if (errors.isNotEmpty) {
      PushFireLogger.warning(
        'Some tags failed to update: ${errors.keys.join(", ")}',
      );
    }

    return results;
  }

  /// Remove multiple tags at once
  Future<void> removeTags(List<String> tagIds) async {
    final errors = <String, dynamic>{};

    for (final tagId in tagIds) {
      try {
        await removeTag(tagId);
      } on PushFireIdentityVerificationException {
        // Terminal: every other tag in the batch would fail the same way.
        rethrow;
      } catch (e) {
        errors[tagId] = e;
        PushFireLogger.warning('Failed to remove tag $tagId: $e');
      }
    }

    if (errors.isNotEmpty) {
      if (errors.length == tagIds.length) {
        throw PushFireTagException(
          'Failed to remove all tags: ${errors.keys.join(", ")}',
        );
      } else {
        PushFireLogger.warning(
          'Some tags failed to remove: ${errors.keys.join(", ")}',
        );
      }
    }
  }
}

enum _TagCall {
  add('add-subscriber-tag', 'Adding', 'Add', 'added', 'adding'),
  update('update-subscriber-tag', 'Updating', 'Update', 'updated', 'updating'),
  remove('remove-subscriber-tag', 'Removing', 'Remove', 'removed', 'removing');

  const _TagCall(this.endpoint, this.label, this.verb, this.done, this.verbIng);
  final String endpoint;
  final String label;
  final String verb;
  final String done;
  final String verbIng;
}
