import 'package:flutter_test/flutter_test.dart';
import 'package:zerobars/sms_payment/sms_notify_parser.dart';

void main() {
  const notify = 'PAY_PENDING#tx-123#250.00#Alice';
  const trialPrefix = 'Sent from your Twilio trial account - ';

  group('parsePendingNotify', () {
    test('reads a plain notification', () {
      expect(parsePendingNotify(notify), {
        'txId': 'tx-123',
        'amount': '250.00',
        'sender': 'Alice',
      });
    });

    test('still works when a Twilio trial account puts its prefix in front', () {
      expect(parsePendingNotify('$trialPrefix$notify'), {
        'txId': 'tx-123',
        'amount': '250.00',
        'sender': 'Alice',
      });
    });

    test('tolerates surrounding whitespace and newlines', () {
      expect(parsePendingNotify('  $trialPrefix\n$notify \n')?['txId'], 'tx-123');
    });

    test('a "#" left in the name is kept as part of the name', () {
      expect(parsePendingNotify('PAY_PENDING#t#5#A#B')?['sender'], 'A#B');
    });

    test('rejects anything that is not a well-formed notification', () {
      for (final bad in [
        '',
        'hello',
        'PAY_PENDING#',
        'PAY_PENDING#tx-1#10',                 // no sender field
        'PAY_PENDING##10.00#Alice',            // empty txId
        'PAY_PENDING#tx-1#ten#Alice',          // amount would be read aloud
        'RECEIPT#Offline payment of Rs.10.00 to Bob was notified.',
        'PAY#tx-1#a#b#10.00#1766200000#abcd',  // the payment text, not the notification
      ]) {
        expect(parsePendingNotify(bad), isNull, reason: bad);
      }
    });
  });

  group('extractPendingNotify', () {
    test('finds the marker anywhere and drops what came before it', () {
      expect(extractPendingNotify('$trialPrefix$notify'), notify);
      expect(extractPendingNotify('nothing here'), isNull);
    });
  });

  group('isFromGateway', () {
    test('matches the gateway number however it is written', () {
      expect(isFromGateway('+14155550123', '+14155550123'), isTrue);
      expect(isFromGateway('14155550123', '+14155550123'), isTrue);
      expect(isFromGateway('+1 (415) 555-0123', '+14155550123'), isTrue);
    });

    test('rejects other senders', () {
      expect(isFromGateway('+919000000001', '+14155550123'), isFalse);
      expect(isFromGateway('', '+14155550123'), isFalse);
    });

    test('an unset gateway number matches nobody (it used to match everybody)', () {
      expect(isFromGateway('+919000000001', ''), isFalse);
      expect(isFromGateway('anything', '   '), isFalse);
      expect(isFromGateway('', ''), isFalse);
    });
  });
}
