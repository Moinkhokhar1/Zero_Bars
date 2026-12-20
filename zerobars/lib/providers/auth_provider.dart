import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import '../models/user.dart';
import '../models/wallet.dart';
import '../services/api_service.dart';
import '../services/key_management_service.dart';
import '../services/storage_service.dart';
import '../sms_payment/sms_key_sync_service.dart';

String _apiErrorMessage(DioException error, String fallback) {
  final data = error.response?.data;
  if (data is Map && data["message"] != null) {
    return data["message"].toString();
  }
  if (data is String && data.isNotEmpty) {
    return data;
  }
  return fallback;
}

class AuthProvider extends ChangeNotifier {
  AppUser? user;
  String? token;
  Wallet? localWallet;
  bool loading = false;
  bool hydrated = false;

  Future<Map<String, dynamic>> register(
      String name,
      String email,
      String password,
      String phone,
      ) async {
    try {
      loading = true;
      notifyListeners();

      final response = await ApiService.instance.post(
        "/auth/register",
        data: {"name": name, "email": email, "password": password, "phone": phone},
      );

      final data = response.data;
      final newToken = data["token"] as String;
      final newUser = AppUser.fromJson(Map<String, dynamic>.from(data["user"]));

      await StorageService.setItem("token", newToken);
      await StorageService.setItem("user", jsonEncode(newUser.toJson()));

      token = newToken;
      user = newUser;
      hydrated = true;
      loading = false;
      notifyListeners();

      return {"success": true};
    } catch (error) {
      loading = false;
      notifyListeners();

      String message = "Registration failed";
      if (error is DioException) {
        message = _apiErrorMessage(error, message);
      }
      return {"success": false, "message": message};
    }
  }

  Future<Map<String, dynamic>> sendOtp(String phone) async {
    try {
      loading = true;
      notifyListeners();

      final response = await ApiService.instance.post(
        "/auth/send-otp",
        data: {"phone": phone},
      );

      final data = Map<String, dynamic>.from(response.data);

      loading = false;
      notifyListeners();

      return {
        "success": true,
        "message": data["message"],
        "devOtp": data["devOtp"],
      };
    } catch (error) {
      loading = false;
      notifyListeners();

      String message = "Failed to send OTP";
      if (error is DioException) {
        message = _apiErrorMessage(error, message);
      }
      return {"success": false, "message": message};
    }
  }

  /// Verifies [otp] and, on success, publishes the session.
  ///
  /// [beforeCommit] runs after the code is confirmed good but *before*
  /// user/token are set. That ordering matters: setting them notifies the auth
  /// gate in main.dart, which swaps LoginScreen for HomeScreen and disposes any
  /// animation still playing there. Callers with a success flourish should pass
  /// it here rather than awaiting it after this returns.
  Future<Map<String, dynamic>> loginWithOtp(
    String phone,
    String otp, {
    Future<void> Function()? beforeCommit,
  }) async {
    try {
      loading = true;
      notifyListeners();

      final response = await ApiService.instance.post(
        "/auth/verify-otp",
        data: {"phone": phone, "otp": otp},
      );

      final data = response.data;
      final newToken = data["token"] as String;
      final baseUser = AppUser.fromJson(Map<String, dynamic>.from(data["user"]));

      final walletJson = data["user"]["wallet"];
      final mergedUser = baseUser.copyWith(
        wallet: walletJson != null
            ? Wallet.fromJson(Map<String, dynamic>.from(walletJson))
            : baseUser.wallet,
      );

      await StorageService.setItem("token", newToken);
      await StorageService.setItem("user", jsonEncode(mergedUser.toJson()));

      // The code is already accepted at this point, so a flourish that throws
      // (or a screen that disposes mid-animation) must not fail the login.
      if (beforeCommit != null) {
        try {
          await beforeCommit();
        } catch (error) {
          debugPrint("OTP LOGIN beforeCommit ERROR: $error");
        }
      }

      token = newToken;
      user = mergedUser;
      hydrated = true;
      loading = false;
      notifyListeners();

      return {"success": true};
    } catch (error) {
      loading = false;
      notifyListeners();

      debugPrint("OTP LOGIN ERROR: $error");
      String message = "Login failed";
      if (error is DioException) {
        message = _apiErrorMessage(error, message);
      }
      return {"success": false, "message": message};
    }
  }

  Future<Map<String, dynamic>> login(String email, String password) async {
    try {
      final response = await ApiService.instance.post(
        "/auth/login",
        data: {"email": email, "password": password},
      );

      final data = response.data;
      final newToken = data["token"] as String;
      final baseUser = AppUser.fromJson(Map<String, dynamic>.from(data["user"]));

      final walletJson = data["wallet"];
      final mergedUser = baseUser.copyWith(
        wallet: walletJson != null
            ? Wallet.fromJson(Map<String, dynamic>.from(walletJson))
            : baseUser.wallet,
      );

      await StorageService.setItem("token", newToken);
      await StorageService.setItem("user", jsonEncode(mergedUser.toJson()));

      token = newToken;
      user = mergedUser;
      hydrated = true;
      notifyListeners();

      return {"success": true};
    } catch (error) {
      debugPrint("LOGIN ERROR: $error");
      return {"success": false};
    }
  }

  Future<void> restoreSession() async {
    try {
      final storedToken = await StorageService.getItem("token");
      final userData = await StorageService.getItem("user");

      if (storedToken != null && userData != null) {
        final parsedUser = AppUser.fromJson(
          Map<String, dynamic>.from(jsonDecode(userData)),
        );

        Wallet? mergedWallet = parsedUser.wallet;

        final localWalletRaw = await StorageService.getItem("local_wallet");
        if (localWalletRaw != null && parsedUser.wallet != null) {
          final localWalletJson = Map<String, dynamic>.from(jsonDecode(localWalletRaw));
          final local = Wallet.fromJson(localWalletJson);
          mergedWallet = parsedUser.wallet!.copyWith(
            lockedBalance: local.lockedBalance,
          );
        }

        token = storedToken;
        user = parsedUser.copyWith(wallet: mergedWallet);
      }
    } catch (error) {
      debugPrint("RESTORE SESSION ERROR: $error");
    } finally {
      hydrated = true;
      notifyListeners();
    }
  }

  Future<void> fetchWallet() async {
    try {
      final response = await ApiService.instance.get("/wallet/");
      final walletFromServer = Wallet.fromJson(
        Map<String, dynamic>.from(response.data),
      );

      // ✅ After sync, local_wallet is removed so lockedBalance = 0
      // Only use local locked balance if local_wallet exists
      final localWalletRaw = await StorageService.getItem("local_wallet");
      num localLockedBalance = walletFromServer.lockedBalance; // default to server value

      if (localWalletRaw != null) {
        final local = Wallet.fromJson(
          Map<String, dynamic>.from(jsonDecode(localWalletRaw)),
        );
        // Only override if local locked is higher (offline txs pending)
        if (local.lockedBalance > walletFromServer.lockedBalance) {
          localLockedBalance = local.lockedBalance;
        }
      }

      final mergedWallet = walletFromServer.copyWith(
        lockedBalance: localLockedBalance,
      );

      if (user != null) {
        user = user!.copyWith(wallet: mergedWallet);
        await StorageService.setItem("user", jsonEncode(user!.toJson()));
        notifyListeners();
      }

      // We are online and logged in: make sure the server (and so the SMS
      // gateway) has this install's SMS signing key. After a reinstall the
      // key is new, and without this every offline SMS payment would be
      // rejected as "Invalid signature". Guarded and silent.
      unawaited(SmsKeySyncService.syncIfNeeded());

      // Same for the offline-payment signing key: the server can only verify
      // this user's offline payments once it has the device's public key.
      unawaited(KeyManagementService.instance.registerWithServer());
    } catch (error) {
      debugPrint("FETCH WALLET ERROR: $error");
    }
  }

  Future<void> refreshLocalWallet() async {
    try {
      final localWalletRaw = await StorageService.getItem("local_wallet");
      if (localWalletRaw != null) {
        localWallet = Wallet.fromJson(
          Map<String, dynamic>.from(jsonDecode(localWalletRaw)),
        );
        notifyListeners();
      }
    } catch (error) {
      debugPrint("REFRESH LOCAL WALLET ERROR: $error");
    }
  }

  void setUserWallet(Wallet updatedWallet) {
    if (user == null) return;
    user = user!.copyWith(wallet: updatedWallet);
    notifyListeners();
  }

  Future<void> logout() async {
    await StorageService.removeItem("token");
    await StorageService.removeItem("user");
    await StorageService.removeItem("local_wallet");
    SmsKeySyncService.reset();
    KeyManagementService.instance.resetRegistration();

    user = null;
    token = null;
    hydrated = true;
    notifyListeners();
  }
}