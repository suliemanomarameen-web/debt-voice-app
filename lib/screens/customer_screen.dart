import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';
import '../db/database_helper.dart';
import '../models/customer.dart';
import '../models/log_event.dart';
import '../models/transaction.dart';
import '../services/accountant_service.dart';
import '../services/code_service.dart';
import '../services/date_filter.dart';
import '../services/export_service.dart';
import '../services/logger_service.dart';
import '../services/cashbox_service.dart';
import '../services/account_transfer_service.dart';
import '../widgets/account_transfer_dialog.dart';
import '../widgets/account_transfer_icon.dart';
import '../services/pdf_service.dart';
import '../services/permission_gate.dart';
import '../services/whatsapp_service.dart';
import '../services/notification_dispatcher.dart';
import '../config/app_settings.dart';
import '../services/settings_service.dart';
import 'add_account_screen.dart';
import 'share_receipt_screen.dart';

class CustomerScreen extends StatefulWidget {
  final Customer customer;
  const CustomerScreen({super.key, required this.customer});
  @override
  State<CustomerScreen> createState() => _CustomerScreenState();
}

class _CustomerScreenState extends State<CustomerScreen> {
  final db = DatabaseHelper.instance;
  double _balance = 0;
  List<Transaction> _allTx = [];
  List<Transaction> _tx = [];
  List<Map<String, dynamic>> _cashboxBalances = [];
  DateFilter _dateFilter = DateFilter();
  bool _alertShown = false;
  bool _isLoading = true;
  late Customer _customer;

  @override
  void initState() {
    super.initState();
    _customer = widget.customer;
    _load();
    PermissionCache.refresh();
  }

  Future<void> _load() async {
    if (mounted) setState(() => _isLoading = true);
    try {
      // Load the customer data and transaction history independently of
      // optional cashbox summaries, so a cashbox error cannot hide transactions.
      final bal = await db.customerBalance(_customer.id!);
      final allTx = await db.customerTransactions(_customer.id!);
      final updated = await db.getCustomer(_customer.id!);
      if (updated != null) _customer = updated;

      if (!mounted) return;
      setState(() {
        _balance = bal;
        _allTx = allTx;
        _applyFilter();
        _isLoading = false;
      });

      // Cashbox summaries are supplementary; their failure must not block
      // the customer's balance or transaction list.
      try {
        final cashboxBalances =
            await CashboxService.getCustomerBalances(_customer.id!);
        if (mounted) {
          setState(() => _cashboxBalances = cashboxBalances);
        }
      } catch (e) {
        debugPrint('Customer cashbox summary load failed: $e');
      }

      if (!_alertShown &&
          _customer.isOverLimit(bal) &&
          _customer.maxBalance != null) {
        _alertShown = true;
        await LoggerService.logCustomerLimitExceeded(
          name: _customer.name,
          balance: bal,
          maxBalance: _customer.maxBalance!,
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _showLimitWarning();
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('تعذر تحديث بيانات العميل: $e'),
          backgroundColor: Colors.red,
          action: SnackBarAction(label: 'إعادة المحاولة', onPressed: _load),
        ),
      );
    }
  }

  void _applyFilter() {
    _tx = _allTx.where((t) => _dateFilter.matches(t.createdAt)).toList();
  }

  Future<void> _showAccountTransferDialog() async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إجراء التحويلات',
    )) return;
    final saved = await AccountTransferDialog.show(
      context,
      fromCustomerId: _customer.id,
    );
    if (saved == true && mounted) {
      await _load();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تسجيل التحويل بين الحسابات')),
      );
    }
  }

  Future<void> _showCashboxSettlementDialog() async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إجراء التسويات',
    )) return;

    final sources = _cashboxBalances.where((box) =>
        (box['balance'] as num).toDouble() < -0.000001).toList();
    final targets = _cashboxBalances.where((box) =>
        (box['balance'] as num).toDouble() > 0.000001).toList();
    if (sources.isEmpty || targets.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('لا توجد أرصدة متقابلة حالياً لإجراء التسوية')),
        );
      }
      return;
    }

    String sourceId = sources.first['cashbox_id'] as String;
    String targetId = targets.first['cashbox_id'] as String;
    final amountController = TextEditingController();
    bool saving = false;

    double availableAmount() {
      final source = sources.firstWhere((b) => b['cashbox_id'] == sourceId);
      final target = targets.firstWhere((b) => b['cashbox_id'] == targetId);
      final credit = -(source['balance'] as num).toDouble();
      final debt = (target['balance'] as num).toDouble();
      return credit < debt ? credit : debt;
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (ctx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.swap_horiz, color: Colors.teal),
                SizedBox(width: 8),
                Expanded(child: Text('تسوية')),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'انقل جزءاً من رصيد العميل الدائن في صندوق إلى مديونيته في صندوق آخر. لا يتغير الرصيد الإجمالي.',
                    style: TextStyle(fontSize: 12),
                  ),
                  const SizedBox(height: 14),
                  DropdownButtonFormField<String>(
                    value: sourceId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'الصندوق الذي له فيه رصيد',
                      border: OutlineInputBorder(),
                    ),
                    items: sources.map((box) => DropdownMenuItem<String>(
                      value: box['cashbox_id'] as String,
                      child: Text(
                        '${box['name']} — له ${(-(box['balance'] as num).toDouble()).toStringAsFixed(0)} ريال',
                        overflow: TextOverflow.ellipsis,
                      ),
                    )).toList(),
                    onChanged: saving ? null : (value) {
                      if (value == null) return;
                      setDialogState(() {
                        sourceId = value;
                        amountController.clear();
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: targetId,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'الصندوق الذي عليه فيه دين',
                      border: OutlineInputBorder(),
                    ),
                    items: targets.map((box) => DropdownMenuItem<String>(
                      value: box['cashbox_id'] as String,
                      child: Text(
                        '${box['name']} — عليه ${(box['balance'] as num).toDouble().toStringAsFixed(0)} ريال',
                        overflow: TextOverflow.ellipsis,
                      ),
                    )).toList(),
                    onChanged: saving ? null : (value) {
                      if (value == null) return;
                      setDialogState(() {
                        targetId = value;
                        amountController.clear();
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: amountController,
                    enabled: !saving,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: InputDecoration(
                      labelText: 'مبلغ التسوية',
                      suffixText: 'ريال',
                      helperText: 'الحد الأقصى: ${availableAmount().toStringAsFixed(2)} ريال',
                      border: const OutlineInputBorder(),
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
                  if (amount == null || !amount.isFinite || amount <= 0) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('أدخل مبلغاً صحيحاً')),
                    );
                    return;
                  }
                  if (amount - availableAmount() > 0.000001) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('المبلغ أكبر من الرصيد المتاح للتسوية')),
                    );
                    return;
                  }
                  setDialogState(() => saving = true);
                  try {
                    final accountant = await AccountantService.getAccountantName();
                    await CashboxService.createSettlement(
                      customerId: _customer.id!,
                      sourceCashboxId: sourceId,
                      targetCashboxId: targetId,
                      amount: amount,
                      accountant: accountant ?? 'غير معروف',
                    );
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext, true);
                    }
                  } catch (e) {
                    if (dialogContext.mounted) {
                      setDialogState(() => saving = false);
                    }
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text('تعذرت التسوية: $e')),
                      );
                    }
                  }
                },
                icon: saving
                    ? const SizedBox(
                        width: 16, height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.check),
                label: const Text('تأكيد التسوية'),
              ),
            ],
          ),
        ),
      ),
    );
    amountController.dispose();
    if (saved == true && mounted) {
      await _load();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم تسجيل التسوية مع حفظ طرفيها'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  Future<void> _cancelAccountTransfer(Transaction transaction) async {
    if (!await PermissionGate.require(
      context,
      'delete_transactions',
      message: 'ليس لديك صلاحية إلغاء التحويلات',
    )) return;
    if (transaction.cloudId == null || transaction.cloudId!.isEmpty) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إلغاء التحويل'),
          content: const Text('سيتم إلغاء التحويل من الحسابين معاً وإعادة الأرصدة. هل تريد المتابعة؟'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('رجوع')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إلغاء التحويل'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      final accountant = await AccountantService.getAccountantName();
      await AccountTransferService.cancelTransfer(
        transactionCloudId: transaction.cloudId!,
        accountant: accountant ?? 'غير معروف',
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم إلغاء التحويل من الحسابين')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر إلغاء التحويل: $e')),
        );
      }
    }
  }

  Future<void> _cancelCashboxSettlement(Transaction transaction) async {
    if (!await PermissionGate.require(
      context,
      'delete_transactions',
      message: 'ليس لديك صلاحية إلغاء التسويات',
    )) return;
    if (transaction.cloudId == null || transaction.cloudId!.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر تحديد طرفي التسوية')),
      );
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('إلغاء التسوية'),
          content: const Text(
            'سيتم إلغاء طرفي التسوية معاً وإعادة الأرصدة إلى ما كانت عليه. هل تريد المتابعة؟',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('إلغاء التسوية'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    try {
      final accountant = await AccountantService.getAccountantName();
      await CashboxService.cancelSettlement(
        transactionCloudId: transaction.cloudId!,
        accountant: accountant ?? 'غير معروف',
      );
      await _load();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم إلغاء التسوية وإعادة الأرصدة')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر إلغاء التسوية: $e')),
        );
      }
    }
  }

  String _formatDateTime(String iso) {
    try {
      final dt = DateTime.parse(iso).toLocal();
      final y = dt.year;
      final m = dt.month.toString().padLeft(2, '0');
      final d = dt.day.toString().padLeft(2, '0');
      final h = dt.hour.toString().padLeft(2, '0');
      final min = dt.minute.toString().padLeft(2, '0');
      return '$y/$m/$d - $h:$min';
    } catch (_) {
      return iso.length >= 16 ? iso.substring(0, 16) : iso;
    }
  }

  Future<void> _copyCode(String code) async {
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white, size: 18),
            const SizedBox(width: 8),
            Text('تم نسخ الرمز: $code'),
          ],
        ),
        backgroundColor: Colors.green,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showLimitWarning() {
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber, color: Colors.red, size: 28),
              SizedBox(width: 8),
              Text('تنبيه', style: TextStyle(color: Colors.red)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'رصيد "${_customer.name}" تجاوز الحد الأقصى.',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              _warningRow('الرصيد الحالي',
                  '${_balance.toStringAsFixed(0)} ريال', Colors.red),
              const SizedBox(height: 4),
              _warningRow(
                'الحد الأقصى',
                '${_customer.maxBalance!.toStringAsFixed(0)} ريال',
                Colors.grey,
              ),
              const SizedBox(height: 4),
              _warningRow(
                'التجاوز',
                '+${(_balance - _customer.maxBalance!).toStringAsFixed(0)} ريال',
                Colors.orange,
              ),
            ],
          ),
          actions: [
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(ctx),
              child: const Text('تم'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _warningRow(String label, String value, Color color) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(label, style: const TextStyle(fontSize: 13)),
        Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.bold,
            color: color,
          ),
        ),
      ],
    );
  }

  Future<void> _sendWhatsAppReminder() async {
    if (!await PermissionGate.require(
      context,
      'export_data',
      message: 'ليس لديك صلاحية إرسال تذكيرات',
    )) return;

    if (_customer.phone == null || _customer.phone!.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا يوجد رقم هاتف لهذا العميل'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    try {
      await WhatsAppService.sendReminder(
        phone: _customer.phone,
        customerName: _customer.name,
        balance: _balance,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('خطأ: ${e.toString()}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }


  Future<void> _showReminderActions() async {
    if (!await PermissionGate.require(context, 'export_data',
        message: 'ليس لديك صلاحية التصدير')) return;
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheet) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('خيارات العميل',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            ),
            ListTile(
              leading: const Icon(Icons.notifications_active, color: Colors.green),
              title: const Text('تذكير بالرصيد'),
              subtitle: const Text('إرسال رسالة التذكير'),
              onTap: () { Navigator.pop(sheet); _sendWhatsAppReminder(); },
            ),
            ListTile(
              leading: const Icon(Icons.receipt_long, color: Colors.blue),
              title: const Text('كشف حساب نصي'),
              subtitle: const Text('تحديد الفترة والترتيب ثم النسخ أو المشاركة أو الطباعة'),
              onTap: () { Navigator.pop(sheet); _showTextStatementOptions(); },
            ),
          ]),
        ),
      ),
    );
  }

  String _statementDate(DateTime d) =>
      '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

  String _statementAmount(double n) =>
      n.abs().toStringAsFixed(n == n.roundToDouble() ? 0 : 2);

  String _balanceLabel(double n) =>
      n > 0 ? 'عليكم' : n < 0 ? 'لكم' : 'متوازن';

  Future<void> _showTextStatementOptions() async {
    DateTime? from, to;
    bool ascending = true, openingVisible = true, runningVisible = true;
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dialog) => StatefulBuilder(
        builder: (ctx, setD) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('إعداد كشف الحساب'),
            content: SingleChildScrollView(child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(contentPadding: EdgeInsets.zero,
                  title: Text(from == null ? 'من تاريخ: البداية' : 'من: ${_statementDate(from!)}'),
                  leading: const Icon(Icons.calendar_today),
                  onTap: () async {
                    final d = await showDatePicker(context: ctx,
                      initialDate: from ?? to ?? DateTime.now(),
                      firstDate: DateTime(2000), lastDate: DateTime(2100));
                    if (d != null) setD(() => from = d);
                  }),
                ListTile(contentPadding: EdgeInsets.zero,
                  title: Text(to == null ? 'إلى تاريخ: حتى الآن' : 'إلى: ${_statementDate(to!)}'),
                  leading: const Icon(Icons.event),
                  onTap: () async {
                    final d = await showDatePicker(context: ctx,
                      initialDate: to ?? from ?? DateTime.now(),
                      firstDate: DateTime(2000), lastDate: DateTime(2100));
                    if (d != null) setD(() => to = d);
                  }),
                const Divider(),
                RadioListTile<bool>(contentPadding: EdgeInsets.zero, dense: true,
                  value: true, groupValue: ascending,
                  title: const Text('تصاعدي: الأقدم أولاً'),
                  onChanged: (v) => setD(() => ascending = v ?? true)),
                RadioListTile<bool>(contentPadding: EdgeInsets.zero, dense: true,
                  value: false, groupValue: ascending,
                  title: const Text('تنازلي: الأحدث أولاً'),
                  onChanged: (v) => setD(() => ascending = v ?? false)),
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true,
                  value: openingVisible, title: const Text('إظهار الرصيد السابق'),
                  onChanged: (v) => setD(() => openingVisible = v ?? true)),
                CheckboxListTile(contentPadding: EdgeInsets.zero, dense: true,
                  value: runningVisible, title: const Text('إظهار الرصيد بعد كل عملية'),
                  onChanged: (v) => setD(() => runningVisible = v ?? true)),
                if (from != null && to != null && to!.isBefore(from!))
                  const Text('تاريخ النهاية أسبق من البداية',
                      style: TextStyle(color: Colors.red)),
              ],
            )),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('إلغاء')),
              FilledButton(
                onPressed: from != null && to != null && to!.isBefore(from!)
                    ? null : () => Navigator.pop(dialog, {
                      'from': from, 'to': to, 'ascending': ascending,
                      'opening': openingVisible, 'running': runningVisible,
                    }),
                child: const Text('إنشاء الكشف')),
            ],
          ),
        ),
      ),
    );
    if (result == null || !mounted) return;
    final text = _makeTextStatement(
      from: result['from'] as DateTime?, to: result['to'] as DateTime?,
      ascending: result['ascending'] as bool,
      showOpening: result['opening'] as bool,
      showRunning: result['running'] as bool,
    );
    await _previewTextStatement(text);
  }

  String _makeTextStatement({
    required DateTime? from, required DateTime? to,
    required bool ascending, required bool showOpening, required bool showRunning,
  }) {
    DateTime dateOf(Transaction t) {
      try { return DateTime.parse(t.createdAt); }
      catch (_) { return DateTime.fromMillisecondsSinceEpoch(0); }
    }
    double change(double b, Transaction t) => b + (t.type == 'debt' ? t.amount : -t.amount);
    final start = from == null ? null : DateTime(from.year, from.month, from.day);
    final end = to == null ? null : DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
    final all = _allTx.where((t) => !t.isDeleted).toList();
    var opening = 0.0;
    if (start != null) {
      for (final t in all) { if (dateOf(t).isBefore(start)) opening = change(opening, t); }
    }
    final tx = all.where((t) {
      final d = dateOf(t);
      return (start == null || !d.isBefore(start)) && (end == null || !d.isAfter(end));
    }).toList()..sort((a,b) => dateOf(a).compareTo(dateOf(b)));
    var balance = opening;
    final after = <int,double>{};
    for (final t in tx) { balance = change(balance,t); if (t.id != null) after[t.id!] = balance; }
    final closing = balance;
    final debt = tx.where((t)=>t.type=='debt').fold<double>(0,(s,t)=>s+t.amount);
    final paid = tx.where((t)=>t.type=='payment').fold<double>(0,(s,t)=>s+t.amount);
    final ordered = ascending ? tx : tx.reversed.toList();
    final lines = <String>[
      '╔══════════════════════════════╗','          كشف حساب عميل',
      '          بقالة الماجد','╚══════════════════════════════╝',
      'اسم العميل: ${_customer.name}',
      'الفترة: ${start == null ? 'من البداية' : _statementDate(start)} إلى ${end == null ? 'حتى الآن' : _statementDate(to!)}',
      'الترتيب: ${ascending ? 'تصاعدي - الأقدم أولاً' : 'تنازلي - الأحدث أولاً'}',
      '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━',
    ];
    if (showOpening) lines.add('الرصيد السابق: ${_statementAmount(opening)} ريال (${_balanceLabel(opening)})');
    for (final t in ordered) {
      final ret = t.isReturn;
      lines.add('${_statementDate(dateOf(t))} | ${t.displayLabel} | ${_statementAmount(t.amount)} ${t.currency}');
      if (t.code != null && t.code!.isNotEmpty) lines.add('رقم العملية: ${t.code}');
      if (t.items.trim().isNotEmpty) lines.add('البيان: ${t.items.replaceFirst(RegExp(r'^مرتجع:?\s*'), '')}');
      if (showRunning && t.id != null) {
        final b = after[t.id!] ?? opening;
        lines.add('الرصيد بعد العملية: ${_statementAmount(b)} ريال (${_balanceLabel(b)})');
      }
      lines.add('──────────────────────────────');
    }
    if (ordered.isEmpty) lines.add('لا توجد عمليات خلال الفترة المحددة.');
    lines.addAll([
      'ملخص الفترة:',
      'إجمالي الديون: ${_statementAmount(debt)} ريال',
      'إجمالي السداد والمرتجعات: ${_statementAmount(paid)} ريال',
      'الرصيد الختامي: ${_statementAmount(closing)} ريال (${_balanceLabel(closing)})',
      '━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━','شكراً لتعاملكم معنا 🌹',
    ]);
    return lines.join('\n');
  }

  Future<void> _previewTextStatement(String statement) async {
    await showDialog<void>(
      context: context,
      builder: (dialog) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('معاينة كشف الحساب'),
          content: SizedBox(width: double.maxFinite,
            child: SingleChildScrollView(child: SelectableText(statement,
              textDirection: TextDirection.rtl,
              style: const TextStyle(fontSize: 13, height: 1.5)))),
          actions: [
            TextButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: statement));
                if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تم نسخ كشف الحساب')));
              }, icon: const Icon(Icons.copy), label: const Text('نسخ')),
            TextButton.icon(
              onPressed: () => Share.share(statement, subject: 'كشف حساب ${_customer.name}'),
              icon: const Icon(Icons.share), label: const Text('مشاركة')),
            FilledButton.icon(
              onPressed: () async {
                try { await PdfService.printTextStatement(_customer.name, statement); }
                catch (e) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('تعذرت الطباعة: ${e.toString()}'))); }
              }, icon: const Icon(Icons.print), label: const Text('طباعة')),
          ],
        ),
      ),
    );
  }

  Future<void> _showDateFilter() async {
    final result = await showModalBottomSheet<DateFilter>(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('فلترة بالتاريخ',
                    style:
                        TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              ),
              ListTile(
                leading: const Icon(Icons.all_inclusive),
                title: const Text('الكل'),
                trailing: _dateFilter.type == DateFilterType.all
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.pop(context, DateFilter()),
              ),
              ListTile(
                leading: const Icon(Icons.today),
                title: const Text('اليوم'),
                trailing: _dateFilter.type == DateFilterType.today
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.pop(
                    context, DateFilter(type: DateFilterType.today)),
              ),
              ListTile(
                leading: const Icon(Icons.date_range),
                title: const Text('آخر 7 أيام'),
                trailing: _dateFilter.type == DateFilterType.week
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.pop(
                    context, DateFilter(type: DateFilterType.week)),
              ),
              ListTile(
                leading: const Icon(Icons.calendar_month),
                title: const Text('آخر 30 يوماً'),
                trailing: _dateFilter.type == DateFilterType.month
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () => Navigator.pop(
                    context, DateFilter(type: DateFilterType.month)),
              ),
              ListTile(
                leading: const Icon(Icons.edit_calendar_outlined),
                title: const Text('فترة مخصصة'),
                subtitle: const Text('تحديد تاريخ البداية والنهاية'),
                trailing: _dateFilter.type == DateFilterType.custom
                    ? const Icon(Icons.check, color: Colors.green)
                    : null,
                onTap: () async {
                  final now = DateTime.now();
                  final from = await showDatePicker(
                    context: context,
                    initialDate: _dateFilter.from ?? now,
                    firstDate: DateTime(2000),
                    lastDate: DateTime(2100),
                    helpText: 'اختر تاريخ البداية',
                  );
                  if (from == null || !context.mounted) return;
                  final to = await showDatePicker(
                    context: context,
                    initialDate: _dateFilter.to ?? from,
                    firstDate: from,
                    lastDate: DateTime(2100),
                    helpText: 'اختر تاريخ النهاية',
                  );
                  if (to == null || !context.mounted) return;
                  Navigator.pop(context,
                    DateFilter(type: DateFilterType.custom, from: from, to: to));
                },
              ),
            ],
          ),
        ),
      ),
    );
    if (result != null) {
      setState(() {
        _dateFilter = result;
        _applyFilter();
      });
    }
  }

  Future<void> _addTransaction(String type) async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إضافة العمليات',
    )) return;

    if (type == 'debt' && !_customer.isActive) {
      final allow = SettingsService.getBool(
        AppSettings.allowDebtOnInactive,
        defaultValue: true,
      );

      if (!allow) {
        if (SettingsService.getBool(
          AppSettings.notifyDebtOnInactive,
          defaultValue: true,
        )) {
          await LoggerService.logDebtOnInactiveAccount(
            customerName: _customer.name,
            amount: 0,
            currency: 'YER',
            accountant: await AccountantService.getAccountantName(),
            relatedId: _customer.id?.toString(),
          );
        }
        if (!mounted) return;
        await showDialog(
          context: context,
          builder: (ctx) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              title: const Row(
                children: [
                  Icon(Icons.block, color: Colors.red),
                  SizedBox(width: 8),
                  Text('الدين معطّل'),
                ],
              ),
              content: Text(
                'الحساب "${_customer.name}" موقوف.\n\n'
                '💡 إعداد "السماح بالدين على حساب موقوف" معطّل.\n'
                'فعّله من الإعدادات المتقدمة إن أردت السماح.',
                style: const TextStyle(fontSize: 13),
              ),
              actions: [
                FilledButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('فهمت'),
                ),
              ],
            ),
          ),
        );
        return;
      }

      if (SettingsService.getBool(
        AppSettings.notifyDebtOnInactive,
        defaultValue: true,
      )) {
        await LoggerService.logDebtOnInactiveAccount(
          customerName: _customer.name,
          amount: 0,
          currency: 'YER',
          accountant: await AccountantService.getAccountantName(),
          relatedId: _customer.id?.toString(),
        );
      }

      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.block, color: Colors.red),
                SizedBox(width: 8),
                Text('الحساب موقوف'),
              ],
            ),
            content: Text(
              'الحساب "${_customer.name}" موقوف حالياً.\n\n'
              'هل تريد المتابعة وإضافة العملية؟',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: Colors.orange),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('متابعة'),
              ),
            ],
          ),
        ),
      );
      if (proceed != true) return;
    }

    final accountant = await AccountantService.getAccountantName();

    final amountCtrl = TextEditingController();
    final itemsCtrl = TextEditingController();
    String? returnDirection;
    String? originalTransactionCloudId;
    bool isSaving = false;
    final cashboxesEnabled = await CashboxService.isEnabled();
    final cashboxes = cashboxesEnabled
        ? await CashboxService.getCashboxes(enabledOnly: true)
        : <Map<String, dynamic>>[];
    String? manualCashboxId;
    String? detectedCashboxId;

    if (!mounted) return;

    Widget keepFocusedFieldVisible(Widget child) => Builder(
          builder: (fieldContext) => Focus(
            onFocusChange: (focused) {
              if (!focused) return;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (fieldContext.mounted) {
                  Scrollable.ensureVisible(
                    fieldContext,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    alignment: 0.18,
                  );
                }
              });
            },
            child: child,
          ),
        );

    await showDialog(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, setStateDialog) => AlertDialog(
            scrollable: true,
            title: Row(
              children: [
                Expanded(
                  child: Text(type == 'debt'
                      ? 'دين جديد'
                      : type == 'return'
                          ? 'مرتجع جديد'
                          : 'دفعة سداد'),
                ),
                if (accountant != null && accountant.isNotEmpty)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.teal.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: Colors.teal.withOpacity(0.4)),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.person, size: 12, color: Colors.teal),
                        const SizedBox(width: 4),
                        Text(
                          accountant,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                            color: Colors.teal,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
keepFocusedFieldVisible(                TextField(
                  controller: amountCtrl,
                  keyboardType: TextInputType.number,
                  enabled: !isSaving,
                  decoration: const InputDecoration(labelText: 'المبلغ'),
                )),
                const SizedBox(height: 12),
keepFocusedFieldVisible(                TextField(
                  controller: itemsCtrl,
                  enabled: !isSaving,
                  onChanged: (value) async {
                    detectedCashboxId =
                        await CashboxService.detectCashbox(value, type);
                    setStateDialog(() {});
                  },
                  decoration: InputDecoration(
                    labelText: type == 'payment'
                        ? 'البيان / ملاحظة'
                        : 'الأصناف / البيان',
                    prefixIcon: Icon(type == 'payment'
                        ? Icons.description_outlined
                        : Icons.inventory_2_outlined),
                  ),
                )),
                if (cashboxesEnabled && cashboxes.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Text('الصندوق'),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: cashboxes.map((box) {
                      final id = box['cashbox_id'] as String;
                      final selected =
                          (manualCashboxId ?? detectedCashboxId) == id;
                      return ChoiceChip(
                        label: Text(box['name'] as String),
                        selected: selected,
                        onSelected: isSaving
                            ? null
                            : (_) => setStateDialog(() {
                                  manualCashboxId = id;
                                }),
                        selectedColor:
                            Color(box['color'] as int).withOpacity(0.25),
                      );
                    }).toList(),
                  ),
                ],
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
                            padding: const EdgeInsets.symmetric(vertical: 14),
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
                            padding: const EdgeInsets.symmetric(vertical: 14),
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
                  if (_allTx.any((t) =>
                      !t.isDeleted &&
                      !t.isReturn &&
                      (t.type == 'debt' || t.type == 'payment') &&
                      t.cloudId != null &&
                      t.cloudId!.isNotEmpty)) ...[
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                        value: originalTransactionCloudId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'العملية الأصلية (اختياري)',
                          helperText: 'عند اختيارها يرث المرتجع صندوقها',
                          border: OutlineInputBorder(),
                        ),
                        items: _allTx
                            .where((t) =>
                                !t.isDeleted &&
                                !t.isReturn &&
                                (t.type == 'debt' || t.type == 'payment') &&
                                t.cloudId != null &&
                                t.cloudId!.isNotEmpty)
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
                            : (value) => setStateDialog(
                                  () => originalTransactionCloudId = value,
                                ),
                    ),
                  ],
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: isSaving ? null : () => Navigator.pop(dialogContext),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: isSaving
                    ? null
                    : () async {
                        if (type == 'return' && returnDirection == null) {
                          ScaffoldMessenger.of(ctx).showSnackBar(
                            const SnackBar(content: Text('اختر اتجاه المرتجع: عليه أو له')),
                          );
                          return;
                        }

                        final amt = double.tryParse(amountCtrl.text);
                        if (amt == null || amt <= 0) return;

                        setStateDialog(() => isSaving = true);

                        try {
                          final storedType = type == 'return'
                              ? (returnDirection == 'عليه' ? 'debt' : 'payment')
                              : type;

                          final isDuplicate = await db.transactionExistsRecent(
                            customerId: _customer.id!,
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

                          String? code;
                          try {
                            code = await CodeService.generateCode(type);
                          } catch (_) {
                            code = null;
                          }

                          String extraText;
                          if (type == 'return') {
                            extraText = 'مرتجع ${returnDirection!}'
                                '${itemsCtrl.text.trim().isEmpty ? '' : ': ${itemsCtrl.text.trim()}'}';
                          } else {
                            extraText = itemsCtrl.text.trim();
                          }

                          final createdAt = DateTime.now().toIso8601String();
                          Transaction? originalTransaction;
                          if (type == 'return' &&
                              originalTransactionCloudId != null) {
                            for (final candidate in _allTx) {
                              if (candidate.cloudId ==
                                  originalTransactionCloudId) {
                                originalTransaction = candidate;
                                break;
                              }
                            }
                          }
                          final cashboxId = originalTransaction != null
                              ? (originalTransaction.cashboxId ??
                                  CashboxService.defaultCashboxId)
                              : (manualCashboxId ??
                                  detectedCashboxId ??
                                  await CashboxService.detectCashbox(
                                      extraText, type));
                          final transactionId =
                              await db.insertTransaction(Transaction(
                            customerId: _customer.id!,
                            code: code,
                            accountant: accountant,
                            source: 'customer_screen',
                            amount: amt,
                            type: storedType,
                            items: extraText,
                            cashboxId: cashboxId,
                            originalTransactionCloudId:
                                originalTransaction?.cloudId,
                            createdAt: createdAt,
                          ));
                          if (type == 'payment') {
                            await CashboxService.allocatePayment(
                              paymentTransactionId: transactionId,
                              preferredCashboxId: cashboxId,
                            );
                          }
                          if (type == 'return' && storedType == 'payment') {
                            await CashboxService.recordReturnCredit(
                              transactionId: transactionId,
                              cashboxId: cashboxId,
                            );
                          }

                          final typeLabel = {
                            'debt': 'دين',
                            'payment': 'سداد',
                            'return': 'مرتجع',
                          }[type]!;
                          await LoggerService.logTransactionAdded(
                            typeLabel: typeLabel,
                            customerName: _customer.name,
                            amount: amt,
                            currency: 'YER',
                            code: code,
                            accountant: accountant,
                            source: 'customer_screen',
                          );

                          if (accountant != null && accountant.isNotEmpty) {
                            await db.updateCustomerFields(
                              _customer.id!,
                              {},
                              by: accountant,
                            );
                          }

                          final newBalance =
                              await db.customerBalance(_customer.id!);

                          if (!dialogContext.mounted) return;
                          Navigator.pop(dialogContext);
                          await _load();

                          await NotificationDispatcher.afterTransactionAdded(
                            customerId: _customer.id!,
                            customerName: _customer.name,
                            phone: _customer.phone,
                            type: storedType,
                            amount: amt,
                            newBalance: newBalance,
                            source: 'customer_screen',
                            code: code,
                            items: extraText,
                            accountant: accountant,
                            createdAt: createdAt,
                          );
                        } finally {
                          if (mounted && dialogContext.mounted) {
                            setStateDialog(() => isSaving = false);
                          }
                        }
                      },
                child: isSaving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );
    _load();
  }

  Future<void> _editTransaction(Transaction t) async {
    if (!await PermissionGate.require(
      context,
      'edit_transactions',
      message: 'ليس لديك صلاحية تعديل العمليات',
    )) return;

    if (!SettingsService.getBool(
      AppSettings.allowEditTransactions,
      defaultValue: true,
    )) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('التعديل على العمليات معطّل من الإعدادات'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }

    final editReason = await PermissionGate.requireReason(
      context,
      title: 'سبب تعديل العملية',
    );
    if (editReason == null) return;

    final isDebt = t.type == 'debt';
    final isReturn = t.items.startsWith('مرتجع');
    final cashboxesEnabled = await CashboxService.isEnabled();
    final cashboxes = cashboxesEnabled
        ? await CashboxService.getCashboxes(enabledOnly: true)
        : <Map<String, dynamic>>[];
    String editedCashboxId =
        t.cashboxId ?? CashboxService.defaultCashboxId;
    final amountCtrl = TextEditingController(text: t.amount.toStringAsFixed(0));
    final itemsCtrl = TextEditingController(
        text: isReturn
            ? t.items.replaceFirst(
                RegExp(r'^مرتجع(?:\s+(?:له|عليه))?:?\s*'), '')
            : t.items);

    await showDialog(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Text(isDebt
              ? 'تعديل الدين'
              : isReturn
                  ? 'تعديل المرتجع'
                  : 'تعديل السداد'),
          content: StatefulBuilder(
            builder: (dialogContext, setEditState) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
              if (t.code != null && t.code!.isNotEmpty) ...[
                InkWell(
                  onTap: () => _copyCode(t.code!),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.blue.withOpacity(0.1),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.qr_code, size: 16, color: Colors.blue),
                        const SizedBox(width: 6),
                        Text(
                          'الرمز: ${t.code}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.blue,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.copy, size: 14, color: Colors.blue),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: amountCtrl,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'المبلغ'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: itemsCtrl,
                decoration: InputDecoration(
                  labelText: (isDebt || isReturn)
                      ? 'الأصناف / البيان'
                      : 'البيان / ملاحظة',
                  prefixIcon: Icon((isDebt || isReturn)
                      ? Icons.inventory_2_outlined
                      : Icons.description_outlined),
                ),
              ),
              if (cashboxesEnabled && cashboxes.isNotEmpty) ...[
                const SizedBox(height: 10),
                const Align(
                  alignment: Alignment.centerRight,
                  child: Text('الصندوق'),
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: cashboxes.map((box) {
                    final id = box['cashbox_id'] as String;
                    return ChoiceChip(
                      label: Text(box['name'] as String),
                      selected: editedCashboxId == id,
                      onSelected: (_) => setEditState(() {
                        editedCashboxId = id;
                      }),
                      selectedColor:
                          Color(box['color'] as int).withOpacity(0.25),
                    );
                  }).toList(),
                ),
              ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () async {
                final amt = double.tryParse(amountCtrl.text);
                if (amt == null || amt <= 0) return;

                final returnPrefix = t.isActualReturn
                    ? (t.type == 'debt' ? 'مرتجع عليه' : 'مرتجع له')
                    : 'مرتجع';
                final newItems = isReturn
                    ? '$returnPrefix: ${itemsCtrl.text.trim()}'
                    : itemsCtrl.text.trim();

                final accountant = await AccountantService.getAccountantName();

                final changedFields = <String>[];
                if (amt != t.amount) changedFields.add('amount');
                if (newItems != t.items) changedFields.add('items');
                if (editedCashboxId != (t.cashboxId ?? CashboxService.defaultCashboxId)) {
                  changedFields.add('cashbox_id');
                }

                final updatedTx = t.copyWith(
                  amount: amt,
                  items: newItems,
                  cashboxId: editedCashboxId,
                  updatedBy: accountant,
                  updatedAt: DateTime.now().toIso8601String(),
                  lastModifiedBy: accountant,
                  lastModifiedFrom: 'customer_screen',
                );

                await db.updateTransaction(updatedTx, by: accountant);
                if (await CashboxService.isEnabled() && t.type == 'payment') {
                  final cashboxId = editedCashboxId;
                  if (newItems.trim().startsWith('مرتجع')) {
                    await CashboxService.reallocateReturnCredit(
                      transactionId: t.id!,
                      cashboxId: cashboxId,
                    );
                  } else {
                    await CashboxService.reallocatePayment(
                      transactionId: t.id!,
                      preferredCashboxId: cashboxId,
                    );
                  }
                }

                if (changedFields.isNotEmpty &&
                    SettingsService.getBool(
                      AppSettings.logTransactionEdits,
                      defaultValue: true,
                    )) {
                  final fieldNames = changedFields.map((f) {
                    if (f == 'amount') return 'المبلغ';
                    if (f == 'items') return 'الأصناف';
                    return f;
                  }).join('، ');

                  final oldVal = changedFields.contains('amount')
                      ? t.amount.toStringAsFixed(0)
                      : t.items;
                  final newVal = changedFields.contains('amount')
                      ? amt.toStringAsFixed(0)
                      : newItems;

                  final reasonLine = (editReason.isNotEmpty)
                      ? '\nسبب التعديل: $editReason'
                      : '';

                  await LoggerService.log(
                    action: '✏️ تعديل عملية',
                    description: 'تم تعديل $fieldNames\n'
                        'من: $oldVal\n'
                        'إلى: $newVal\n'
                        'بواسطة: ${accountant ?? "غير معروف"}$reasonLine',
                    level: LogLevel.warning,
                    category: LogCategory.transaction,
                    accountant: accountant,
                    relatedId: t.id?.toString(),
                    needsAck: false,
                    metadata: {
                      'fields': changedFields,
                      'old_amount': t.amount,
                      'new_amount': amt,
                      'old_items': t.items,
                      'new_items': newItems,
                      if (editReason.isNotEmpty) 'edit_reason': editReason,
                    },
                  );
                }

                if (mounted) Navigator.pop(context);
              },
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    _load();
  }

  Future<void> _deleteTransaction(Transaction t) async {
    if (!await PermissionGate.require(
      context,
      'delete_transactions',
      message: 'ليس لديك صلاحية حذف العمليات',
    )) return;

    if (SettingsService.getBool(
      AppSettings.blockTransactionDeletion,
      defaultValue: false,
    )) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('منع حذف العمليات مفعّل؛ لا يمكن نقل العملية إلى سلة المحذوفات أو حذفها نهائياً.'),
          backgroundColor: Colors.red,
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }

    if (SettingsService.getBool(
      AppSettings.requirePasswordForDelete,
      defaultValue: false,
    )) {
      if (!await PermissionGate.requirePassword(
        context,
        title: 'تأكيد حذف العملية',
        message: 'سيتم طلب كلمة المرور قبل حذف العملية.',
      )) return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber, color: Colors.orange),
              SizedBox(width: 8),
              Text('تأكيد الحذف'),
            ],
          ),
          content: Text(
            'سيتم نقل هذه العملية إلى سلة المحذوفات:\n\n'
            '${t.code != null ? 'الرمز: ${t.code}\n' : ''}'
            '${t.accountant != null ? 'المحاسب: ${t.accountant}\n' : ''}'
            'النوع: ${t.displayLabel}\n'
            'المبلغ: ${t.amount.toStringAsFixed(0)} ${t.currency}\n'
            '${t.items.isNotEmpty ? 'الأصناف: ${t.items}\n' : ''}'
            'التاريخ: ${_formatDateTime(t.createdAt)}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      final accountant = await AccountantService.getAccountantName();

      final useSoft = SettingsService.getBool(
        AppSettings.softDeleteEnabled,
        defaultValue: true,
      );

      if (useSoft) {
        await db.softDeleteTransaction(t.id!, by: accountant);
      } else {
        await db.hardDeleteTransaction(t.id!);
      }

      await LoggerService.logTransactionDeleted(
        customerName: _customer.name,
        amount: t.amount,
        code: t.code,
        items: t.items,
        currency: t.currency,
        type: t.type,
        isHard: !useSoft,
        accountant: accountant,
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(useSoft
                ? 'تم نقل العملية إلى سلة المحذوفات'
                : 'تم حذف العملية نهائياً'),
            backgroundColor: Colors.red,
          ),
        );
      }
      _load();
    }
  }

  /// يحسب الرصيد التاريخي من جميع عمليات العميل النشطة.
  /// نوع العملية المحفوظ هو الذي يحدد الإشارة؛ نص البيان لا يغيّرها.
  ({double previous, double after})? _transactionBalances(Transaction target) {
    final ordered = List<Transaction>.from(_allTx);
    ordered.sort((a, b) {
      final dateCompare = DateTime.parse(a.createdAt)
          .compareTo(DateTime.parse(b.createdAt));
      if (dateCompare != 0) return dateCompare;
      return (a.id ?? 0).compareTo(b.id ?? 0);
    });

    var balance = 0.0;
    for (final tx in ordered) {
      final isTarget = target.id != null
          ? tx.id == target.id
          : identical(tx, target);
      if (isTarget) {
        final previous = balance;
        final change = tx.isDebt ? tx.amount : -tx.amount;
        return (previous: previous, after: previous + change);
      }
      balance += tx.isDebt ? tx.amount : -tx.amount;
    }
    return null;
  }

  void _showTransactionMenu(Transaction t) {
    final balances = _transactionBalances(t);
    final canEdit = PermissionCache.has('edit_transactions');
    final canDelete = PermissionCache.has('delete_transactions');
    final canExport = PermissionCache.has('export_data');
    final isSettlement = t.source == 'cashbox_settlement';
    final isTransfer = t.source == 'account_transfer';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      if (t.code != null && t.code!.isNotEmpty) ...[
                        InkWell(
                          onTap: () => _copyCode(t.code!),
                          borderRadius: BorderRadius.circular(20),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: Colors.blue.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.qr_code,
                                    size: 14, color: Colors.blue),
                                const SizedBox(width: 6),
                                Text(
                                  t.code!,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: Colors.blue,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                const Icon(Icons.copy,
                                    size: 12, color: Colors.blue),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (t.accountant != null && t.accountant!.isNotEmpty) ...[
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.teal.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.person,
                                  size: 14, color: Colors.teal),
                              const SizedBox(width: 6),
                              Text(
                                t.accountant!,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.teal,
                                  fontSize: 13,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                      if (t.source != null && t.source!.isNotEmpty) ...[
                        Builder(builder: (_) {
                          final info = Transaction.sourceInfo(t.source);
                          final c = Color(info.color);
                          return Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 12, vertical: 6),
                            decoration: BoxDecoration(
                              color: c.withOpacity(0.15),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  info.emoji,
                                  style: const TextStyle(fontSize: 14),
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  info.label,
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: c,
                                    fontSize: 13,
                                  ),
                                ),
                              ],
                            ),
                          );
                        }),
                        const SizedBox(height: 8),
                      ],
                      if (t.wasModified &&
                          SettingsService.getBool(
                            AppSettings.showTrackingInfo,
                            defaultValue: true,
                          ))
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 6),
                          decoration: BoxDecoration(
                            color: Colors.orange.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(Icons.edit,
                                  size: 14, color: Colors.orange),
                              const SizedBox(width: 6),
                              Text(
                                'عُدّلت بواسطة: ${t.lastModifiedBy ?? t.updatedBy ?? "غير معروف"}',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: Colors.orange,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        '${t.amount.toStringAsFixed(0)} ${t.currency}',
                        style: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _formatDateTime(t.createdAt),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.grey,
                        ),
                      ),
                      if (balances != null) ...[
                        const SizedBox(height: 14),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme.surfaceContainerHighest
                                .withOpacity(0.45),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('الرصيد السابق'),
                                  Text(
                                    '${balances.previous.toStringAsFixed(0)} ${t.currency}',
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('الرصيد الإجمالي بعد العملية'),
                                  Text(
                                    '${balances.after.toStringAsFixed(0)} ${t.currency}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: balances.after > 0
                                          ? Colors.red
                                          : balances.after < 0
                                              ? Colors.green
                                              : null,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const Divider(height: 1),

                if (!isSettlement && canExport)
                  ListTile(
                    leading: const Icon(Icons.message, color: Colors.green),
                    title: const Text('إرسال عبر واتساب'),
                    onTap: () async {
                      Navigator.pop(context);
                      if (_customer.phone == null ||
                          _customer.phone!.isEmpty) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('لا يوجد رقم هاتف لهذا العميل'),
                            backgroundColor: Colors.orange,
                          ),
                        );
                        return;
                      }
                      try {
                        await WhatsAppService.sendTransactionNotification(
                          phone: _customer.phone,
                          customerName: _customer.name,
                          type: t.type,
                          amount: t.amount,
                          newBalance: balances?.after ?? _balance,
                          code: t.code,
                          items: t.items,
                          accountant: t.accountant,
                          createdAt: t.createdAt,
                        );
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('خطأ: $e')),
                          );
                        }
                      }
                    },
                  ),

                if (!isSettlement && canExport)
                  ListTile(
                    leading: const Icon(Icons.share, color: Colors.blue),
                    title: const Text('مشاركة'),
                    onTap: () async {
                      Navigator.pop(context);
                      final typeLabel = t.type == 'debt'
                          ? 'دين'
                          : t.items.startsWith('مرتجع')
                              ? 'مرتجع'
                              : 'سداد';
                      final text = '''
السلام عليكم ${_customer.name}،
تم تسجيل العملية التالية:

${t.code != null ? 'الرمز: ${t.code}\n' : ''}النوع: $typeLabel
المبلغ: ${t.amount.toStringAsFixed(0)} ${t.currency}
${t.items.isNotEmpty ? 'الأصناف: ${t.items}\n' : ''}التاريخ: ${_formatDateTime(t.createdAt)}

الرصيد المتبقي: ${_balance.toStringAsFixed(0)} ريال

شكراً لتعاملكم معنا
''';
                      await Share.share(text);
                    },
                  ),

                if (!isSettlement && canExport)
                  ListTile(
                    leading: const Icon(Icons.print, color: Colors.orange),
                    title: const Text('طباعة / حفظ PDF للعملية'),
                    onTap: () async {
                      Navigator.pop(context);
                      try {
                        final file = await PdfService.generateStatement(
                          _customer,
                          fromDate: DateTime.parse(t.createdAt),
                          toDate: DateTime.parse(t.createdAt),
                        );
                        await PdfService.share(file, _customer.name);
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('فشل: $e')),
                          );
                        }
                      }
                    },
                  ),

                if (canEdit || canDelete) const Divider(height: 1),

                if (isTransfer && canDelete)
                  ListTile(
                    leading: const Icon(Icons.cancel_outlined, color: Colors.red),
                    title: const Text('إلغاء التحويل كاملاً', style: TextStyle(color: Colors.red)),
                    onTap: () {
                      Navigator.pop(context);
                      _cancelAccountTransfer(t);
                    },
                  ),

                if (isSettlement && canDelete)
                  ListTile(
                    leading: const Icon(Icons.cancel_outlined, color: Colors.red),
                    title: const Text('إلغاء التسوية كاملة',
                        style: TextStyle(color: Colors.red)),
                    onTap: () {
                      Navigator.pop(context);
                      _cancelCashboxSettlement(t);
                    },
                  ),

                if (!isSettlement && !isTransfer && canEdit)
                  ListTile(
                    leading: const Icon(Icons.edit),
                    title: const Text('تعديل'),
                    onTap: () {
                      Navigator.pop(context);
                      _editTransaction(t);
                    },
                  ),

                if (!isSettlement && !isTransfer && canDelete)
                  ListTile(
                    leading: const Icon(Icons.delete, color: Colors.red),
                    title: const Text('حذف',
                        style: TextStyle(color: Colors.red)),
                    onTap: () {
                      Navigator.pop(context);
                      _deleteTransaction(t);
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _exportStatement() async {
    if (!await PermissionGate.require(
      context,
      'export_data',
      message: 'ليس لديك صلاحية تصدير البيانات',
    )) return;

    final f = await ExportService.exportCustomerStatement(_customer.id!);
    await ExportService.shareFile(f, text: 'كشف حساب ${_customer.name}');
  }

  Future<void> _exportPdf() async {
    if (!await PermissionGate.require(
      context,
      'export_data',
      message: 'ليس لديك صلاحية تصدير البيانات',
    )) return;

    DateTime? fromDate;
    DateTime? toDate;
    String selectedFont = 'Tajawal';

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setStateDialog) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('فلترة كشف الحساب'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('اختر الفترة (اتركها فارغة للكل)',
                      style: TextStyle(fontSize: 13, color: Colors.grey)),
                  const SizedBox(height: 16),
                  ListTile(
                    leading: const Icon(Icons.calendar_today),
                    title: Text(
                      fromDate == null
                          ? 'من تاريخ: الكل'
                          : 'من: ${fromDate!.year}/${fromDate!.month}/${fromDate!.day}',
                    ),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: fromDate ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) {
                        setStateDialog(() => fromDate = picked);
                      }
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.event),
                    title: Text(
                      toDate == null
                          ? 'إلى تاريخ: الكل'
                          : 'إلى: ${toDate!.year}/${toDate!.month}/${toDate!.day}',
                    ),
                    onTap: () async {
                      final picked = await showDatePicker(
                        context: context,
                        initialDate: toDate ?? DateTime.now(),
                        firstDate: DateTime(2020),
                        lastDate: DateTime(2100),
                      );
                      if (picked != null) {
                        setStateDialog(() => toDate = picked);
                      }
                    },
                  ),
                  if (fromDate != null || toDate != null)
                    TextButton.icon(
                      icon: const Icon(Icons.clear, size: 16),
                      label: const Text('مسح الفلتر'),
                      onPressed: () {
                        setStateDialog(() {
                          fromDate = null;
                          toDate = null;
                        });
                      },
                    ),
                  const Divider(height: 24),
                  const Text('نوع الخط:',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'Tajawal',
                        label: Text('Tajawal'),
                        icon: Icon(Icons.text_fields),
                      ),
                      ButtonSegment(
                        value: 'Cairo',
                        label: Text('Cairo'),
                        icon: Icon(Icons.text_format),
                      ),
                    ],
                    selected: {selectedFont},
                    onSelectionChanged: (v) {
                      setStateDialog(() => selectedFont = v.first);
                    },
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, {
                  'from': fromDate,
                  'to': toDate,
                  'font': selectedFont,
                }),
                child: const Text('توليد PDF'),
              ),
            ],
          ),
        ),
      ),
    );

    if (result == null) return;

    try {
      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );

      final file = await PdfService.generateStatement(
        _customer,
        fromDate: result['from'],
        toDate: result['to'],
        fontName: result['font'] ?? 'Tajawal',
      );

      if (!mounted) return;
      Navigator.pop(context);

      await PdfService.share(file, _customer.name);
    } catch (e) {
      if (!mounted) return;
      Navigator.pop(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('فشل إنشاء PDF: $e'),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  // لون مبلغ الرصيد يعكس اتجاه الحساب فقط، ولا يتأثر بسقف الدين.
  Color _getBalanceColor(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    if (_balance > 0) {
      return isDark ? Colors.red.shade300 : Colors.red.shade700;
    }
    if (_balance < 0) {
      return isDark ? Colors.green.shade300 : Colors.green.shade700;
    }
    return theme.colorScheme.onSurfaceVariant;
  }

  // تبقى ألوان سقف الدين مرتبطة بنسبة الاستخدام كما كانت سابقاً.
  Color _getLimitColor(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    if (_customer.maxBalance == null || _customer.maxBalance! <= 0) {
      return _balance > 0
          ? (isDark ? Colors.red.shade300 : Colors.red.shade700)
          : (isDark ? Colors.green.shade300 : Colors.green.shade700);
    }
    if (_balance <= 0) {
      return isDark ? Colors.green.shade300 : Colors.green.shade700;
    }
    final ratio = _customer.balanceRatio(_balance);
    if (ratio < 0.70) {
      return isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    }
    return isDark ? Colors.red.shade300 : Colors.red.shade700;
  }

  Color _getHeaderBgColor(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;

    if (_customer.maxBalance == null || _customer.maxBalance! <= 0) {
      if (_balance > 0) {
        return isDark
            ? Colors.red.shade900.withOpacity(0.3)
            : Colors.red.shade50;
      }
      return isDark
          ? Colors.green.shade900.withOpacity(0.3)
          : Colors.green.shade50;
    }

    if (_balance <= 0) {
      return isDark
          ? Colors.green.shade900.withOpacity(0.3)
          : Colors.green.shade50;
    }
    final ratio = _customer.balanceRatio(_balance);
    if (ratio < 0.70) {
      return isDark
          ? Colors.amber.shade900.withOpacity(0.3)
          : Colors.amber.shade50;
    }
    return isDark ? Colors.red.shade900.withOpacity(0.3) : Colors.red.shade50;
  }

  Widget _buildHeader(ThemeData theme) {
    final design = SettingsService.getString(
      AppSettings.customerScreenDesign,
      defaultValue: 'original',
    );
    if (design == 'original') return _buildOriginalHeader(theme);
    return _buildDesignedHeader(theme);
  }

  Widget _buildOriginalHeader(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final catColor = Color(CustomerCategory.color(_customer.category));
    final overLimit = _customer.isOverLimit(_balance);
    final balanceColor = _getBalanceColor(theme);
    final limitColor = _getLimitColor(theme);
    final headerBg = _getHeaderBgColor(theme);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: headerBg),
      child: Column(
        children: [
          Row(
            children: [
              Stack(
                children: [
                  Container(
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: theme.colorScheme.primary.withOpacity(0.2),
                      border: Border.all(
                        color: !_customer.isActive
                            ? Colors.grey
                            : (overLimit ? Colors.red : catColor),
                        width: 3,
                      ),
                      image: _customer.photoPath != null &&
                              File(_customer.photoPath!).existsSync()
                          ? DecorationImage(
                              image: FileImage(File(_customer.photoPath!)),
                              fit: BoxFit.cover,
                            )
                          : null,
                    ),
                    child: _customer.photoPath == null ||
                            !File(_customer.photoPath!).existsSync()
                        ? Center(
                            child: Text(
                              _customer.name.characters.first,
                              style: TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          )
                        : null,
                  ),
                  if (!_customer.isActive)
                    Positioned(
                      bottom: 0,
                      right: 0,
                      child: Container(
                        padding: const EdgeInsets.all(4),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade700,
                          shape: BoxShape.circle,
                          border: Border.all(
                              color: theme.colorScheme.surface, width: 2),
                        ),
                        child: const Icon(
                          Icons.block,
                          size: 14,
                          color: Colors.white,
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _customer.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.bold,
                              color: !_customer.isActive ? Colors.grey : null,
                            ),
                          ),
                        ),
                        if (overLimit && _customer.isActive)
                          Container(
                            padding: const EdgeInsets.all(4),
                            decoration: BoxDecoration(
                              color: Colors.red.withOpacity(0.15),
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.warning_amber,
                              color: Colors.red,
                              size: 20,
                            ),
                          ),
                        if (!_customer.isActive)
                          Container(
                            margin: const EdgeInsets.only(right: 4),
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: Colors.grey.shade700,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.block,
                                    size: 12, color: Colors.white),
                                SizedBox(width: 3),
                                Text(
                                  'موقوف',
                                  style: TextStyle(
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: catColor.withOpacity(0.2),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: catColor),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.star, size: 14, color: catColor),
                              const SizedBox(width: 4),
                              Text(
                                CustomerCategory.label(_customer.category),
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                  color: catColor,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary.withOpacity(0.15),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _accountTypeLabel(_customer.accountType),
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (_customer.phone != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(Icons.phone,
                              size: 14,
                              color: theme.colorScheme.onSurfaceVariant),
                          const SizedBox(width: 4),
                          Text(
                            _customer.phone!,
                            style: TextStyle(
                              fontSize: 12,
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 104,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const Text(
                      'الرصيد المتبقي',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 10, color: Colors.grey),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${_balance.toStringAsFixed(0)} ريال',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        color: balanceColor,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_cashboxBalances.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: _cashboxBalances.map((box) {
                        final value = (box['balance'] as num).toDouble();
                        final boxColor = value > 0
                            ? (isDark ? Colors.red.shade300 : Colors.red.shade700)
                            : value < 0
                                ? (isDark ? Colors.green.shade300 : Colors.green.shade700)
                                : theme.colorScheme.onSurfaceVariant;
                        return Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 3),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: boxColor.withOpacity(0.12),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: boxColor.withOpacity(0.4)),
                            ),
                            child: Text(
                              '${box['name']}: ${value < 0 ? '-' : ''}${value.abs().toStringAsFixed(0)}',
                              style: TextStyle(fontSize: 11, color: boxColor, fontWeight: FontWeight.w600),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ),
                if (_cashboxBalances.length > 1) ...[
                  const SizedBox(width: 6),
                  _buildSettlementButton(theme),
                ],
              ],
            ),
          ],
          if (_customer.maxBalance != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: limitColor.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: limitColor.withOpacity(0.5),
                  width: 0.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    overLimit ? Icons.warning_amber : Icons.shield_outlined,
                    size: 14,
                    color: limitColor,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'الحد الأقصى: ${_customer.maxBalance!.toStringAsFixed(0)} ريال',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: limitColor,
                    ),
                  ),
                  if (_balance > 0) ...[
                    const SizedBox(width: 6),
                    Text(
                      '(${(_customer.balanceRatio(_balance) * 100).toStringAsFixed(0)}%)',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: limitColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (_balance > 0) ...[
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 40),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: _customer.balanceRatio(_balance).clamp(0.0, 1.0),
                    minHeight: 6,
                    backgroundColor: Colors.grey.withOpacity(0.3),
                    valueColor: AlwaysStoppedAnimation<Color>(limitColor),
                  ),
                ),
              ),
            ],
          ],
          if (_customer.note != null && _customer.note!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  const Icon(Icons.note, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _customer.note!,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }


  Widget _buildDesignedHeader(ThemeData theme) {
    final isDark = theme.brightness == Brightness.dark;
    final categoryColor = Color(CustomerCategory.color(_customer.category));
    final balanceColor = _getBalanceColor(theme);
    final limitColor = _getLimitColor(theme);
    final design = SettingsService.getString(
      AppSettings.customerScreenDesign,
      defaultValue: 'classic',
    );
    final isCompact = design == 'compact';
    final isClassic = design == 'classic';
    final isModern = design == 'modern';
    final spacing = isCompact ? 3.0 : isClassic ? 8.0 : 6.0;
    final cardColor = isClassic
        ? theme.cardColor
        : isCompact
            ? theme.colorScheme.surface
            : theme.colorScheme.surfaceContainerHighest
                .withOpacity(isDark ? 0.38 : 0.62);

    Color directionColor(double value, Color neutral) =>
        value > 0 ? Colors.red.shade400 : value < 0 ? Colors.green.shade400 : neutral;

    Widget tag(String label, Color color, {bool filled = false}) => Container(
          padding: EdgeInsets.symmetric(
            horizontal: isCompact ? 7 : 8,
            vertical: isCompact ? 3 : 4,
          ),
          decoration: BoxDecoration(
            color: color.withOpacity(filled ? 0.18 : 0.10),
            borderRadius: BorderRadius.circular(isClassic ? 6 : 10),
            border: Border.all(color: color.withOpacity(0.32)),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: isCompact ? 10 : 11,
              height: 1.1,
              fontWeight: FontWeight.w700,
              color: color,
            ),
          ),
        );

    return Padding(
      padding: EdgeInsets.fromLTRB(10, isCompact ? 3 : 5, 10, 4),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: isCompact ? 7 : 10,
          vertical: isCompact ? 5 : isClassic ? 10 : 8,
        ),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(
            isClassic ? 3 : isCompact ? 8 : 18,
          ),
          border: Border.all(
            color: isClassic
                ? theme.dividerColor
                : theme.dividerColor.withOpacity(isModern ? 0.28 : 0.55),
            width: isClassic ? 1.2 : 0.8,
          ),
          boxShadow: isModern
              ? [
                  BoxShadow(
                    color: theme.shadowColor.withOpacity(isDark ? 0.12 : 0.07),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                ]
              : const [],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: isCompact ? 19 : 21,
                  backgroundColor: categoryColor.withOpacity(0.16),
                  backgroundImage: _customer.photoPath != null &&
                          File(_customer.photoPath!).existsSync()
                      ? FileImage(File(_customer.photoPath!))
                      : null,
                  child: _customer.photoPath == null ||
                          !File(_customer.photoPath!).existsSync()
                      ? Text(
                          _customer.name.isEmpty ? '؟' : _customer.name.characters.first,
                          style: TextStyle(
                            fontSize: isCompact ? 17 : 19,
                            fontWeight: FontWeight.bold,
                            color: categoryColor,
                          ),
                        )
                      : null,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _customer.name,
                        softWrap: true,
                        style: TextStyle(
                          fontSize: isCompact ? 15 : 16,
                          height: 1.12,
                          fontWeight: FontWeight.bold,
                          color: !_customer.isActive
                              ? theme.disabledColor
                              : theme.colorScheme.onSurface,
                        ),
                      ),
                      SizedBox(height: spacing),
                      Wrap(
                        spacing: 5,
                        runSpacing: 3,
                        children: [
                          // ترتيب البيانات: نوع الحساب ثم التصنيف.
                          tag(_accountTypeLabel(_customer.accountType),
                              theme.colorScheme.primary),
                          tag(CustomerCategory.label(_customer.category),
                              categoryColor),
                          if (!_customer.isActive) tag('موقوف', Colors.grey),
                        ],
                      ),
                      if (_customer.phone != null &&
                          _customer.phone!.trim().isNotEmpty) ...[
                        SizedBox(height: spacing),
                        Text(
                          _customer.phone!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  // إزاحة الرصيد للأسفل قليلاً مقارنة بمحاذاة أعلى الاسم.
                  padding: const EdgeInsets.only(top: 7),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'الرصيد الحالي',
                        style: TextStyle(
                          fontSize: 10,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${_balance.abs().toStringAsFixed(0)} ريال',
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: isCompact ? 17 : 19,
                          fontWeight: FontWeight.bold,
                          color: balanceColor,
                        ),
                      ),
                      Text(
                        _balance > 0 ? 'عليه' : _balance < 0 ? 'له' : 'متوازن',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.bold,
                          color: balanceColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (_customer.maxBalance != null && _customer.maxBalance! > 0) ...[
              SizedBox(height: isCompact ? 5 : 7),
              Row(
                children: [
                  Icon(Icons.shield_outlined, size: 13, color: limitColor),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      'الحد الأقصى: ${_customer.maxBalance!.toStringAsFixed(0)} ريال',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: limitColor,
                      ),
                    ),
                  ),
                  Text(
                    '${(_customer.balanceRatio(_balance) * 100).toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                      color: limitColor,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(5),
                child: LinearProgressIndicator(
                  value: _customer.balanceRatio(_balance).clamp(0.0, 1.0),
                  minHeight: 4,
                  backgroundColor: theme.dividerColor,
                  valueColor: AlwaysStoppedAnimation<Color>(limitColor),
                ),
              ),
            ],
            if (_cashboxBalances.isNotEmpty) ...[
              SizedBox(height: isCompact ? 5 : 7),
              Row(
                children: [
                  Icon(Icons.account_balance_wallet_outlined,
                      size: 14, color: theme.colorScheme.primary),
                  const SizedBox(width: 5),
                  Text(
                    'أرصدة الصناديق',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${_cashboxBalances.length} صناديق',
                    style: TextStyle(
                      fontSize: 9,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: _cashboxBalances.map((box) {
                          final value = (box['balance'] as num).toDouble();
                          final configuredColor = Color(box['color'] as int);
                          final boxColor = directionColor(value, configuredColor);
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2),
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: isCompact ? 7 : 8,
                                vertical: isCompact ? 4 : 5,
                              ),
                              decoration: BoxDecoration(
                                color: boxColor.withOpacity(0.10),
                                borderRadius: BorderRadius.circular(isClassic ? 5 : 9),
                                border: Border.all(color: boxColor.withOpacity(0.35)),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(box['name']?.toString() ?? 'الصندوق',
                                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.w700, color: boxColor)),
                                  const SizedBox(width: 5),
                                  Text('${value < 0 ? '-' : ''}${value.abs().toStringAsFixed(0)} ريال',
                                      style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: boxColor)),
                                ],
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                  ),
                  if (_cashboxBalances.length > 1) ...[
                    const SizedBox(width: 6),
                    _buildSettlementButton(theme),
                  ],
                ],
              ),
            ],
            if (_customer.note != null && _customer.note!.trim().isNotEmpty) ...[
              SizedBox(height: spacing),
              Text(
                _customer.note!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  String _accountTypeLabel(String t) {
    return {
      'customer': 'عميل',
      'supplier': 'مورد',
      'other': 'أخرى',
    }[t] ?? 'عميل';
  }

  Future<void> _toggleCustomerActive() async {
    if (!await PermissionGate.require(
      context,
      'toggle_customer_active',
      message: 'ليس لديك صلاحية إيقاف/تفعيل الحسابات',
    )) return;

    final willStop = _customer.isActive;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: Row(
            children: [
              Icon(
                willStop ? Icons.block : Icons.check_circle,
                color: willStop ? Colors.orange : Colors.green,
              ),
              const SizedBox(width: 8),
              Text(willStop ? 'إيقاف الحساب' : 'تفعيل الحساب'),
            ],
          ),
          content: Text(
            willStop
                ? 'سيتم إيقاف الحساب "${_customer.name}".\n\n'
                    '• لن يُظهر في القوائم العادية.\n'
                    '• يمكنك إضافته في العمليات مع تنبيه.\n'
                    '• البيانات محفوظة بالكامل.'
                : 'سيتم تفعيل الحساب "${_customer.name}" مرة أخرى.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: willStop ? Colors.orange : Colors.green,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(willStop ? 'إيقاف' : 'تفعيل'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    final accountant = await AccountantService.getAccountantName();

    await db.setCustomerActive(_customer.id!, !_customer.isActive,
        by: accountant);

    await LoggerService.logCustomerStatusChanged(
      name: _customer.name,
      isActive: !_customer.isActive,
      accountant: accountant,
    );

    await _load();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(willStop
            ? 'تم إيقاف الحساب "${_customer.name}"'
            : 'تم تفعيل الحساب "${_customer.name}"'),
        backgroundColor: willStop ? Colors.orange : Colors.green,
      ),
    );
  }

  Widget _buildTransactionCard(Transaction t, ThemeData theme, bool isDark) {
    final design = SettingsService.getString(
      AppSettings.customerScreenDesign,
      defaultValue: 'original',
    );
    if (design == 'original') return _buildOriginalTransactionCard(t, theme, isDark);
    return _buildDesignedTransactionCard(t, theme, isDark);
  }

  Widget _buildOriginalTransactionCard(
      Transaction t, ThemeData theme, bool isDark) {
    final isDebt = t.type == 'debt';
    final isReturn = t.items.startsWith('مرتجع');

    Color typeColor;
    IconData typeIcon;
    if (isReturn) {
      typeColor = Colors.orange;
      typeIcon = Icons.keyboard_return;
    } else if (isDebt) {
      typeColor = theme.colorScheme.error;
      typeIcon = Icons.arrow_upward;
    } else {
      typeColor = theme.colorScheme.primary;
      typeIcon = Icons.arrow_downward;
    }

    final sourceInfo = Transaction.sourceInfo(t.source);
    final sourceColor = Color(sourceInfo.color);

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: InkWell(
        onTap: () => _showTransactionMenu(t),
        onLongPress: () => _showTransactionMenu(t),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    _formatDateTime(t.createdAt),
                    style: TextStyle(
                      fontSize: 10,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const Spacer(),
                  if (t.source != null && t.source!.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 2),
                      margin: const EdgeInsets.only(left: 4),
                      decoration: BoxDecoration(
                        color: sourceColor.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: sourceColor.withOpacity(0.4),
                          width: 0.5,
                        ),
                      ),
                      child: Text(
                        sourceInfo.emoji,
                        style: const TextStyle(fontSize: 11),
                      ),
                    ),
                  if (t.accountant != null && t.accountant!.isNotEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      margin: const EdgeInsets.only(left: 4),
                      decoration: BoxDecoration(
                        color: Colors.teal.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.teal.withOpacity(0.4),
                          width: 0.5,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.person,
                              size: 10, color: Colors.teal),
                          const SizedBox(width: 3),
                          Text(
                            t.accountant!,
                            style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: Colors.teal,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (t.wasModified &&
                      SettingsService.getBool(
                        AppSettings.showTrackingInfo,
                        defaultValue: true,
                      ))
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      margin: const EdgeInsets.only(left: 4),
                      decoration: BoxDecoration(
                        color: Colors.orange.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: Colors.orange.withOpacity(0.4),
                          width: 0.5,
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.edit, size: 9, color: Colors.orange),
                          SizedBox(width: 2),
                          Text(
                            'مُعدّلة',
                            style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                              color: Colors.orange,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (t.code != null && t.code!.isNotEmpty)
                    InkWell(
                      onTap: () => _copyCode(t.code!),
                      borderRadius: BorderRadius.circular(6),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.blue.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: Colors.blue.withOpacity(0.4),
                            width: 0.5,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              t.code!,
                              style: const TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: Colors.blue,
                              ),
                            ),
                            const SizedBox(width: 3),
                            Icon(
                              Icons.copy,
                              size: 9,
                              color: Colors.blue.withOpacity(0.7),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: typeColor.withOpacity(0.15),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(typeIcon, color: typeColor, size: 18),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      t.displayLabel,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ),
                  Text(
                    '${t.amount.toStringAsFixed(0)} ${t.currency}',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                      color: typeColor,
                    ),
                  ),
                ],
              ),
              if (t.items.isNotEmpty) ...[
                const SizedBox(height: 6),
                Padding(
                  padding: const EdgeInsets.only(right: 34),
                  child: Row(
                    children: [
                      Icon(
                        Icons.inventory_2_outlined,
                        size: 12,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          t.items.replaceFirst(
                              RegExp(r'^مرتجع:?\s*'), ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }


  Widget _buildDesignedTransactionCard(Transaction t, ThemeData theme, bool isDark) {
    final isDebt = t.type == 'debt';
    final isReturn = t.isReturn;
    final typeColor = isReturn
        ? Colors.orange
        : isDebt
            ? theme.colorScheme.error
            : Colors.green;
    final typeIcon = isReturn
        ? Icons.keyboard_return_rounded
        : isDebt
            ? Icons.arrow_upward_rounded
            : Icons.arrow_downward_rounded;
    final typeLabel = t.displayLabel;
    final sourceInfo = Transaction.sourceInfo(t.source);
    final sourceColor = Color(sourceInfo.color);
    final matchingCashboxes =
        _cashboxBalances.where((b) => b['cashbox_id'] == t.cashboxId).toList();
    final cashboxName = matchingCashboxes.isEmpty
        ? null
        : matchingCashboxes.first['name']?.toString();
    final design = SettingsService.getString(
      AppSettings.customerScreenDesign,
      defaultValue: 'modern',
    );
    final compact = design == 'compact';
    final classic = design == 'classic';
    final modern = design == 'modern';

    Widget miniTag(String text, Color color, {IconData? icon}) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: color.withOpacity(0.10),
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: color.withOpacity(0.24)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 10, color: color),
                const SizedBox(width: 3),
              ],
              Text(
                text,
                style: TextStyle(
                  fontSize: compact ? 9 : 10,
                  height: 1.0,
                  color: color,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        );

    return Card(
      margin: EdgeInsets.symmetric(
        horizontal: compact ? 7 : classic ? 8 : 10,
        vertical: compact ? 1 : classic ? 3 : 4,
      ),
      clipBehavior: Clip.antiAlias,
      elevation: modern && !isDark ? 2 : 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          compact ? 5 : classic ? 2 : 13,
        ),
        side: BorderSide(
          color: classic
              ? theme.dividerColor
              : theme.dividerColor.withOpacity(modern ? 0.22 : 0.35),
          width: classic ? 1 : 0.6,
        ),
      ),
      child: InkWell(
        onTap: () => _showTransactionMenu(t),
        onLongPress: () => _showTransactionMenu(t),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 7 : classic ? 10 : 9,
            vertical: compact ? 3 : classic ? 8 : 6,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (t.code != null && t.code!.isNotEmpty)
                    InkWell(
                      onTap: () => _copyCode(t.code!),
                      borderRadius: BorderRadius.circular(6),
                      child: miniTag(t.code!, theme.colorScheme.primary,
                          icon: Icons.copy),
                    ),
                  const Spacer(),
                  if (t.accountant != null && t.accountant!.isNotEmpty)
                    miniTag(t.accountant!, Colors.teal, icon: Icons.person_outline),
                  const SizedBox(width: 5),
                  Text(
                    _formatDateTime(t.createdAt),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 10,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
              SizedBox(height: compact ? 2 : classic ? 6 : 4),
              Row(
                children: [
                  Container(
                    width: compact ? 22 : classic ? 28 : 25,
                    height: compact ? 22 : classic ? 28 : 25,
                    decoration: BoxDecoration(
                      color: typeColor.withOpacity(0.12),
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Icon(typeIcon, color: typeColor, size: 15),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    typeLabel,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: typeColor,
                    ),
                  ),
                  if (t.items.trim().isNotEmpty) ...[
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        t.items.replaceFirst(
                          RegExp(r'^مرتجع(?:\s+(?:له|عليه))?:?\s*'),
                          '',
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  const SizedBox(width: 6),
                  Text(
                    '${t.amount.toStringAsFixed(0)} ${t.currency}',
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.bold,
                      color: typeColor,
                    ),
                  ),
                ],
              ),
              if (cashboxName != null ||
                  (t.source != null && t.source!.isNotEmpty) ||
                  (t.wasModified &&
                      SettingsService.getBool(
                        AppSettings.showTrackingInfo,
                        defaultValue: true,
                      ))) ...[
                const SizedBox(height: 3),
                Wrap(
                  spacing: 4,
                  runSpacing: 2,
                  children: [
                    if (cashboxName != null)
                      miniTag(cashboxName, theme.colorScheme.onSurfaceVariant,
                          icon: Icons.account_balance_wallet_outlined),
                    if (t.source != null && t.source!.isNotEmpty)
                      miniTag('${sourceInfo.emoji} ${sourceInfo.label}', sourceColor),
                    if (t.wasModified &&
                        SettingsService.getBool(
                          AppSettings.showTrackingInfo,
                          defaultValue: true,
                        ))
                      miniTag('مُعدّلة', Colors.orange, icon: Icons.edit_outlined),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _transactionMetaChip(IconData? icon, String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
    decoration: BoxDecoration(color: color.withOpacity(0.10), borderRadius: BorderRadius.circular(8)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[Icon(icon, size: 11, color: color), const SizedBox(width: 4)],
      Text(label, style: TextStyle(fontSize: 10, color: color, fontWeight: FontWeight.w600)),
    ]),
  );

  Widget _buildSettlementButton(ThemeData theme) {
    final color = theme.brightness == Brightness.dark
        ? Colors.tealAccent.shade400
        : Colors.teal.shade700;
    return Container(
      width: 36,
      height: 36,
      decoration: BoxDecoration(
        color: color.withOpacity(0.13),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.45)),
      ),
      child: IconButton(
        tooltip: 'تسوية',
        onPressed: _showCashboxSettlementDialog,
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        icon: Icon(Icons.swap_horiz_rounded, color: color, size: 21),
      ),
    );
  }

  Widget _customerActionButton({
    required String label,
    required Widget icon,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return Expanded(
      child: SizedBox(
        height: 68,
        child: FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: color,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 5),
            minimumSize: Size.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(13),
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(height: 27, child: Center(child: icon)),
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final canEditCustomer = PermissionCache.has('edit_customers');
    final canToggle = PermissionCache.has('toggle_customer_active');
    final canDelete = PermissionCache.has('delete_customers');
    final canExport = PermissionCache.has('export_data');
    final canAddTx = PermissionCache.has('add_transactions');

    return ValueListenableBuilder<int>(
      valueListenable: SettingsService.customerScreenDesignRevision,
      builder: (context, revision, child) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_customer.name),
          actions: [
            IconButton(
              icon: Icon(
                _dateFilter.type == DateFilterType.all
                    ? Icons.filter_alt_outlined
                    : Icons.filter_alt,
                color: _dateFilter.type == DateFilterType.all
                    ? null
                    : theme.colorScheme.primary,
              ),
              tooltip: 'فلترة: ${_dateFilter.label}',
              onPressed: _showDateFilter,
            ),
            if (canExport)
              IconButton(
                icon: const Icon(Icons.image),
                tooltip: 'مشاركة كصورة',
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ShareReceiptScreen(customer: _customer),
                  ),
                ),
              ),
            if (canExport)
              IconButton(
                icon: const Icon(Icons.picture_as_pdf),
                tooltip: 'كشف حساب PDF',
                onPressed: _exportPdf,
              ),
            if (canExport)
              IconButton(
                icon: const Icon(Icons.message, color: Colors.green),
                tooltip: 'تذكير عبر واتساب',
                onPressed: _showReminderActions,
              ),
            if (canEditCustomer || canToggle || canDelete || canExport)
              PopupMenuButton<String>(
                onSelected: (v) {
                  switch (v) {
                    case 'excel':
                      _exportStatement();
                      break;
                    case 'edit':
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) =>
                              AddAccountScreen(existing: _customer),
                        ),
                      ).then((changed) {
                        if (changed == true && mounted) {
                          Navigator.pop(context, true);
                        } else {
                          _load();
                        }
                      });
                      break;
                    case 'toggle':
                      _toggleCustomerActive();
                      break;
                    case 'delete':
                      _showDeleteCustomer();
                      break;
                  }
                },
                itemBuilder: (_) => [
                  if (canExport)
                    const PopupMenuItem(
                      value: 'excel',
                      child: ListTile(
                        leading: Icon(Icons.table_chart),
                        title: Text('تصدير Excel'),
                      ),
                    ),
                  if (canEditCustomer)
                    const PopupMenuItem(
                      value: 'edit',
                      child: ListTile(
                        leading: Icon(Icons.edit),
                        title: Text('تعديل بيانات الحساب'),
                      ),
                    ),
                  if (canToggle)
                    PopupMenuItem(
                      value: 'toggle',
                      child: ListTile(
                        leading: Icon(
                          _customer.isActive
                              ? Icons.block
                              : Icons.check_circle,
                          color: _customer.isActive
                              ? Colors.orange
                              : Colors.green,
                        ),
                        title: Text(
                          _customer.isActive
                              ? 'إيقاف الحساب'
                              : 'تفعيل الحساب',
                          style: TextStyle(
                            color: _customer.isActive
                                ? Colors.orange
                                : Colors.green,
                          ),
                        ),
                      ),
                    ),
                  if (canDelete)
                    const PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        leading: Icon(Icons.delete, color: Colors.red),
                        title: Text('حذف الحساب',
                            style: TextStyle(color: Colors.red)),
                      ),
                    ),
                ],
              ),
          ],
        ),
        body: Column(
          children: [
            _buildHeader(theme),
            if (_dateFilter.type != DateFilterType.all)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                color: theme.colorScheme.primary.withOpacity(0.1),
                child: Row(
                  children: [
                    Icon(Icons.filter_alt,
                        size: 18, color: theme.colorScheme.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(_dateFilter.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.bold)),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primary.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text('${_tx.length} عملية',
                        style: TextStyle(fontSize: 11,
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700)),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        setState(() {
                          _dateFilter = DateFilter();
                          _applyFilter();
                        });
                      },
                    ),
                  ],
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: _load,
                child: _isLoading
                    ? ListView(children: const [
                        SizedBox(height: 90),
                        Center(child: CircularProgressIndicator()),
                        SizedBox(height: 12),
                        Center(child: Text('جارٍ تحديث بيانات العميل...')),
                      ])
                    : _tx.isEmpty
                        ? ListView(children: [
                            const SizedBox(height: 70),
                            Center(child: Icon(Icons.receipt_long_outlined, size: 42, color: theme.colorScheme.onSurfaceVariant.withOpacity(0.55))),
                            const SizedBox(height: 10),
                            Center(child: Text(_dateFilter.type == DateFilterType.all
                                ? 'لا توجد عمليات مسجلة لهذا العميل'
                                : 'لا توجد عمليات ضمن الفترة المحددة',
                              style: TextStyle(color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600))),
                            if (_dateFilter.type != DateFilterType.all)
                              Center(child: TextButton.icon(
                                onPressed: () => setState(() { _dateFilter = DateFilter(); _applyFilter(); }),
                                icon: const Icon(Icons.filter_alt_off), label: const Text('عرض كل العمليات'))),
                          ])
                        : ListView.builder(
                            physics: const AlwaysScrollableScrollPhysics(),
                            itemCount: _tx.length,
                            itemBuilder: (_, i) => _buildTransactionCard(_tx[i], theme, isDark),
                          ),
              ),
            ),
          ],
        ),
        bottomNavigationBar: !canAddTx
            ? null
            : Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                child: Row(
                  children: [
                    _customerActionButton(
                      label: 'دين',
                      icon: const Icon(Icons.add, size: 23),
                      color: isDark ? Colors.red.shade400 : Colors.red,
                      onPressed: () => _addTransaction('debt'),
                    ),
                    const SizedBox(width: 7),
                    _customerActionButton(
                      label: 'سداد',
                      icon: const Icon(Icons.payments, size: 22),
                      color: isDark ? Colors.green.shade400 : theme.colorScheme.primary,
                      onPressed: () => _addTransaction('payment'),
                    ),
                    const SizedBox(width: 7),
                    _customerActionButton(
                      label: 'تحويل',
                      icon: const AccountTransferIcon(size: 25),
                      color: Colors.deepPurple,
                      onPressed: _showAccountTransferDialog,
                    ),
                    const SizedBox(width: 7),
                    _customerActionButton(
                      label: 'مرتجع',
                      icon: const Icon(Icons.keyboard_return, size: 22),
                      color: Colors.orange.shade800,
                      onPressed: () => _addTransaction('return'),
                    ),
                  ],
                ),
              ),
      ),
    );
      },
    );
  }

  Future<void> _showDeleteCustomer() async {
    if (!await PermissionGate.require(
      context,
      'delete_customers',
      message: 'ليس لديك صلاحية حذف الحسابات',
    )) return;

    if (SettingsService.getBool(
      AppSettings.blockCustomerDeletion,
      defaultValue: false,
    )) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.block, color: Colors.red),
                SizedBox(width: 8),
                Text('محظور'),
              ],
            ),
            content: const Text(
              'منع حذف الحسابات مفعّل؛ لا يمكن نقل الحساب إلى سلة المحذوفات أو حذفه نهائياً.\n\n'
              'يمكنك إيقافه من: الإعدادات ← الإعدادات المتقدمة ← 🗑️ الحذف',
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('فهمت'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (SettingsService.getBool(
      AppSettings.requirePasswordForDelete,
      defaultValue: false,
    )) {
      if (!await PermissionGate.requirePassword(
        context,
        title: 'تأكيد حذف الحساب',
        message: 'سيتم طلب كلمة المرور قبل حذف الحساب.',
      )) return;
    }

    final balance = await db.customerBalance(_customer.id!);

    if (SettingsService.getBool(
          AppSettings.blockDeleteNonzeroBalance,
          defaultValue: true,
        ) &&
        balance != 0) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.block, color: Colors.red),
                SizedBox(width: 8),
                Text('لا يمكن الحذف'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'الحساب "${_customer.name}" رصيده غير صفري.',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                _warningRow(
                  'الرصيد الحالي',
                  '${balance.toStringAsFixed(0)} ريال',
                  balance > 0 ? Colors.red : Colors.green,
                ),
                const SizedBox(height: 12),
                const Text(
                  '💡 يجب تصفية الرصيد أولاً قبل الحذف.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('فهمت'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    if (SettingsService.getBool(
          AppSettings.blockDeleteWithTransactions,
          defaultValue: true,
        ) &&
        _allTx.isNotEmpty) {
      if (!mounted) return;
      await showDialog(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.block, color: Colors.red),
                SizedBox(width: 8),
                Text('لا يمكن الحذف'),
              ],
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'الحساب "${_customer.name}" عليه ${_allTx.length} عملية.',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  '💡 يجب حذف كل معاملاته أولاً قبل حذف الحساب.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('فهمت'),
              ),
            ],
          ),
        ),
      );
      return;
    }

    final useSoft = SettingsService.getBool(
      AppSettings.softDeleteEnabled,
      defaultValue: true,
    );

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber, color: Colors.red),
              SizedBox(width: 8),
              Text('تأكيد حذف الحساب'),
            ],
          ),
          content: Text(
            useSoft
                ? 'سيتم حذف الحساب "${_customer.name}" وكل معاملاته (${_allTx.length} عملية).\n\n'
                    '💰 الرصيد: ${balance.toStringAsFixed(0)} ريال\n'
                    '🗑️ سيُحفظ في سلة المحذوفات لمدة 30 يومًا.'
                : '⚠️ سيتم حذف الحساب "${_customer.name}" **نهائيًا**!\n\n'
                    'لا يمكن التراجع.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: Colors.red),
              onPressed: () => Navigator.pop(context, true),
              child: Text(useSoft ? 'حذف' : 'حذف نهائي'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    final accountant = await AccountantService.getAccountantName();

    if (useSoft) {
      await db.softDeleteCustomer(_customer.id!, by: accountant);
    } else {
      await db.hardDeleteCustomer(_customer.id!);
    }

    await LoggerService.logCustomerDeleted(
      _customer.name,
      phone: _customer.phone,
      accountType: _customer.accountType,
      isHard: !useSoft,
      accountant: accountant,
    );

    if (!mounted) return;
    Navigator.pop(context, true);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(useSoft
            ? 'تم الحذف — يمكن استعادته من السلة'
            : 'تم الحذف النهائي'),
        backgroundColor: Colors.red,
      ),
    );
  }
}

// شاشة العميل v2: ربط صلاحيات المحاسب
// شاشة العميل v3: ربط إعدادات الدين على حساب موقوف
// شاشة العميل v4: ربط requirePasswordForDelete وrequireEditReason
// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT - compact customer screen layout

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT - include original customer design option and live refresh

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT - fix customer screen builder closure

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT - remove stray closure after delete dialog
