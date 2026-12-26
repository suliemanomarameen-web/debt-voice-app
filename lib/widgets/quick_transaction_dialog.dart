import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/customer.dart';
import '../models/transaction.dart';
import '../services/accountant_service.dart';
import '../services/code_service.dart';
import '../services/logger_service.dart';
import '../services/cashbox_service.dart';
import 'account_transfer_dialog.dart';
import 'account_transfer_icon.dart';
import '../services/notification_dispatcher.dart';

/// نافذة "عملية جديدة" — مشتركة بين customers_tab و debts_tab
class QuickTransactionDialog {
  static String _normalizeArabic(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u0640]'), '')
        .replaceAll(RegExp(r'[أإآٱ]'), 'ا')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// عرض النافذة
  ///
  /// يعيد `true` إذا تم حفظ العملية، `null` أو `false` إذا أُلغيت
  static Future<bool?> show(
    BuildContext context, {
    String source = 'manual',
  }) async {
    final db = DatabaseHelper.instance;

    // 1. جلب العملاء النشطين
    final all = await db.activeCustomers();

    if (all.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('لا يوجد عملاء نشطون. أضف حساباً أولاً'),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return false;
    }

    // 2. جلب اسم المحاسب
    final accountant = await AccountantService.getAccountantName();

    // 3. متغيرات النافذة
    String? type;
    String? returnDirection;
    Customer? selectedCustomer;
    List<Transaction> availableOriginalTransactions = [];
    Transaction? selectedOriginalTransaction;
    final amountCtrl = TextEditingController();
    final itemsCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    final searchCtrl = TextEditingController();
    List<Customer> filtered = List.from(all);
    bool isSaving = false;
    final cashboxesEnabled = await CashboxService.isEnabled();
    final cashboxes = cashboxesEnabled
        ? await CashboxService.getCashboxes(enabledOnly: true)
        : <Map<String, dynamic>>[];
    String? manualCashboxId;
    String? detectedCashboxId;
    List<Map<String, dynamic>> selectedCustomerCashboxes = [];

    IconData cashboxIcon(Map<String, dynamic> box) {
      final id = box['cashbox_id'] as String? ?? '';
      final name = _normalizeArabic(box['name'] as String? ?? '');
      if (id == CashboxService.defaultCashboxId || name.contains('بقاله')) return Icons.shopping_cart_outlined;
      if (name.contains('رصيد') || name.contains('باقه') || id == 'cashbox_2') return Icons.phone_android;
      return Icons.account_balance_wallet_outlined;
    }

    if (!context.mounted) return false;

    Widget keepFocusedFieldVisible(Widget child) => Builder(
          builder: (fieldContext) => Focus(
            onFocusChange: (focused) {
              if (!focused) return;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!fieldContext.mounted) return;
                Scrollable.ensureVisible(
                  fieldContext,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOut,
                  alignment: 0.12,
                );
                // Reposition again after the keyboard has resized the dialog.
                Future.delayed(const Duration(milliseconds: 320), () {
                  if (!fieldContext.mounted) return;
                  Scrollable.ensureVisible(
                    fieldContext,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    alignment: 0.12,
                  );
                });
              });
            },
            child: child,
          ),
        );

    // 4. عرض النافذة
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setStateDialog) => AlertDialog(
            insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
            scrollable: false,
            title: Row(
              children: [
                const Icon(Icons.add_card, color: Colors.teal),
                const SizedBox(width: 8),
                const Expanded(child: Text('عملية جديدة')),
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 32, height: 32, alignment: Alignment.center,
                    decoration: BoxDecoration(color: Colors.deepPurple, borderRadius: BorderRadius.circular(12)),
                    child: IconButton(
                      tooltip: 'تحويل', padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                      onPressed: isSaving ? null : () async {
                        final transferred = await AccountTransferDialog.show(ctx);
                        if (transferred == true && dialogContext.mounted) Navigator.pop(dialogContext, true);
                      },
                      icon: const AccountTransferIcon(size: 23),
                    ),
                  ),
                  if (accountant != null && accountant.isNotEmpty) ...[
                    const SizedBox(width: 5),
                    Container(
                      height: 32, padding: const EdgeInsets.symmetric(horizontal: 8), alignment: Alignment.center,
                      decoration: BoxDecoration(color: Colors.teal.withOpacity(0.15), borderRadius: BorderRadius.circular(12), border: Border.all(color: Colors.teal.withOpacity(0.4))),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        const Icon(Icons.person, size: 12, color: Colors.teal), const SizedBox(width: 4),
                        Text(accountant, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.teal)),
                      ]),
                    ),
                  ],
                ]),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // ============ العميل ============
                    if (selectedCustomer != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.teal.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.teal),
                        ),
                        child: Row(
                          children: [
                            const Icon(Icons.person,
                                color: Colors.teal, size: 18),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                selectedCustomer!.name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.teal,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.close, size: 18),
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              onPressed: () {
                                setStateDialog(() {
                                  selectedCustomer = null;
                                  selectedCustomerCashboxes = [];
                                  searchCtrl.clear();
                                  filtered = List.from(all);
                                });
                              },
                            ),
                          ],
                        ),
                      ),
                    if (selectedCustomerCashboxes.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Wrap(spacing: 8, runSpacing: 6, children: selectedCustomerCashboxes.map((box) {
                        final amount = (box['balance'] as num?)?.toDouble() ?? (box['total'] as num?)?.toDouble() ?? 0;
                        final balanceColor = amount > 0 ? Colors.red : amount < 0 ? Colors.green : Colors.grey;
                        return Container(
                          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                          decoration: BoxDecoration(borderRadius: BorderRadius.circular(10), color: balanceColor.withOpacity(0.08), border: Border.all(color: balanceColor.withOpacity(0.4))),
                          child: Row(mainAxisSize: MainAxisSize.min, children: [
                            Icon(cashboxIcon(box), size: 17, color: balanceColor), const SizedBox(width: 5),
                            Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(box['name'] as String? ?? 'الصندوق', style: const TextStyle(fontSize: 10, color: Colors.grey)),
                              Text(amount.toStringAsFixed(0), style: TextStyle(color: balanceColor, fontSize: 12, fontWeight: FontWeight.bold)),
                            ]),
                          ]),
                        );
                      }).toList()),
                    ],
                    if (selectedCustomer == null) ...[
                      const SizedBox(height: 8),
                      keepFocusedFieldVisible(TextField(
                        controller: searchCtrl,
                        decoration: InputDecoration(
                          hintText: 'ابحث بالاسم...',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: searchCtrl.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'مسح البحث',
                                  icon: const Icon(Icons.close),
                                  onPressed: () {
                                    searchCtrl.clear();
                                    setStateDialog(() => filtered = List.from(all));
                                  },
                                ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                        ),
                        onChanged: (v) {
                          final query = _normalizeArabic(v);
                          setStateDialog(() {
                            filtered = all.where((c) =>
                                _normalizeArabic(c.name).contains(query)).toList();
                            int rank(Customer c) {
                              final name = _normalizeArabic(c.name);
                              if (name == query) return 0;
                              if (name.startsWith(query)) return 1;
                              return 2;
                            }
                            if (query.isNotEmpty) {
                              filtered.sort((a, b) => rank(a).compareTo(rank(b)));
                            }
                          });
                        },
                      )),
                      const SizedBox(height: 8),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 180),
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.grey.shade300),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: filtered.isEmpty
                            ? const Padding(
                                padding: EdgeInsets.all(20),
                                child: Center(
                                  child: Text(
                                    'لا توجد نتائج',
                                    style: TextStyle(color: Colors.grey),
                                  ),
                                ),
                              )
                            : ListView.builder(
                                shrinkWrap: true,
                                itemCount: filtered.length,
                                itemBuilder: (_, i) {
                                  final c = filtered[i];
                                  return ListTile(
                                    dense: true,
                                    leading: CircleAvatar(
                                      radius: 16,
                                      backgroundColor:
                                          Theme.of(ctx).colorScheme.primary,
                                      child: Text(
                                        c.name.characters.first,
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontSize: 12,
                                        ),
                                      ),
                                    ),
                                    title: Text(c.name),
                                    subtitle: c.phone != null &&
                                            c.phone!.isNotEmpty
                                        ? Text(
                                            c.phone!,
                                            style: const TextStyle(
                                                fontSize: 11),
                                          )
                                        : null,
                                    onTap: () async {
                                      final previous = await db.customerTransactions(c.id!);
                                      if (!ctx.mounted) return;
                                      setStateDialog(() {
                                        selectedCustomer = c;
                                        selectedCustomerCashboxes = [];
                                        availableOriginalTransactions = previous
                                            .where((t) =>
                                                !t.isDeleted &&
                                                !t.isReturn &&
                                                (t.type == 'debt' ||
                                                    t.type == 'payment') &&
                                                t.cloudId != null &&
                                                t.cloudId!.isNotEmpty)
                                            .toList();
                                        selectedOriginalTransaction = null;
                                      });
                                      try {
                                        final balances = await CashboxService.getCustomerBalances(c.id!);
                                        if (ctx.mounted) {
                                          setStateDialog(() => selectedCustomerCashboxes = balances);
                                        }
                                      } catch (e) {
                                        debugPrint('Load selected customer cashboxes failed: $e');
                                      }
                                    },
                                  );
                                },
                              ),
                      ),
                    ],



                    const Divider(height: 18),

                    // ============ نوع العملية ============
                    SegmentedButton<String>(
                      emptySelectionAllowed: true,
                      style: ButtonStyle(
                        backgroundColor: MaterialStateProperty.resolveWith<Color?>((states) {
                          if (!states.contains(MaterialState.selected)) return null;
                          switch (type) {
                            case 'debt': return Colors.red.shade100;
                            case 'payment': return Colors.green.shade100;
                            case 'return': return Colors.amber.shade100;
                            default: return null;
                          }
                        }),
                        foregroundColor: MaterialStateProperty.resolveWith<Color?>((states) {
                          if (!states.contains(MaterialState.selected)) return null;
                          switch (type) {
                            case 'debt': return Colors.red.shade900;
                            case 'payment': return Colors.green.shade900;
                            case 'return': return Colors.amber.shade900;
                            default: return null;
                          }
                        }),
                      ),
                      segments: const [
                        ButtonSegment(
                          value: 'debt',
                          label: _SegmentLabel('دين', Icons.arrow_upward),
                        ),
                        ButtonSegment(
                          value: 'payment',
                          label: _SegmentLabel('سداد', Icons.payments),
                        ),
                        ButtonSegment(
                          value: 'return',
                          label: _SegmentLabel(
                              'مرتجع', Icons.keyboard_return),
                        ),
                      ],
                      selected: type == null ? <String>{} : <String>{type!},
                      onSelectionChanged: (v) async {
                        final selectedType = v.first;
                        setStateDialog(() { type = selectedType; returnDirection = null; });
                        final description = selectedType == 'payment' ? noteCtrl.text : itemsCtrl.text;
                        final detected = await CashboxService.detectCashbox(description, selectedType);
                        if (ctx.mounted) setStateDialog(() => detectedCashboxId = detected);
                      },
                    ),
                    if (type == 'return') ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: FilledButton(
                              onPressed: isSaving
                                  ? null
                                  : () => setStateDialog(
                                      () => returnDirection = 'عليه'),
                              style: FilledButton.styleFrom(
                                backgroundColor: returnDirection == 'عليه' ? Colors.red : Colors.red.shade50,
                                foregroundColor: returnDirection == 'عليه' ? Colors.white : Colors.red,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                              child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('عليه', style: TextStyle(fontWeight: FontWeight.bold)),
                              if (returnDirection == 'عليه') ...[
                                const SizedBox(width: 6),
                                const Icon(Icons.check_circle, size: 18),
                              ],
                            ],
                          ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton(
                              onPressed: isSaving
                                  ? null
                                  : () => setStateDialog(
                                      () => returnDirection = 'له'),
                              style: FilledButton.styleFrom(
                                backgroundColor: returnDirection == 'له' ? Colors.green : Colors.green.shade50,
                                foregroundColor: returnDirection == 'له' ? Colors.white : Colors.green,
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                              ),
                              child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Text('له', style: TextStyle(fontWeight: FontWeight.bold)),
                              if (returnDirection == 'له') ...[
                                const SizedBox(width: 6),
                                const Icon(Icons.check_circle, size: 18),
                              ],
                            ],
                          ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    if (type == 'return' &&
                        availableOriginalTransactions.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      DropdownButtonFormField<String>(
                        value: selectedOriginalTransaction?.cloudId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'العملية الأصلية (اختياري)',
                          helperText: 'عند اختيارها يرث المرتجع صندوقها',
                          border: OutlineInputBorder(),
                        ),
                        items: availableOriginalTransactions
                            .map((t) => DropdownMenuItem<String>(
                                  value: t.cloudId,
                                  child: Text(
                                    '${t.displayLabel} • ${t.amount.toStringAsFixed(0)} ${t.currency}'
                                    '${t.code == null ? '' : ' • ${t.code}'}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ))
                            .toList(),
                        onChanged: isSaving
                            ? null
                            : (cloudId) => setStateDialog(() {
                                  selectedOriginalTransaction =
                                      availableOriginalTransactions.firstWhere(
                                    (t) => t.cloudId == cloudId,
                                  );
                                }),
                      ),
                    ],

                    const Divider(height: 18),

                    // ============ المبلغ ============
                    keepFocusedFieldVisible(TextField(
                      controller: amountCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        hintText: 'أدخل المبلغ',
                        prefixIcon: const Icon(Icons.account_balance_wallet_outlined),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 12),
                      ),
                    )),
                    const SizedBox(height: 16),

                    // ============ البيان / الأصناف ============
                    if (type == 'payment') ...[
                      const Text(
                        'البيان:',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Colors.grey,
                        ),
                      ),
                      const SizedBox(height: 6),
                      keepFocusedFieldVisible(TextField(
                        controller: noteCtrl,
                        onChanged: (value) async {
                          if (type == null) return;
                          detectedCashboxId = await CashboxService.detectCashbox(value, type!);
                          setStateDialog(() {});
                        },
                        decoration: InputDecoration(
                          hintText: 'مثال: دفعة شهر أكتوبر...',
                          prefixIcon:
                              const Icon(Icons.description_outlined),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                        ),
                      )),
                    ],
                    if (type != 'payment') ...[
                      keepFocusedFieldVisible(TextField(
                        controller: itemsCtrl,
                        onChanged: (value) async {
                          if (type == null) return;
                          detectedCashboxId = await CashboxService.detectCashbox(value, type!);
                          setStateDialog(() {});
                        },
                        decoration: InputDecoration(
                          hintText: 'الصنف او البيان',
                          prefixIcon:
                              const Icon(Icons.inventory_2_outlined),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 12),
                        ),
                      )),
                    ],
                    if (cashboxesEnabled && cashboxes.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(spacing: 6, runSpacing: 4, children: cashboxes.map((box) {
                        final id = box['cashbox_id'] as String;
                        final selected = (manualCashboxId ?? detectedCashboxId) == id;
                        final boxColor = Color(box['color'] as int);
                        return ChoiceChip(
                          label: Row(mainAxisSize: MainAxisSize.min, children: [Icon(cashboxIcon(box), size: 16), const SizedBox(width: 5), Text(box['name'] as String)]),
                          selected: selected,
                          onSelected: isSaving ? null : (_) => setStateDialog(() => manualCashboxId = id),
                          selectedColor: Colors.deepPurple.withOpacity(0.18),
                          side: BorderSide(color: selected ? Colors.deepPurple : boxColor.withOpacity(0.65), width: selected ? 2 : 1),
                          checkmarkColor: Colors.deepPurple,
                        );
                      }).toList()),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed:
                    isSaving ? null : () => Navigator.pop(dialogContext),
                child: const Text('إلغاء'),
              ),
              FilledButton.icon(
                onPressed: isSaving
                    ? null
                    : () async {
                        // ============ التحقق ============
                        if (type == null) {
                          ScaffoldMessenger.of(ctx).showSnackBar(const SnackBar(content: Text('اختر نوع العملية أولاً')));
                          return;
                        }
                        final selectedType = type!;
                        if (selectedType == 'return' && returnDirection == null) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('اختر اتجاه المرتجع: عليه أو له')),
                          );
                          return;
                        }

                        if (selectedCustomer == null) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(
                              content: Text('الرجاء اختيار عميل'),
                              backgroundColor: Colors.orange,
                              duration: Duration(seconds: 1),
                            ),
                          );
                          return;
                        }

                        final amt = double.tryParse(amountCtrl.text);
                        if (amt == null || amt <= 0) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(
                              content: Text('الرجاء إدخال مبلغ صحيح'),
                              backgroundColor: Colors.orange,
                              duration: Duration(seconds: 1),
                            ),
                          );
                          return;
                        }

                        setStateDialog(() => isSaving = true);

                        try {
                          // ============ منع التكرار ============
                          final storedType = selectedType == 'return'
                              ? (returnDirection == 'عليه' ? 'debt' : 'payment')
                              : selectedType;

                          final isDuplicate =
                              await db.transactionExistsRecent(
                            customerId: selectedCustomer!.id!,
                            amount: amt,
                            type: storedType,
                            window: const Duration(seconds: 30),
                          );

                          if (isDuplicate) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              const SnackBar(
                                content: Text(
                                    '⚠️ هذه العملية مسجلة بالفعل (خلال آخر 30 ثانية)'),
                                backgroundColor: Colors.orange,
                                duration: Duration(seconds: 2),
                              ),
                            );
                            setStateDialog(() => isSaving = false);
                            return;
                          }

                          // ============ توليد الرمز ============
                          String? code;
                          try {
                            code = await CodeService.generateCode(selectedType);
                          } catch (_) {}

                          // ============ نص إضافي ============
                          String extraText;
                          if (selectedType == 'payment') {
                            extraText = noteCtrl.text.trim();
                          } else if (selectedType == 'return') {
                            extraText = 'مرتجع ${returnDirection!}'
                                '${itemsCtrl.text.trim().isEmpty ? '' : ': ${itemsCtrl.text.trim()}'}';
                          } else {
                            extraText = itemsCtrl.text.trim();
                          }

                          // ============ حفظ العملية ============
                          final createdAt = DateTime.now().toIso8601String();
                          final originalTransaction =
                              selectedType == 'return' ? selectedOriginalTransaction : null;
                          final cashboxId = originalTransaction != null
                              ? (originalTransaction.cashboxId ??
                                  CashboxService.defaultCashboxId)
                              : (manualCashboxId ??
                                  detectedCashboxId ??
                                  await CashboxService.detectCashbox(
                                      extraText, selectedType));
                          final transactionId =
                              await db.insertTransaction(Transaction(
                            customerId: selectedCustomer!.id!,
                            code: code,
                            accountant: accountant,
                            source: source,
                            amount: amt,
                            type: storedType,
                            items: extraText,
                            cashboxId: cashboxId,
                            originalTransactionCloudId:
                                originalTransaction?.cloudId,
                            createdAt: createdAt,
                          ));
                          if (selectedType == 'payment') {
                            await CashboxService.allocatePayment(
                              paymentTransactionId: transactionId,
                              preferredCashboxId: cashboxId,
                            );
                          }
                          if (selectedType == 'return' && storedType == 'payment') {
                            await CashboxService.recordReturnCredit(
                              transactionId: transactionId,
                              cashboxId: cashboxId,
                            );
                          }

                          // ============ تسجيل الحدث ============
                          final typeLabelForLog = {
                            'debt': 'دين',
                            'payment': 'سداد',
                            'return': 'مرتجع',
                          }[selectedType]!;

                          await LoggerService.logTransactionAdded(
                            typeLabel: typeLabelForLog,
                            customerName: selectedCustomer!.name,
                            amount: amt,
                            currency: 'YER',
                            code: code,
                            accountant: accountant,
                            source: source,
                          );

                          // ============ الإشعارات (واتساب) ============
                          final newBalance =
                              await db.customerBalance(selectedCustomer!.id!);

                          await NotificationDispatcher.afterTransactionAdded(
                            customerId: selectedCustomer!.id!,
                            customerName: selectedCustomer!.name,
                            phone: selectedCustomer!.phone,
                            type: storedType,
                            amount: amt,
                            newBalance: newBalance,
                            source: source,
                            code: code,
                            items: extraText,
                            accountant: accountant,
                            createdAt: createdAt,
                          );

                          // ============ إغلاق + SnackBar ============
                          if (!dialogContext.mounted) return;
                          Navigator.pop(dialogContext, true);

                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                  'تم تسجيل $typeLabelForLog بقيمة ${amt.toStringAsFixed(0)} ريال'),
                              backgroundColor: Colors.green,
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        } finally {
                          if (ctx.mounted) {
                            setStateDialog(() => isSaving = false);
                          }
                        }
                      },
                icon: isSaving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.check),
                label: Text(isSaving ? 'جاري الحفظ...' : 'حفظ'),
                style: FilledButton.styleFrom(backgroundColor: Colors.teal),
              ),
            ],
          ),
        ),
      ),
    );

    amountCtrl.dispose();
    itemsCtrl.dispose();
    noteCtrl.dispose();
    searchCtrl.dispose();
    return result ?? false;
  }
}

/// Widget مساعد للـ SegmentedButton
class _SegmentLabel extends StatelessWidget {
  final String text;
  final IconData icon;
  const _SegmentLabel(this.text, this.icon);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, style: const TextStyle(fontSize: 12)),
          const SizedBox(height: 2),
          Icon(icon, size: 16),
        ],
      ),
    );
  }
}
