import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../utils/logger.dart';

/// A key-value store for secrets. The SDK uses [FlutterSecureKeyValueStore]
/// (iOS Keychain, Android Keystore). Tests inject a fake.
abstract class SecureKeyValueStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// [SecureKeyValueStore] on flutter_secure_storage.
class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  final FlutterSecureStorage _storage;

  const FlutterSecureKeyValueStore([
    this._storage = const FlutterSecureStorage(),
  ]);

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// Keeps the identity hash of the logged-in subscriber in secure storage.
///
/// The hash is an HMAC of one external ID, so the store keeps the external ID
/// with it and returns the hash only for that external ID. A hash left behind
/// by another user is never sent. This matters on iOS, where Keychain items
/// survive an app uninstall but SharedPreferences do not.
///
/// The SDK never computes the hash. The customer's server computes it with
/// the project's identity secret, which must never ship in an app.
class IdentityHashStore {
  /// Secure storage key. The value is JSON: `{"externalId": ..., "hash": ...}`.
  static const String storageKey = 'pushfire_identity_hash';

  final SecureKeyValueStore _store;

  // In-memory copy, so each API call does not read the Keychain. Also keeps
  // the session working when a secure storage write fails.
  _Entry? _cache;
  bool _loaded = false;

  IdentityHashStore([SecureKeyValueStore? store])
      : _store = store ?? const FlutterSecureKeyValueStore();

  /// The stored hash when it was saved for [externalId], otherwise null.
  Future<String?> hashFor(String? externalId) async {
    if (externalId == null) return null;
    final entry = await _readOrNull();
    return entry != null && entry.externalId == externalId ? entry.hash : null;
  }

  /// Delete a hash that was saved for another external ID. Keeps a hash for
  /// [externalId], and keeps everything when secure storage cannot be read.
  Future<void> clearUnlessFor(String externalId) async {
    final _Entry? entry;
    try {
      entry = await _read();
    } catch (_) {
      return;
    }
    if (entry != null && entry.externalId != externalId) await clear();
  }

  /// Save [hash] for [externalId], replacing any earlier entry.
  Future<void> save(String externalId, String hash) async {
    final entry = _Entry(externalId, hash);
    _cache = entry;
    _loaded = true;
    try {
      await _store.write(
        storageKey,
        json.encode({'externalId': externalId, 'hash': hash}),
      );
    } catch (e) {
      PushFireLogger.warning(
          'Could not write the identity hash to secure storage', e);
    }
  }

  /// Remove the stored hash.
  Future<void> clear() async {
    _cache = null;
    _loaded = true;
    try {
      await _store.delete(storageKey);
    } catch (e) {
      PushFireLogger.warning(
          'Could not delete the identity hash from secure storage', e);
    }
  }

  Future<_Entry?> _readOrNull() async {
    try {
      return await _read();
    } catch (e) {
      PushFireLogger.warning(
          'Could not read the identity hash from secure storage', e);
      return null;
    }
  }

  /// Throws when secure storage cannot be read. A failed read is not cached
  /// as "no hash": the Keychain can be locked for a moment (for example
  /// before the first unlock after a restart), so the next call reads again.
  Future<_Entry?> _read() async {
    if (_loaded) return _cache;
    final raw = await _store.read(storageKey);
    _cache = raw == null ? null : _Entry.tryParse(raw);
    _loaded = true;
    return _cache;
  }
}

class _Entry {
  final String externalId;
  final String hash;

  const _Entry(this.externalId, this.hash);

  static _Entry? tryParse(String raw) {
    try {
      final decoded = json.decode(raw);
      if (decoded is Map &&
          decoded['externalId'] is String &&
          decoded['hash'] is String) {
        return _Entry(
            decoded['externalId'] as String, decoded['hash'] as String);
      }
    } catch (_) {
      // Unreadable entry: treat as no hash.
    }
    return null;
  }
}
