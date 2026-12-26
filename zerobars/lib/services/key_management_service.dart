import 'dart:convert';
import 'package:cryptography/cryptography.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'api_service.dart';

/// Generates and manages this device's Ed25519 key pair, used to sign offline
/// payments.
///
/// The PRIVATE key (a 32-byte seed) never leaves the device and is stored only
/// in secure storage (Android Keystore-backed / iOS Keychain). Only the PUBLIC
/// key is sent to the server, via POST /auth/device-key, and the server
/// verifies every offline transaction against the sender's public key.
///
/// Limitation: the server stores ONE public key per user. If the same account
/// is used on two phones, whichever registered last wins and payments queued
/// on the other phone are rejected as invalid_signature. Supporting several
/// devices per user needs a device-keys table on the server.
class KeyManagementService {
  KeyManagementService._();
  static final KeyManagementService instance = KeyManagementService._();

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static const _privateKeyStorageKey = 'device_signing_private_key';

  final _algorithm = Ed25519();
  SimpleKeyPair? _cachedKeyPair;
  Future<SimpleKeyPair>? _loading;
  bool _registered = false;

  /// Returns this device's key pair, creating and saving it on first use.
  /// Concurrent callers share one load, so two racing callers can never each
  /// generate (and overwrite) a different key.
  Future<SimpleKeyPair> ensureKeyPair() {
    final cached = _cachedKeyPair;
    if (cached != null) return Future.value(cached);
    return _loading ??= _loadOrCreate().whenComplete(() => _loading = null);
  }

  Future<SimpleKeyPair> _loadOrCreate() async {
    final existing = await _storage.read(key: _privateKeyStorageKey);
    if (existing != null) {
      // Rebuild from the seed: this derives the public key as well, so there is
      // no second stored value that could go missing.
      final pair = await _algorithm.newKeyPairFromSeed(base64Decode(existing));
      return _cachedKeyPair = pair;
    }

    final pair = await _algorithm.newKeyPair();
    final seed = await pair.extractPrivateKeyBytes();
    await _storage.write(key: _privateKeyStorageKey, value: base64Encode(seed));
    return _cachedKeyPair = pair;
  }

  /// Base64 raw public key (32 bytes) to register with the server.
  Future<String> getPublicKeyBase64() async {
    final keyPair = await ensureKeyPair();
    final publicKey = await keyPair.extractPublicKey();
    return base64Encode(publicKey.bytes);
  }

  /// Signs [payload] (UTF-8) and returns the base64 signature.
  Future<String> sign(String payload) async {
    final keyPair = await ensureKeyPair();
    final signature = await _algorithm.sign(
      utf8.encode(payload),
      keyPair: keyPair,
    );
    return base64Encode(signature.bytes);
  }

  /// Tells the server this device's public key. Idempotent. Without it the
  /// server cannot verify this user's offline payments (status no_public_key),
  /// so it is called after login/wallet refresh and before every sync.
  /// Returns true once the server has the key.
  Future<bool> registerWithServer({bool force = false}) async {
    if (_registered && !force) return true;
    try {
      final response = await ApiService.instance.post(
        '/auth/device-key',
        data: {'publicKey': await getPublicKeyBase64()},
        // A sleeping server can take most of a minute to wake up.
        options: Options(receiveTimeout: const Duration(seconds: 45)),
      );
      _registered = response.data['success'] == true;
      return _registered;
    } catch (e) {
      debugPrint('DEVICE KEY REGISTRATION FAILED: $e');
      return false;
    }
  }

  /// Call on logout so the next account on this phone registers the key too.
  void resetRegistration() => _registered = false;
}
