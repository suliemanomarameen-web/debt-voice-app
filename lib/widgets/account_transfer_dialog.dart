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
    String title = 'تحويل بين الحسابات',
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
    final fromSearchController = TextEditingController();
    final toSearchController = TextEditingController();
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
            title: Row(
              children: [
                const AccountTransferIcon(size: 30),
                const SizedBox(width: 8),
                const Text('تحويل بين الحسابات'),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: fromSearchController,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'ابحث في من الحساب',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  if (fromSearchController.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Builder(builder: (searchContext) {
                      final query = fromSearchController.text.trim().toLowerCase();
                      final matches = customers.where((c) =>
                          c.id != to?.id && c.name.toLowerCase().contains(query)).toList();
                      if (matches.isEmpty) {
                        return const ListTile(
                          dense: true,
                          leading: Icon(Icons.search_off),
                          title: Text('لا توجد حسابات مطابقة'),
                        );
                      }
                      return ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: ListView(
                          shrinkWrap: true,
                          children: matches.map((customer) => ListTile(
                            dense: true,
                            leading: const Icon(Icons.person_outline),
                            title: Text(customer.name, overflow: TextOverflow.ellipsis),
                            selected: from?.id == customer.id,
                            onTap: saving ? null : () async {
                              setState(() {
                                from = customer;
                                if (to?.id == customer.id) to = null;
                                sourceCashboxId = null;
                                fromSearchController.clear();
                              });
                              try {
                                await loadSourceBoxes(customer.id!);
                                if (ctx.mounted) setState(() {});
                              } catch (e) {
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text('تعذر تحميل أرصدة الصناديق: $e')),
                                  );
                                }
                              }
                            },
                          )).toList(),
                        ),
                      );
                    }),
                  ],
                  if (from != null)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.check_circle_outline, color: Colors.green),
                      title: Text('من الحساب: ${from!.name}', overflow: TextOverflow.ellipsis),
                    ),
                  const SizedBox(height: 10),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: sourceBoxes.map((box) {
                      final id = box['cashbox_id'] as String;
                      final value = (box['balance'] as num).toDouble();
                      final configured = Color(box['color'] as int);
                      final selected = sourceCashboxId == id;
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
                          Text('${value < 0 ? '-' : ''}${value.abs().toStringAsFixed(0)}', style: TextStyle(color: amountColor, fontSize: 11, fontWeight: FontWeight.bold)),
                        ]),
                      );
                      }).toList(),
                    ),
                  ),
                  const Divider(height: 24, thickness: 1),
                  TextField(
                    controller: toSearchController,
                    enabled: !saving,
                    decoration: const InputDecoration(
                      labelText: 'ابحث في إلى الحساب',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  if (toSearchController.text.trim().isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Builder(builder: (searchContext) {
                      final query = toSearchController.text.trim().toLowerCase();
                      final matches = customers.where((c) =>
                          c.id != from?.id && c.name.toLowerCase().contains(query)).toList();
                      if (matches.isEmpty) {
                        return const ListTile(
                          dense: true,
                          leading: Icon(Icons.search_off),
                          title: Text('لا توجد حسابات مطابقة'),
                        );
                      }
                      return ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 180),
                        child: ListView(
                          shrinkWrap: true,
                          children: matches.map((customer) => ListTile(
                            dense: true,
                            leading: const Icon(Icons.person_outline),
                            title: Text(customer.name, overflow: TextOverflow.ellipsis),
                            selected: to?.id == customer.id,
                            onTap: saving ? null : () async {
                              setState(() {
                                to = customer;
                                toSearchController.clear();
                              });
                              try {
                                await loadTargetBoxes(customer.id!);
                                if (ctx.mounted) setState(() {});
                              } catch (e) {
                                if (ctx.mounted) {
                                  ScaffoldMessenger.of(ctx).showSnackBar(
                                    SnackBar(content: Text('تعذر تحميل أرصدة صناديق الوجهة: $e')),
                                  );
                                }
                              }
                            },
                          )).toList(),
                        ),
                      );
                    }),
                  ],
                  if (to != null)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.check_circle_outline, color: Colors.green),
                      title: Text('إلى الحساب: ${to!.name}', overflow: TextOverflow.ellipsis),
                    ),
                  const SizedBox(height: 10),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: targetBoxes.map((box) {
                      final id = box['cashbox_id'] as String;
                      final value = (box['balance'] as num).toDouble();
                      final configured = Color(box['color'] as int);
                      final selected = targetCashboxId == id;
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
                          Text('${value < 0 ? '-' : ''}${value.abs().toStringAsFixed(0)}', style: TextStyle(color: amountColor, fontSize: 11, fontWeight: FontWeight.bold)),
                        ]),
                      );
                      }).toList(),
                    ),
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
    fromSearchController.dispose();
    toSearchController.dispose();
    return result;
  }
}
