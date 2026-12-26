import 'package:flutter/cupertino.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:local_auth/local_auth.dart';

import 'pin_security.dart';

class _FlutterSecretStore implements SecretStore {
  _FlutterSecretStore(this._storage);
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class AppLockService {
  AppLockService._();
  static final AppLockService instance = AppLockService._();

  final _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      encryptedSharedPreferences: true,
    ),
  );
  final _bio = LocalAuthentication();

  static const _kBioEnabledKey = 'app_lock_bio_enabled';

  // NOTE: nothing about the PIN (the PIN itself, its hash, or the stored
  // record) may ever be logged. debugPrint still prints in release builds.
  late final PinVault _vault = PinVault(_FlutterSecretStore(_storage));

  Future<bool> isPinSet() => _vault.isSet();

  Future<void> setPin(String pin) async {
    try {
      await _vault.setPin(pin);
    } catch (e) {
      debugPrint('🔐 SET PIN FAILED: ${e.runtimeType}');
      rethrow;
    }
  }

  /// Full result: includes wrong-guess counts and temporary pauses.
  Future<PinCheck> verifyPinChecked(String pin) => _vault.verify(pin);

  Future<bool> verifyPin(String pin) async => (await verifyPinChecked(pin)).ok;

  /// Time left on a "too many wrong PINs" pause, or null.
  Future<Duration?> lockRemaining() async {
    try {
      return await _vault.lockRemaining();
    } catch (_) {
      return null;
    }
  }

  Future<void> clearLock() async {
    await _vault.clear();
    await _storage.delete(key: _kBioEnabledKey);
  }

  Future<bool> isBiometricEnabled() async =>
      (await _storage.read(key: _kBioEnabledKey)) == 'true';

  Future<void> setBiometricEnabled(bool enabled) async {
    await _storage.write(key: _kBioEnabledKey, value: enabled.toString());
  }

  Future<bool> canUseBiometrics() async {
    final supported = await _bio.isDeviceSupported();
    final canCheck = await _bio.canCheckBiometrics;
    return supported && canCheck;
  }

  Future<bool> authenticateWithBiometrics() async {
    try {
      return await _bio.authenticate(
        localizedReason: 'Unlock to continue',
        options: const AuthenticationOptions(
          biometricOnly: true,
          stickyAuth: true,
        ),
      );
    } catch (e) {
      debugPrint('🔐 BIOMETRIC AUTH FAILED: ${e.runtimeType}');
      return false;
    }
  }
}
