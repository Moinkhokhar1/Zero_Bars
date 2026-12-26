import 'dart:async';

import 'package:flutter/widgets.dart';

import '../services/app_lock_service.dart';
import '../services/pin_security.dart';

/// Shared "too many wrong PINs" behaviour for the lock screen and the payment
/// PIN screen: shows a live countdown, blocks input while it runs, and picks
/// the pause back up if the screen is reopened (the pause itself is stored by
/// [PinVault], so closing the app does not clear it).
mixin PinLockoutMixin<T extends StatefulWidget> on State<T> {
  Timer? _lockTicker;
  DateTime? _lockedUntil;

  /// Message to show while paused, or null.
  String? lockoutMessage;

  bool get isPinLocked {
    final until = _lockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  /// Call once the screen is up.
  Future<void> loadPinLockout() async {
    final remaining = await AppLockService.instance.lockRemaining();
    if (remaining != null && mounted) startPinLockout(remaining);
  }

  void startPinLockout(Duration remaining) {
    _lockTicker?.cancel();
    _lockedUntil = DateTime.now().add(remaining);
    _tickLockout();
    _lockTicker = Timer.periodic(const Duration(seconds: 1), (_) => _tickLockout());
  }

  void _tickLockout() {
    if (!mounted) {
      _lockTicker?.cancel();
      return;
    }
    final until = _lockedUntil;
    final left = until == null ? Duration.zero : until.difference(DateTime.now());
    if (left <= Duration.zero) {
      _lockTicker?.cancel();
      setState(() {
        _lockedUntil = null;
        lockoutMessage = null;
      });
      return;
    }
    setState(() {
      lockoutMessage = 'Too many wrong PINs. Try again in ${formatLockout(left)}. '
          'Your money isn’t affected.';
    });
  }

  /// Text for a wrong PIN that has not triggered a pause.
  String wrongPinMessage(PinCheck check, String reassurance) {
    final left = check.attemptsLeft;
    if (left == null) return 'That PIN isn’t right. $reassurance Try again.';
    return 'That PIN isn’t right. $left ${left == 1 ? 'try' : 'tries'} left '
        'before PIN entry pauses. $reassurance';
  }

  @override
  void dispose() {
    _lockTicker?.cancel();
    super.dispose();
  }
}
