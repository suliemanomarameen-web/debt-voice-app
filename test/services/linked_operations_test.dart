import 'package:flutter_test/flutter_test.dart';
import 'package:debt_voice_app/services/code_service.dart';
import 'package:debt_voice_app/models/transaction.dart';

void main() {
  group('Dedicated operation codes', () {
    test('normalizes settlement and transfer independently', () {
      expect(CodeService.normalizeType('settlement'), 'settlement');
      expect(CodeService.normalizeType('S'), 'settlement');
      expect(CodeService.normalizeType('تسوية'), 'settlement');
      expect(CodeService.normalizeType('transfer'), 'transfer');
      expect(CodeService.normalizeType('T'), 'transfer');
      expect(CodeService.normalizeType('تحويل'), 'transfer');
    });

    test('does not change D/P/R operation normalization', () {
      expect(CodeService.normalizeType('debt'), 'debt');
      expect(CodeService.normalizeType('payment'), 'payment');
      expect(CodeService.normalizeType('return'), 'return');
    });

    test('uses short labels for linked operations', () {
      expect(
        Transaction.sourceInfo('cashbox_settlement').label,
        'تسوية',
      );
      expect(
        Transaction.sourceInfo('account_transfer').label,
        'تحويل',
      );
    });
  });
}
