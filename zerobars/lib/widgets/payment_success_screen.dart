import 'package:flutter/material.dart';
import 'payment_success_animation.dart';

class PaymentSuccessScreen extends StatefulWidget {
  final String amount;
  final String receiverName;
  final String transactionId;

  /// Pass true when the payment was saved offline (not sent yet).
  final bool offline;

  const PaymentSuccessScreen({
    super.key,
    required this.amount,
    required this.receiverName,
    this.transactionId = '',
    this.offline = false,
  });

  @override
  State<PaymentSuccessScreen> createState() => _PaymentSuccessScreenState();
}

class _PaymentSuccessScreenState extends State<PaymentSuccessScreen> {
  late final DateTime _time = DateTime.now();
  late final String _txnId = widget.transactionId.isNotEmpty
      ? widget.transactionId
      : 'TXN${DateTime.now().millisecondsSinceEpoch}';
  bool _navigated = false;

  void _done() {
    if (_navigated || !mounted) return;
    _navigated = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return PaymentSuccessAnimation(
      amount: widget.amount,
      receiverName: widget.receiverName,
      transactionId: _txnId,
      time: _time,
      offline: widget.offline,
      onDone: _done,
    );
  }
}