import 'dart:async';
import 'package:another_telephony/telephony.dart';
import 'package:permission_handler/permission_handler.dart';
import 'sms_config.dart';
import 'sms_crypto_util.dart';

/// Result of an SMS send attempt.
class SmsSendResult {
  final bool success;
  final String message;
  final String? payload;
  SmsSendResult({required this.success, required this.message, this.payload});
}

class SmsPaymentService {
  static final SmsPaymentService instance = SmsPaymentService._();
  SmsPaymentService._();

  final Telephony _telephony = Telephony.instance;

  /// Request SEND_SMS / RECEIVE_SMS permission.
  Future<bool> requestPermission() async {
    final status = await Permission.sms.request();
    return status.isGranted;
  }

  /// Sends an offline payment SMS to the gateway (notify only). Wallets
  /// settle later on /sync/transactions. Waits for Android SENT status.
  Future<SmsSendResult> sendPayment({
    required String txId,
    required String senderId,
    required String receiverId,
    required double amount,
  }) async {
    // 0. Without a gateway number there is nobody to text. Offline payments
    //    still queue and settle on sync; only the notification is skipped.
    if (!isSmsGatewayConfigured) {
      return SmsSendResult(
        success: false,
        message: 'The SMS gateway is not set up in this build.',
      );
    }

    // 1. Permission
    if (!await Permission.sms.isGranted) {
      if (!await requestPermission()) {
        return SmsSendResult(
          success: false,
          message: 'SMS permission denied. Allow SMS to pay offline.',
        );
      }
    }

    // 2. Signed payload: PAY#txId#senderId#receiverId#amount#timestamp#hmac
    final payload = await SmsCryptoUtil.buildPayload(
      txId: txId,
      senderId: senderId,
      receiverId: receiverId,
      amount: amount,
    );

    // 3. Send and wait for the status callback
    final done = Completer<SmsSendResult>();
    try {
      await _telephony.sendSms(
        to: kGatewayNumber,
        message: payload,
        // The payload is ~170 chars with UUID ids -> needs multipart.
        isMultipart: payload.length > 160,
        statusListener: (SendStatus status) {
          if (done.isCompleted) return;
          if (status == SendStatus.SENT) {
            done.complete(SmsSendResult(
              success: true,
              message: 'Payment SMS sent to gateway.',
              payload: payload,
            ));
          }
        },
      );
    } catch (e) {
      return SmsSendResult(success: false, message: 'Failed to send SMS: $e');
    }

    return done.future.timeout(
      const Duration(seconds: 20),
      onTimeout: () => SmsSendResult(
        success: false,
        message: 'SMS was not confirmed as sent (no signal or no SIM?).',
      ),
    );
  }
}