import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../models/customer.dart';
import '../services/account_transfer_service.dart';
import '../services/accountant_service.dart';
import '../services/cashbox_service.dart';
import '../services/permission_gate.dart';
import 'account_transfer_icon.dart';

class AccountTransferDialog {
  static Future<bool?> show(
    BuildContext context, {
    int? fromCustomerId,
    int? toCustomerId,
    double? initialAmount,
    String title = 'تحويل',
  }) async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إجراء التحويلات',
    )) return false;

    if (!await CashboxService.isEnabled()) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('فعّل نظام الصناديق أولاً لإجراء التحويل')),
      );
      return false;
    }

    final customers = await DatabaseHelper.instance.activeCustomers();
    final cashboxes = await CashboxService.getCashboxes(enabledOnly: true);
    if (!context.mounted) return false;
    if (customers.length < 2) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('يلزم وجود حسابين نشطين على الأقل')),
      );
      return false;
    }
    if (cashboxes.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('لا توجد صناديق مفعّلة للتحويل')),
      );
      return false;
    }

    Customer? from;
    if (fromCustomerId != null) {
      final matches = customers.where((c) => c.id == fromCustomerId);
      if (matches.isNotEmpty) from = matches.first;
    }
    Customer? to;
    if (toCustomerId != null && toCustomerId != from?.id) {
      final matches = customers.where((c) => c.id == toCustomerId);
      if (matches.isNotEmpty) to = matches.first;
    }
    final amountController = TextEditingController(
      text: initialAmount == null ? '' : initialAmount.toStringAsFixed(0),
    );
    bool saving = false;
    String? sourceCashboxId = cashboxes.first['cashbox_id'] as String;
    String? targetCashboxId = cashboxes.first['cashbox_id'] as String;
    List<Map<String, dynamic>> sourceBoxes = cashboxes
        .map((box) => <String, dynamic>{...box, 'balance': 0.0})
        .toList();
    List<Map<String, dynamic>> targetBoxes = cashboxes
        .map((box) => <String, dynamic>{...box, 'balance': 0.0})
        .toList();

    IconData cashboxIcon(Map<String, dynamic> box) {
      final name = (box['name'] as String? ?? '').replaceAll('ة', 'ه');
      if (name.contains('بقال')) return Icons.shopping_cart_outlined;
      if (name.contains('رصيد') || name.contains('باق')) return Icons.phone_android;
      return Icons.account_balance_wallet_outlined;
    }

    Color balanceColor(double value) => value > 0
        ? Colors.red
        : value < 0 ? Colors.green : Colors.grey;

    Future<void> loadSourceBoxes(int customerId) async {
      final balances = await CashboxService.getCustomerBalances(customerId);
      final byId = <String, double>{
        for (final row in balances)
          row['cashbox_id'] as String: (row['balance'] as num).toDouble(),
      };
      sourceBoxes = cashboxes.map((box) {
        final id = box['cashbox_id'] as String;
        return <String, dynamic>{...box, 'balance': byId[id] ?? 0.0};
      }).toList();
      final usable = sourceBoxes.where((box) =>
          ((box['balance'] as num).toDouble()).abs() > 0.000001).toList();
      final preferred = usable.isNotEmpty ? usable.first : sourceBoxes.first;
      if (!sourceBoxes.any((box) => box['cashbox_id'] == sourceCashboxId) ||
          (usable.isNotEmpty &&
              !usable.any((box) => box['cashbox_id'] == sourceCashboxId))) {
        sourceCashboxId = preferred['cashbox_id'] as String;
      }
    }

    Future<void> loadTargetBoxes(int customerId) async {
      final balances = await CashboxService.getCustomerBalances(customerId);
      final byId = <String, double>{
        for (final row in balances)
          row['cashbox_id'] as String: (row['balance'] as num).toDouble(),
      };
      targetBoxes = cashboxes.map((box) {
        final id = box['cashbox_id'] as String;
        return <String, dynamic>{...box, 'balance': byId[id] ?? 0.0};
      }).toList();
      if (!targetBoxes.any((box) => box['cashbox_id'] == targetCashboxId)) {
        targetCashboxId = targetBoxes.first['cashbox_id'] as String;
      }
    }

    if (from != null) await loadSourceBoxes(from!.id!);
    if (to != null) await loadTargetBoxes(to!.id!);

    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
            constraints: const BoxConstraints(maxWidth: 560),
            title: Row(
              children: [
                const AccountTransferIcon(size: 30),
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
                    onChanged: saving ? null : (v) async {
                      if (v == null) return;
                      setState(() {
                        from = v;
                        if (to?.id == v.id) to = null;
                        sourceCashboxId = null;
                      });
                      try {
                        await loadSourceBoxes(v.id!);
                        if (ctx.mounted) setState(() {});
                      } catch (e) {
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text('تعذر تحميل أرصدة الصناديق: $e')),
                          );
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  const Align(alignment: Alignment.centerRight, child: Text('صندوق المصدر', style: TextStyle(fontWeight: FontWeight.bold))),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: sourceBoxes.map((box) {
                      final id = box['cashbox_id'] as String;
                      final value = (box['balance'] as num).toDouble();
                      final configured = Color(box['color'] as int);
                      final selected = sourceCashboxId == id;
                      final direction = value > 0 ? 'عليه' : value < 0 ? 'له' : 'متوازن';
                      final amountColor = balanceColor(value);
                      return ChoiceChip(
                        selected: selected,
                        onSelected: saving ? null : (_) => setState(() => sourceCashboxId = id),
                        selectedColor: configured.withOpacity(0.22),
                        side: BorderSide(color: configured, width: selected ? 2 : 1),
                        label: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(cashboxIcon(box), size: 17, color: configured),
                          const SizedBox(width: 5),
                          Text(box['name'] as String, style: TextStyle(color: configured, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 5),
                          Text('${value.abs().toStringAsFixed(0)} ($direction)', style: TextStyle(color: amountColor, fontSize: 11, fontWeight: FontWeight.bold)),
                        ]),
                      );
                    }).toList(),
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
                    onChanged: saving ? null : (v) async {
                      if (v == null) return;
                      setState(() => to = v);
                      try {
                        await loadTargetBoxes(v.id!);
                        if (ctx.mounted) setState(() {});
                      } catch (e) {
                        if (ctx.mounted) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            SnackBar(content: Text('تعذر تحميل أرصدة صناديق الوجهة: $e')),
                          );
                        }
                      }
                    },
                  ),
                  const SizedBox(height: 10),
                  const Align(alignment: Alignment.centerRight, child: Text('صندوق الوجهة', style: TextStyle(fontWeight: FontWeight.bold))),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 7,
                    runSpacing: 7,
                    children: targetBoxes.map((box) {
                      final id = box['cashbox_id'] as String;
                      final value = (box['balance'] as num).toDouble();
                      final configured = Color(box['color'] as int);
                      final selected = targetCashboxId == id;
                      final direction = value > 0 ? 'عليه' : value < 0 ? 'له' : 'متوازن';
                      final amountColor = balanceColor(value);
                      return ChoiceChip(
                        selected: selected,
                        onSelected: saving ? null : (_) => setState(() => targetCashboxId = id),
                        selectedColor: configured.withOpacity(0.22),
                        side: BorderSide(color: configured, width: selected ? 2 : 1),
                        label: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(cashboxIcon(box), size: 17, color: configured),
                          const SizedBox(width: 5),
                          Text(box['name'] as String, style: TextStyle(color: configured, fontWeight: FontWeight.w600)),
                          const SizedBox(width: 5),
                          Text('${value.abs().toStringAsFixed(0)} ($direction)', style: TextStyle(color: amountColor, fontSize: 11, fontWeight: FontWeight.bold)),
                        ]),
                      );
                    }).toList(),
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
                      sourceCashboxId == null || targetCashboxId == null ||
                      amount == null || !amount.isFinite || amount <= 0) {
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      const SnackBar(content: Text('حدد الحسابين والصندوقين وأدخل مبلغاً صحيحاً')),
                    );
                    return;
                  }
                  setState(() => saving = true);
                  try {
                    final accountant = await AccountantService.getAccountantName();
                    await AccountTransferService.createTransfer(
                      fromCustomerId: from!.id!,
                      toCustomerId: to!.id!,
                      sourceCashboxId: sourceCashboxId!,
                      targetCashboxId: targetCashboxId!,
                      amount: amount,
                      accountant: accountant ?? 'غير معروف',
                    );
                    if (dialogContext.mounted) Navigator.pop(dialogContext, true);
                  } catch (e) {
                    if (dialogContext.mounted) setState(() => saving = false);
                    if (ctx.mounted) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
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
