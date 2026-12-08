/// Represents a tag associated with a subscriber
class SubscriberTag {
  /// Unique tag identifier (UUID).
  ///
  /// Empty when the call named the tag by its key ([tagKey] is set): the API
  /// does not return the tag ID.
  final String tagId;

  /// The tag key, for example `paid_plan`, when the call named the tag by its
  /// key. Null when the call used [tagId].
  final String? tagKey;

  /// Subscriber identifier
  final String subscriberId;

  /// Tag value
  final String value;

  const SubscriberTag({
    required this.tagId,
    required this.subscriberId,
    required this.value,
    this.tagKey,
  });

  /// Create a SubscriberTag from JSON
  factory SubscriberTag.fromJson(Map<String, dynamic> json) {
    return SubscriberTag(
      // A tag named by its key may have no ID. Without a key, the ID is
      // required, as before.
      tagId: json['tagKey'] is String
          ? json['tagId'] as String? ?? ''
          : json['tagId'] as String,
      tagKey: json['tagKey'] as String?,
      subscriberId: json['subscriberId'] as String,
      value: json['value'] as String,
    );
  }

  /// Convert SubscriberTag to JSON
  Map<String, dynamic> toJson() {
    return {
      'tagId': tagId,
      if (tagKey != null) 'tagKey': tagKey,
      'subscriberId': subscriberId,
      'value': value,
    };
  }

  /// Create a copy of this tag with updated values
  SubscriberTag copyWith({
    String? tagId,
    String? tagKey,
    String? subscriberId,
    String? value,
  }) {
    return SubscriberTag(
      tagId: tagId ?? this.tagId,
      tagKey: tagKey ?? this.tagKey,
      subscriberId: subscriberId ?? this.subscriberId,
      value: value ?? this.value,
    );
  }

  @override
  String toString() {
    final key = tagKey == null ? '' : ', tagKey: $tagKey';
    return 'SubscriberTag(tagId: $tagId$key, subscriberId: $subscriberId, value: $value)';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SubscriberTag &&
        other.tagId == tagId &&
        other.tagKey == tagKey &&
        other.subscriberId == subscriberId &&
        other.value == value;
  }

  @override
  int get hashCode {
    return Object.hash(tagId, tagKey, subscriberId, value);
  }
}
