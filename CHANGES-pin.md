# PIN hardening

Before (`app_lock_service.dart`)
- Stored as an UNSALTED SHA-256 of the 6-digit PIN: anyone who read the storage could invert it from a
  1,000,000-entry table in well under a second.
- No limit on wrong guesses.
- `setPin` printed the raw PIN and `verifyPin` printed the stored hash with `debugPrint`, which still prints in
  release builds, so both reached the device log.

Now (`lib/services/pin_security.dart`, `app_lock_service.dart`, `widgets/pin_lockout.dart`)
- PBKDF2-HMAC-SHA256, 50,000 iterations, random 16-byte salt per PIN, stored as `v2:<iters>:<salt>:<hash>`.
  Derivation runs in a background isolate. Existing PINs keep working and are upgraded on the next correct entry.
- Wrong guesses are counted BEFORE the PIN is checked and stored in secure storage, so quitting the app does not
  give free guesses. 4 free wrong PINs, then entry pauses for 30s, 1m, 5m, 15m, then 1h for each further wrong one.
  While paused even the right PIN is refused. A correct PIN, a new PIN, or "Forgot PIN" resets it.
- Both PIN screens show a live countdown, ignore the keypad while paused and show "N tries left" before it.
  Biometric unlock still works during a pause (it is the phone's own enrolment, not a guessable PIN).
- Nothing about the PIN is logged any more; only error types are printed.

Limits (not changed)
- The pause follows the phone's clock; setting the clock forward skips a wait.
- "Forgot PIN" resets through an SMS OTP. Whoever holds the phone and SIM can receive it, so it bypasses the
  attempt limit. Closing that needs a product decision (for example a waiting period, or a second factor).
- PBKDF2 cost is a balance: measure `PinVault.defaultIterations` on a slow phone and tune it.
- `lib/theme/LockScreen.java` is a stray, uncompiled Dart copy of the lock screen and still contains the old calls.
