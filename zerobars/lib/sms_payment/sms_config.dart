/// The number of the SMS gateway (the Twilio number that the gateway's
/// /sms/incoming webhook listens on; GATEWAY_NUMBER in gateway/.env).
///
/// It is NOT hardcoded: pass it when you run or build the app, e.g.
///   flutter run --dart-define=GATEWAY_NUMBER=+14155550123
///   flutter build apk --dart-define=GATEWAY_NUMBER=+14155550123
///
/// If it is not set, the app skips the notification SMS (offline payments still
/// queue and settle when the sender syncs) and ignores incoming "payment
/// initiated" texts, because it cannot tell which number to trust.
const String kGatewayNumber = String.fromEnvironment('GATEWAY_NUMBER');

bool get isSmsGatewayConfigured => kGatewayNumber.trim().isNotEmpty;
