import 'package:shared_preferences/shared_preferences.dart';

import '../utils/auto_lock_duration.dart';
import '../utils/pin_hasher.dart';

class PinVerificationBlocked implements Exception {
  const PinVerificationBlocked();
}

/// Phase 13 — the sole place that reads/writes vault-security
/// preferences, mirroring Phase 12's `SortPreferenceStore` pattern.
/// Everything lives in `shared_preferences` (already a project
/// dependency since Phase 12) — no new local-storage mechanism, and
/// per the approved decision, no `flutter_secure_storage` and no
/// database encryption in this phase.
///
/// Only ever stores: the PIN's salt and salted hash (never the
/// plaintext PIN itself), whether biometrics are enabled, and the
/// selected Auto-Lock Timer. `isSecurityConfigured()`'s answer (does a
/// PIN hash exist at all) is also, implicitly, the "has first-time
/// setup ever completed" signal `VaultLockController` reads on launch.
abstract class SecurityPreferencesStore {
  static const String _pinHashKey = 'security_pin_hash';
  static const String _pinSaltKey = 'security_pin_salt';
  static const String _biometricsEnabledKey = 'security_biometrics_enabled';
  static const String _autoLockDurationKey = 'security_auto_lock_duration';
  static const _failedAttemptsKey = 'security_pin_failures';
  static const _blockedUntilKey = 'security_pin_blocked_until';
  static const _maxAttempts = 5;
  static const _cooldown = Duration(seconds: 30);
  static bool _checkingPin = false;

  static Future<bool> isSecurityConfigured() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.containsKey(_pinHashKey);
  }

  /// Generates a fresh salt and stores the salted hash of [pin] —
  /// used for both first-time setup and "Change PIN" (both simply
  /// overwrite the previous salt+hash pair).
  static Future<void> savePin(String pin) async {
    final prefs = await SharedPreferences.getInstance();
    final salt = PinHasher.generateSalt();
    final hash = PinHasher.hash(pin, salt);
    await prefs.setString(_pinSaltKey, salt);
    await prefs.setString(_pinHashKey, hash);
    await _resetAttempts(prefs);
  }

  static Future<bool> verifyPin(String pin) async {
    if (_checkingPin) throw const PinVerificationBlocked();
    _checkingPin = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now();
      final blockedUntil = prefs.getInt(_blockedUntilKey);
      if (blockedUntil != null && blockedUntil > now.millisecondsSinceEpoch) {
        throw const PinVerificationBlocked();
      }
      final salt = prefs.getString(_pinSaltKey);
      final hash = prefs.getString(_pinHashKey);
      if (salt == null || hash == null) return false;
      if (PinHasher.verify(pin, salt, hash)) {
        await _resetAttempts(prefs);
        return true;
      }
      final failures =
          (blockedUntil == null ? (prefs.getInt(_failedAttemptsKey) ?? 0) : 0) +
              1;
      if (failures >= _maxAttempts) {
        await prefs.setInt(
            _blockedUntilKey, now.add(_cooldown).millisecondsSinceEpoch);
        throw const PinVerificationBlocked();
      }
      if (blockedUntil != null) await prefs.remove(_blockedUntilKey);
      await prefs.setInt(_failedAttemptsKey, failures);
      return false;
    } finally {
      _checkingPin = false;
    }
  }

  static Future<void> _resetAttempts(SharedPreferences prefs) async {
    await prefs.remove(_failedAttemptsKey);
    await prefs.remove(_blockedUntilKey);
  }

  static Future<bool> biometricsEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_biometricsEnabledKey) ?? false;
  }

  static Future<void> setBiometricsEnabled(bool enabled) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_biometricsEnabledKey, enabled);
  }

  static Future<AutoLockDuration> loadAutoLockDuration() async {
    final prefs = await SharedPreferences.getInstance();
    return AutoLockDuration.fromStorageKey(
        prefs.getString(_autoLockDurationKey));
  }

  static Future<void> saveAutoLockDuration(AutoLockDuration duration) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_autoLockDurationKey, duration.storageKey);
  }
}
