import 'package:dio/dio.dart';
import '../models/wallet.dart';
import 'api_service.dart';

/// Talks to the server's offline-wallet recharge endpoint. This is what
/// actually moves money server-side (see rechargeOfflineWallet in
/// server/src/controllers/walletController.js) — as opposed to the old
/// client-only "budget" that never touched the server at all.
class OfflineWalletService {
  static Future<Map<String, dynamic>> recharge(num amount) async {
    try {
      final res = await ApiService.instance.post(
        '/wallet/offline-wallet/recharge',
        data: {'amount': amount},
      );

      if (res.data['success'] == true) {
        final wallet = Wallet.fromJson(
          Map<String, dynamic>.from(res.data['wallet']),
        );
        return {'success': true, 'wallet': wallet};
      }

      return {
        'success': false,
        'message': res.data['message'] ?? 'Recharge failed',
      };
    } on DioException catch (e) {
      // Server returns a proper message on 400s (e.g. insufficient
      // balance) — surface that instead of a generic network error.
      final serverMessage = e.response?.data is Map
          ? e.response?.data['message']
          : null;
      return {
        'success': false,
        'message': serverMessage ?? 'Recharge failed. Check your connection.',
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// Moves the unspent offline wallet back to the main balance.
  ///
  /// Two-step by design (see releaseOfflineWallet on the server): the first
  /// call starts a 48h window and returns {status: 'pending', releaseAt};
  /// calling again after releaseAt completes it and returns
  /// {status: 'released', released: '<amount>', wallet: Wallet}.
  static Future<Map<String, dynamic>> requestRelease() async {
    try {
      final res = await ApiService.instance.post(
        '/wallet/offline-wallet/release',
        data: {},
      );
      final data = Map<String, dynamic>.from(res.data as Map);
      if (data['status'] == 'released' && data['wallet'] != null) {
        data['wallet'] =
            Wallet.fromJson(Map<String, dynamic>.from(data['wallet']));
      }
      return data;
    } on DioException catch (e) {
      final serverMessage = e.response?.data is Map
          ? e.response?.data['message']
          : null;
      return {
        'success': false,
        'message': serverMessage ?? 'Release failed. Check your connection.',
      };
    } catch (e) {
      return {'success': false, 'message': e.toString()};
    }
  }

  /// Cancels a pending release so the offline wallet can be used again.
  static Future<bool> cancelRelease() async {
    try {
      final res = await ApiService.instance.delete(
        '/wallet/offline-wallet/release',
      );
      return res.data['success'] == true;
    } catch (_) {
      return false;
    }
  }
}
