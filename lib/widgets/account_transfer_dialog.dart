import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/customer.dart';
import '../services/account_transfer_service.dart';
import '../services/accountant_service.dart';
import '../services/permission_gate.dart';
import 'account_transfer_icon.dart';

class AccountTransferDialog {
  static Future<bool?> show(
    BuildContext context, {
    int? fromCustomerId,
    String title = 'تحويل',
  }) async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إجراء التحويلات',
    )) return false;
    final customers = await DatabaseHelper.instance.activeCustomers();
    if (!context.mounted) return false;
    if (customers.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يلزم وجود حسابين نشطين على الأقل')),
      );
      return false;
    }
    Customer? from;
    if (fromCustomerId != null) {
      final matches = customers.where((c) => c.id == fromCustomerId);
      if (matches.isNotEmpty) from = matches.first;
    }
    Customer? to;
    final amountController = TextEditingController();
    bool saving = false;

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Row(
              children: [
                const AccountTransferIcon(size: 26),
                const SizedBox(width: 8),
                Text(title),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<Customer>(
                    value: from,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'من الحساب',
                      border: OutlineInputBorder(),
                    ),
                    items: customers.map((c) => DropdownMenuItem(
                      value: c,
                      child: Text(c.name, overflow: TextOverflow.ellipsis),
                    )).toList(),
                    onChanged: saving ? null : (v) => setState(() {
                      from = v;
                      if (to?.id == v?.id) to = null;
                    }),
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<Customer>(
                    value: to,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'إلى الحساب',
                      border: OutlineInputBorder(),
                    ),
                    items: customers.where((c) => c.id != from?.id).map((c) =>
                      DropdownMenuItem(
                        value: c,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      )).toList(),
                    onChanged: saving ? null : (v) => setState(() => to = v),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: amountController,
                    enabled: !saving,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'المبلغ',
                      prefixIcon: Icon(Icons.account_balance_wallet_outlined),
                      suffixText: 'ريال',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: saving ? null : () => Navigator.pop(dialogContext, false),
                child: const Text('إلغاء'),
              ),
              FilledButton.icon(
                onPressed: saving ? null : () async {
                  final amount = double.tryParse(
                    amountController.text.trim().replaceAll(',', '.'),
                  );
                  if (from == null || to == null || from!.id == to!.id ||
                      amount == null || !amount.isFinite || amount <= 0) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('حدد الحسابين وأدخل مبلغاً صحيحاً')),
                    );
                    return;
                  }
                  setState(() => saving = true);
                  try {
                    final accountant = await AccountantService.getAccountantName();
                    await AccountTransferService.createTransfer(
                      fromCustomerId: from!.id!,
                      toCustomerId: to!.id!,
                      amount: amount,
                      accountant: accountant ?? 'غير معروف',
                    );
                    if (dialogContext.mounted) Navigator.pop(dialogContext, true);
                  } catch (e) {
                    if (dialogContext.mounted) setState(() => saving = false);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('تعذر تنفيذ التحويل: $e')),
                      );
                    }
                  }
                },
                icon: saving
                    ? const SizedBox(width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.check),
                label: const Text('تأكيد التحويل'),
              ),
            ],
          ),
        ),
      ),
    );
    amountController.dispose();
    return result;
  }
}
