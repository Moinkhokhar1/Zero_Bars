/// Recognising the "payment initiated" text the gateway sends to a receiver:
///   PAY_PENDING#<txId>#<amount>#<sender name>
///
/// Kept free of plugins so it can be unit tested.
const _marker = 'PAY_PENDING#';

/// True if [from] is the gateway. An unset gateway number matches NOTHING (an
/// empty string is contained in every string, which used to make the check
/// pass for any sender).
bool isFromGateway(String from, String gatewayNumber) {
  final gateway = gatewayNumber.replaceAll(RegExp(r'\D'), '');
  if (gateway.isEmpty) return false;
  return from.replaceAll(RegExp(r'\D'), '').contains(gateway);
}

/// Finds the notification inside the text, or null.
///
/// It does not require the text to START with the marker: a Twilio trial
/// account puts "Sent from your Twilio trial account - " in front of every
/// message it sends, and a strict check would silently ignore every payment
/// notification during testing. Trust comes from the sender number
/// ([isFromGateway]), not from where the marker sits.
String? extractPendingNotify(String body) {
  final index = body.indexOf(_marker);
  if (index < 0) return null;
  return body.substring(index).trim();
}

/// {txId, amount, sender}, or null if the text is not a well-formed
/// notification (including a non-numeric amount, which would be read aloud).
Map<String, String>? parsePendingNotify(String body) {
  final notify = extractPendingNotify(body);
  if (notify == null) return null;

  final parts = notify.split('#');
  if (parts.length < 4 || parts[0] != 'PAY_PENDING') return null;

  final txId = parts[1];
  final amount = parts[2];
  if (txId.isEmpty || double.tryParse(amount) == null) return null;

  return {
    'txId': txId,
    'amount': amount,
    'sender': parts.sublist(3).join('#'),
  };
}
