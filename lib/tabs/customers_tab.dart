import 'dart:convert';
import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../models/account_type.dart';
import '../models/customer.dart';
import '../models/log_event.dart';
import '../services/accountant_service.dart';
import '../services/export_service.dart';
import '../services/logger_service.dart';
import '../services/permission_gate.dart';
import '../config/app_settings.dart';
import '../services/settings_service.dart';
import '../screens/add_account_screen.dart';
import '../screens/customer_screen.dart';
import '../screens/voice_screen.dart';
import '../widgets/quick_transaction_dialog.dart';

enum CustomerStatusFilter { active, inactive, all }

class CustomersTab extends StatefulWidget {
  const CustomersTab({super.key});
  @override
  State<CustomersTab> createState() => _CustomersTabState();
}

class _CustomersTabState extends State<CustomersTab> {
  final db = DatabaseHelper.instance;
  List<Customer> _allCustomers = [];
  List<Customer> _filtered = [];
  String _search = '';
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listScrollController = ScrollController();
  final Map<int, GlobalKey> _customerKeys = {};
  String? _selectedLetter;
  String? _filterType;
  CustomerStatusFilter _statusFilter = CustomerStatusFilter.all;
  String _sortMode = 'name';
  bool _sortDescending = true;
  String _balanceFilter = 'all';
  String _limitFilter = 'all';
  String _inactivityFilter = 'all';
  final Map<int, double> _balancesForSort = {};
  final Map<int, String> _activityForSort = {};

  static const Map<String, String> _defaultFilterTitles = {
    'status': 'حالة الحساب', 'type': 'تصنيف الحساب',
    'balance': 'الوضع المالي', 'limit': 'سقف الائتمان',
    'activity': 'آخر حركة مالية', 'sort': 'فرز الحسابات',
  };
  static const Map<String, IconData> _filterIcons = {
    'status': Icons.person_outline, 'type': Icons.category_outlined,
    'balance': Icons.account_balance_wallet_outlined,
    'limit': Icons.speed_outlined, 'activity': Icons.event_available_outlined,
    'sort': Icons.swap_vert_rounded,
  };
  Map<String, String> get _customFilterTitles {
    final raw = SettingsService.getString(AppSettings.customerFilterLabels);
    if (raw.isEmpty) return {};
    try { return (jsonDecode(raw) as Map).map((k, v) => MapEntry(k.toString(), v.toString())); }
    catch (_) { return {}; }
  }
  String _filterTitle(String key) {
    final custom = _customFilterTitles[key]?.trim();
    return custom == null || custom.isEmpty ? _defaultFilterTitles[key]! : custom;
  }
  Future<void> _customizeFilterTitles() async {
    final current = _customFilterTitles;
    final controllers = <String, TextEditingController>{
      for (final entry in _defaultFilterTitles.entries)
        entry.key: TextEditingController(text: current[entry.key] ?? entry.value),
    };
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تخصيص أسماء الفلاتر'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(mainAxisSize: MainAxisSize.min, children:
                _defaultFilterTitles.entries.map((entry) => Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextField(
                    controller: controllers[entry.key],
                    decoration: InputDecoration(
                      labelText: entry.value,
                      prefixIcon: Icon(_filterIcons[entry.key]),
                      border: const OutlineInputBorder(), isDense: true,
                    ),
                  ),
                )).toList(),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () {
              for (final entry in _defaultFilterTitles.entries) {
                controllers[entry.key]!.text = entry.value;
              }
            }, child: const Text('استعادة الافتراضي')),
            TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('إلغاء')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('حفظ')),
          ],
        ),
      ),
    );
    if (saved == true) {
      final values = <String, String>{};
      for (final entry in controllers.entries) {
        final value = entry.value.text.trim();
        if (value.isNotEmpty && value != _defaultFilterTitles[entry.key]) values[entry.key] = value;
      }
      await SettingsService.setString(AppSettings.customerFilterLabels, jsonEncode(values));
      if (mounted) setState(() {});
    }
    for (final controller in controllers.values) { controller.dispose(); }
  }
  PopupMenuItem<String> _filterSection(String key) => PopupMenuItem<String>(
    enabled: false, height: 42,
    child: Row(children: [
      Icon(_filterIcons[key], size: 19, color: Theme.of(context).colorScheme.primary),
      const SizedBox(width: 9),
      Text(_filterTitle(key), style: const TextStyle(fontWeight: FontWeight.bold)),
    ]),
  );


  @override
  void dispose() {
    _searchController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  String _normalizeArabic(String value) {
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

  String _initialLetter(String name) {
    final normalized = _normalizeArabic(name);
    return normalized.isEmpty ? '' : normalized.characters.first;
  }

  List<String> get _availableLetters {
    final letters = _allCustomers
        .where((c) => _statusFilter == CustomerStatusFilter.all ||
            (_statusFilter == CustomerStatusFilter.active ? c.isActive : !c.isActive))
        .where((c) => _filterType == null || c.accountType == _filterType)
        .map((c) => _initialLetter(c.name))
        .where((letter) => letter.isNotEmpty)
        .toSet()
        .toList();
    const order = 'ابتثجحخدذرزسشصضطظعغفقكلمنهوي';
    letters.sort((x, y) {
      final xi = order.indexOf(x), yi = order.indexOf(y);
      if (xi < 0 && yi < 0) return x.compareTo(y);
      if (xi < 0) return 1;
      if (yi < 0) return -1;
      return xi.compareTo(yi);
    });
    return letters;
  }

  @override
  void initState() {
    super.initState();
    _refresh();
    PermissionCache.refresh();
  }

  Future<void> _refresh() async {
    final all = await db.allCustomers();
    final transactions = await db.allTransactionsRaw();
    final balances = <int, double>{};
    final activity = <int, String>{};
    for (final customer in all) {
      if (customer.id != null) balances[customer.id!] = 0;
    }
    for (final row in transactions) {
      if ((row['is_deleted'] as int? ?? 0) != 0) continue;
      final customerId = row['customer_id'] as int?;
      if (customerId == null || !balances.containsKey(customerId)) continue;
      final amount = (row['amount'] as num?)?.toDouble() ?? 0;
      final type = row['type'] as String? ?? '';
      if (type == 'debt') {
        balances[customerId] = (balances[customerId] ?? 0) + amount;
      } else if (type == 'payment') {
        balances[customerId] = (balances[customerId] ?? 0) - amount;
      }
      final createdAt = row['created_at'] as String? ?? '';
      if (createdAt.compareTo(activity[customerId] ?? '') > 0) {
        activity[customerId] = createdAt;
      }
    }
    if (!mounted) return;
    setState(() {
      _allCustomers = all;
      _balancesForSort
        ..clear()
        ..addAll(balances);
      _activityForSort
        ..clear()
        ..addAll(activity);
      _applyFilters();
    });
  }

  void _applyFilters() {
    final query = _normalizeArabic(_search);
    _filtered = _allCustomers.where((c) {
      switch (_statusFilter) {
        case CustomerStatusFilter.active:
          if (!c.isActive) return false;
          break;
        case CustomerStatusFilter.inactive:
          if (c.isActive) return false;
          break;
        case CustomerStatusFilter.all:
          break;
      }
      if (_filterType != null && c.accountType != _filterType) return false;
      final balance = _balancesForSort[c.id] ?? 0;
      if (_balanceFilter == 'debt' && balance <= 0) return false;
      if (_balanceFilter == 'credit' && balance >= 0) return false;
      if (_balanceFilter == 'zero' && balance.abs() >= 0.0001) return false;

      final hasLimit = c.maxBalance != null && c.maxBalance! > 0;
      final ratio = hasLimit ? balance / c.maxBalance! : 0.0;
      if (_limitFilter == 'none' && hasLimit) return false;
      if (_limitFilter == 'exceeded' && (!hasLimit || ratio < 1)) return false;
      if (_limitFilter == 'near' && (!hasLimit || ratio < 0.8 || ratio >= 1)) return false;
      if (_limitFilter == 'safe' && (!hasLimit || ratio >= 0.8)) return false;

      if (_inactivityFilter != 'all') {
        final days = int.tryParse(_inactivityFilter) ?? 0;
        final lastActivity = DateTime.tryParse(_activityForSort[c.id] ?? '');
        final cutoff = DateTime.now().subtract(Duration(days: days));
        if (lastActivity != null && !lastActivity.isBefore(cutoff)) return false;
      }
      final normalizedName = _normalizeArabic(c.name);
      if (query.isNotEmpty && !normalizedName.contains(query)) return false;
      return true;
    }).toList();

    if (_sortMode == 'amount') {
      _filtered.sort((a, b) {
        final result = (_balancesForSort[a.id] ?? 0)
            .compareTo(_balancesForSort[b.id] ?? 0);
        return _sortDescending ? -result : result;
      });
    } else if (_sortMode == 'activity') {
      _filtered.sort((a, b) {
        final result = (_activityForSort[a.id] ?? '')
            .compareTo(_activityForSort[b.id] ?? '');
        return _sortDescending ? -result : result;
      });
    } else if (query.isNotEmpty) {
      _filtered.sort((a, b) {
        int rank(Customer c) {
          final name = _normalizeArabic(c.name);
          if (name == query) return 0;
          if (name.startsWith(query)) return 1;
          return 2;
        }
        return rank(a).compareTo(rank(b));
      });
    } else {
      _filtered.sort((a, b) => _normalizeArabic(a.name).compareTo(_normalizeArabic(b.name)));
    }
  }

  Future<void> _jumpToLetter(String letter) async {
    final index = _filtered.indexWhere(
      (customer) => _initialLetter(customer.name) == letter,
    );
    if (index < 0 || !_listScrollController.hasClients) return;
    setState(() => _selectedLetter = letter);
    // Move close to the target first so ListView.builder creates its keyed row.
    final estimatedOffset = (index * 76.0).clamp(
      0.0,
      _listScrollController.position.maxScrollExtent,
    );
    _listScrollController.jumpTo(estimatedOffset);
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    final key = _customerKeys[_filtered[index].id!];
    final targetContext = key?.currentContext;
    if (targetContext != null) {
      await Scrollable.ensureVisible(
        targetContext,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
        alignment: 0.05,
      );
    }
  }

  Future<void> _editCustomer(Customer c) async {
    if (!await PermissionGate.require(
      context,
      'edit_customers',
      message: 'ليس لديك صلاحية تعديل بيانات العملاء',
    )) return;

    if (!mounted) return;
    await Navigator.push(context,
        MaterialPageRoute(builder: (_) => AddAccountScreen(existing: c)));
    _refresh();
  }

  Future<void> _deleteCustomer(Customer c) async {
    if (!await PermissionGate.require(
      context,
      'delete_customers',
      message: 'ليس لديك صلاحية حذف العملاء',
    )) return;

    if (SettingsService.getBool(
      AppSettings.blockCustomerDeletion,
      defaultValue: false,
    )) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('منع حذف الحسابات مفعّل؛ لا يمكن نقل الحساب إلى سلة المحذوفات أو حذفه نهائياً.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    final balance = await db.customerBalance(c.id!);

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
                  'الحساب "${c.name}" رصيده غير صفري.',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('الرصيد الحالي',
                        style: TextStyle(fontSize: 13)),
                    Text(
                      '${balance.toStringAsFixed(0)} ريال',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: balance > 0 ? Colors.red : Colors.green,
                      ),
                    ),
                  ],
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

    final txCount = await db.countCustomerTransactions(c.id!);

    if (SettingsService.getBool(
          AppSettings.blockDeleteWithTransactions,
          defaultValue: true,
        ) &&
        txCount > 0) {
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
            content: Text(
              'الحساب "${c.name}" عليه $txCount عملية.\n\n'
              '💡 يجب حذف كل معاملاته أولاً.',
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

    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.warning_amber, color: Colors.red),
              SizedBox(width: 8),
              Text('تأكيد الحذف'),
            ],
          ),
          content: Text(
            useSoft
                ? 'سيتم نقل "${c.name}" وكل معاملاته إلى سلة المحذوفات.\n\n'
                    'يمكن استعادته خلال 30 يومًا.'
                : '⚠️ سيتم حذف "${c.name}" **نهائيًا**!\n\nلا يمكن التراجع.',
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
    if (ok != true) return;

    final accountant = await AccountantService.getAccountantName();

    if (useSoft) {
      await db.softDeleteCustomer(c.id!, by: accountant);
    } else {
      await db.hardDeleteCustomer(c.id!);
    }

    await LoggerService.logCustomerDeleted(
      c.name,
      phone: c.phone,
      accountType: c.accountType,
      isHard: !useSoft,
      accountant: accountant,
    );

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(useSoft
            ? 'تم نقل "${c.name}" إلى سلة المحذوفات'
            : 'تم حذف "${c.name}" نهائيًا'),
        backgroundColor: Colors.red,
      ),
    );

    _refresh();
  }

  Future<void> _toggleActive(Customer c) async {
    if (!await PermissionGate.require(
      context,
      'toggle_customer_active',
      message: 'ليس لديك صلاحية إيقاف/تفعيل الحسابات',
    )) return;

    final willStop = c.isActive;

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
                ? 'سيتم إيقاف الحساب "${c.name}".\n\n'
                    '• لن يُظهر في القوائم العادية.\n'
                    '• البيانات محفوظة بالكامل.'
                : 'سيتم تفعيل الحساب "${c.name}" مرة أخرى.',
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

    await db.setCustomerActive(c.id!, !c.isActive, by: accountant);

    await LoggerService.logCustomerStatusChanged(
      name: c.name,
      isActive: !c.isActive,
      accountant: accountant,
    );

    await _refresh();

    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(willStop
            ? 'تم إيقاف الحساب "${c.name}"'
            : 'تم تفعيل الحساب "${c.name}"'),
        backgroundColor: willStop ? Colors.orange : Colors.green,
      ),
    );
  }

  Future<void> _exportCustomer(Customer c) async {
    if (!await PermissionGate.require(
      context,
      'export_data',
      message: 'ليس لديك صلاحية تصدير البيانات',
    )) return;

    final f = await ExportService.exportCustomerStatement(c.id!);
    await ExportService.shareFile(f, text: 'كشف حساب ${c.name}');
  }

  Future<void> _addTransactionQuick() async {
    if (!await PermissionGate.require(
      context,
      'add_transactions',
      message: 'ليس لديك صلاحية إضافة العمليات',
    )) return;

    if (!mounted) return;
    final changed = await QuickTransactionDialog.show(context, source: 'manual');
    if (changed == true && mounted) {
      await _refresh();
    }
  }

  void _showMenu(Customer c) {
    final canEdit = PermissionCache.has('edit_customers');
    final canDelete = PermissionCache.has('delete_customers');
    final canToggle = PermissionCache.has('toggle_customer_active');
    final canExport = PermissionCache.has('export_data');

    showModalBottomSheet(
      context: context,
      builder: (_) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: c.isActive
                          ? Theme.of(context).colorScheme.primary
                          : Colors.grey,
                      child: Text(
                        c.name.characters.first,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.name,
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          if (!c.isActive)
                            const Text(
                              'موقوف',
                              style: TextStyle(
                                color: Colors.orange,
                                fontSize: 12,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              if (canEdit)
                ListTile(
                  leading: const Icon(Icons.edit),
                  title: const Text('تعديل الحساب'),
                  onTap: () {
                    Navigator.pop(context);
                    _editCustomer(c);
                  },
                ),
              if (canExport)
                ListTile(
                  leading: const Icon(Icons.table_chart),
                  title: const Text('تصدير كشف الحساب (Excel)'),
                  onTap: () {
                    Navigator.pop(context);
                    _exportCustomer(c);
                  },
                ),
              if (canToggle)
                ListTile(
                  leading: Icon(
                    c.isActive ? Icons.block : Icons.check_circle,
                    color: c.isActive ? Colors.orange : Colors.green,
                  ),
                  title: Text(
                    c.isActive ? 'إيقاف الحساب' : 'تفعيل الحساب',
                    style: TextStyle(
                      color: c.isActive ? Colors.orange : Colors.green,
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _toggleActive(c);
                  },
                ),
              if (canDelete)
                ListTile(
                  leading: const Icon(Icons.delete, color: Colors.red),
                  title: const Text('حذف الحساب',
                      style: TextStyle(color: Colors.red)),
                  onTap: () {
                    Navigator.pop(context);
                    _deleteCustomer(c);
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  PopupMenuItem<String> _filterMenuItem(String value, String label, bool selected) {
    final color = selected ? Theme.of(context).colorScheme.primary : null;
    return PopupMenuItem<String>(
      value: value,
      child: Row(
        children: [
          Expanded(child: Text(label, style: TextStyle(
            color: color,
            fontWeight: selected ? FontWeight.bold : FontWeight.normal,
          ))),
          if (selected) Icon(Icons.check_circle, size: 18, color: color),
        ],
      ),
    );
  }

  String get _statusLabel => _statusFilter == CustomerStatusFilter.all
      ? 'الكل'
      : _statusFilter == CustomerStatusFilter.active ? 'نشطة' : 'موقوفة';

  String get _typeLabel => _filterType == null
      ? 'الكل'
      : (AccountType.labelsAr[_filterType] ?? _filterType!);

  String get _followUpFilterLabel {
    if (_balanceFilter != 'all') {
      return _balanceFilter == 'debt' ? 'عليه' : _balanceFilter == 'credit' ? 'له' : 'صفر';
    }
    if (_limitFilter != 'all') {
      return _limitFilter == 'exceeded' ? 'متجاوز الحد' : _limitFilter == 'near' ? 'قريب من الحد' : _limitFilter == 'safe' ? 'بعيد عن الحد' : 'بدون حد';
    }
    if (_inactivityFilter != 'all') return 'بلا حركة $_inactivityFilter يوم';
    return 'الكل';
  }

  bool get _hasExtraFilters => _balanceFilter != 'all' || _limitFilter != 'all' || _inactivityFilter != 'all';

  int get _inactiveCount => _allCustomers.where((c) => !c.isActive).length;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Padding(
          padding: const EdgeInsets.only(top: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('الحسابات'),
              const SizedBox(width: 12),
              PopupMenuButton<String>(
                tooltip: 'فلاتر الحسابات والترتيب',
                icon: Icon(
                  Icons.tune,
                  color: (_statusFilter != CustomerStatusFilter.all ||
                          _filterType != null ||
                          _hasExtraFilters ||
                          _sortMode != 'name')
                      ? theme.colorScheme.primary
                      : null,
                ),
                onSelected: (value) {
                  if (value == 'customize:labels') {
                    _customizeFilterTitles();
                    return;
                  }
                  setState(() {
                    if (value.startsWith('status:')) {
                      final selected = value.substring(7);
                      _statusFilter = selected == 'active'
                          ? CustomerStatusFilter.active
                          : selected == 'inactive'
                              ? CustomerStatusFilter.inactive
                              : CustomerStatusFilter.all;
                    } else if (value.startsWith('type:')) {
                      final selected = value.substring(5);
                      _filterType = selected == 'all' ? null : selected;
                    } else if (value.startsWith('balance:')) {
                      _balanceFilter = value.substring(8);
                    } else if (value.startsWith('limit:')) {
                      _limitFilter = value.substring(6);
                    } else if (value.startsWith('inactive:')) {
                      _inactivityFilter = value.substring(9);
                    } else if (value.startsWith('sort:')) {
                      final selected = value.substring(5);
                      _sortMode = selected.startsWith('amount')
                          ? 'amount'
                          : selected.startsWith('activity')
                              ? 'activity'
                              : 'name';
                      _sortDescending = selected.endsWith('_desc');
                    } else if (value == 'reset:all') {
                      _statusFilter = CustomerStatusFilter.all;
                      _filterType = null;
                      _balanceFilter = 'all';
                      _limitFilter = 'all';
                      _inactivityFilter = 'all';
                      _sortMode = 'name';
                      _sortDescending = false;
                    }
                    _selectedLetter = null;
                    _applyFilters();
                  });
                },
                itemBuilder: (_) => [
                  _filterSection('status'),
                  _filterMenuItem('status:all', 'كل الحالات', _statusFilter == CustomerStatusFilter.all),
                  _filterMenuItem('status:active', 'الحسابات النشطة', _statusFilter == CustomerStatusFilter.active),
                  _filterMenuItem('status:inactive', 'الحسابات الموقوفة', _statusFilter == CustomerStatusFilter.inactive),
                  const PopupMenuDivider(),
                  _filterSection('type'),
                  _filterMenuItem('type:all', 'كل الأنواع', _filterType == null),
                  ...AccountType.all.map((type) => _filterMenuItem(
                    'type:$type',
                    AccountType.labelsAr[type] ?? type,
                    _filterType == type,
                  )),
                  const PopupMenuDivider(),
                  _filterSection('balance'),
                  _filterMenuItem('balance:all', 'كل الأرصدة', _balanceFilter == 'all'),
                  _filterMenuItem('balance:debt', 'عليه مبلغ', _balanceFilter == 'debt'),
                  _filterMenuItem('balance:credit', 'له مبلغ', _balanceFilter == 'credit'),
                  _filterMenuItem('balance:zero', 'رصيده صفر', _balanceFilter == 'zero'),
                  const PopupMenuDivider(),
                  _filterSection('limit'),
                  _filterMenuItem('limit:all', 'كل حالات الحد', _limitFilter == 'all'),
                  _filterMenuItem('limit:exceeded', 'تجاوز الحد', _limitFilter == 'exceeded'),
                  _filterMenuItem('limit:near', 'اقترب من الحد', _limitFilter == 'near'),
                  _filterMenuItem('limit:safe', 'لم يقترب من الحد', _limitFilter == 'safe'),
                  _filterMenuItem('limit:none', 'بدون حد', _limitFilter == 'none'),
                  const PopupMenuDivider(),
                  _filterSection('activity'),
                  _filterMenuItem('inactive:all', 'كل الفترات', _inactivityFilter == 'all'),
                  _filterMenuItem('inactive:7', 'لا حركة منذ 7 أيام', _inactivityFilter == '7'),
                  _filterMenuItem('inactive:30', 'لا حركة منذ 30 يوماً', _inactivityFilter == '30'),
                  const PopupMenuDivider(),
                  _filterSection('sort'),
                  _filterMenuItem('sort:name_asc', 'الاسم: أبجدي', _sortMode == 'name'),
                  _filterMenuItem('sort:amount_desc', 'المبلغ: الأعلى أولاً', _sortMode == 'amount' && _sortDescending),
                  _filterMenuItem('sort:amount_asc', 'المبلغ: الأقل أولاً', _sortMode == 'amount' && !_sortDescending),
                  _filterMenuItem('sort:activity_desc', 'النشاط: الأحدث أولاً', _sortMode == 'activity' && _sortDescending),
                  _filterMenuItem('sort:activity_asc', 'النشاط: الأقدم أولاً', _sortMode == 'activity' && !_sortDescending),
                  const PopupMenuDivider(),
                  _filterMenuItem('reset:all', 'إعادة ضبط جميع الفلاتر', false),
                  const PopupMenuDivider(),
                  const PopupMenuItem<String>(value: 'customize:labels', child: Row(children: [Icon(Icons.edit_outlined, size: 18), SizedBox(width: 9), Text('تخصيص أسماء الفلاتر')])),
                ],
              ),
            ],
          ),
        ),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(86),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
              controller: _searchController,
              style: TextStyle(
                color: theme.brightness == Brightness.dark
                    ? theme.colorScheme.onSurface
                    : Colors.black87,
              ),
              cursorColor: theme.brightness == Brightness.dark
                  ? theme.colorScheme.primary
                  : Colors.black87,
              decoration: InputDecoration(
                hintStyle: TextStyle(
                  color: theme.brightness == Brightness.dark
                      ? theme.colorScheme.onSurfaceVariant
                      : Colors.black54,
                ),
                hintText: 'ابحث بالاسم...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'مسح البحث',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _searchController.clear();
                          setState(() {
                            _search = '';
                            _selectedLetter = null;
                            _applyFilters();
                          });
                        },
                      ),
                border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12)),
                isDense: true,
                filled: true,
                fillColor: theme.brightness == Brightness.dark
                    ? theme.colorScheme.surfaceContainerHighest
                    : Colors.white,
              ),
                onChanged: (value) {
                  setState(() {
                    _search = value;
                    _selectedLetter = null;
                    _applyFilters();
                  });
                },
              ),
              const SizedBox(height: 3),
              Align(
                alignment: Alignment.centerRight,
                child: Text(
                  'عدد الحسابات: ${_filtered.length} من ${_allCustomers.length}',
                  style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurfaceVariant, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
      ),
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (PermissionCache.has('add_transactions'))
                FloatingActionButton(
                  heroTag: 'voice_customers',
                  onPressed: () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const VoiceScreen()),
                    );
                    _refresh();
                  },
                  backgroundColor: Colors.deepOrange,
                  tooltip: 'تسجيل صوتي',
                  child: const Icon(Icons.mic, color: Colors.white),
                ),
              if (PermissionCache.has('add_transactions'))
                const SizedBox(width: 10),
              if (PermissionCache.has('add_transactions'))
                FloatingActionButton.extended(
                  heroTag: 'add_transaction_customers',
                  onPressed: _addTransactionQuick,
                  icon: const Icon(Icons.add_card),
                  label: const Text('عملية'),
                  backgroundColor: Colors.teal,
                ),
              if (PermissionCache.has('add_customers')) ...[
                const SizedBox(width: 10),
                FloatingActionButton.extended(
                  heroTag: 'add_customer_2',
                  onPressed: () async {
                    if (!await PermissionGate.require(
                      context,
                      'add_customers',
                      message: 'ليس لديك صلاحية إضافة حسابات جديدة',
                    )) return;

                    if (!context.mounted) return;
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                          builder: (_) => const AddAccountScreen()),
                    );
                    _refresh();
                  },
                  icon: const Icon(Icons.person_add),
                  label: const Text('حساب'),
                ),
              ],
            ],
          ),
        ],
      ),
      body: Row(
        children: [
          Expanded(
            child: _filtered.isEmpty
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          _statusFilter == CustomerStatusFilter.inactive
                              ? Icons.block
                              : Icons.people_outline,
                          size: 64,
                          color: Colors.grey,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          _statusFilter == CustomerStatusFilter.inactive
                              ? 'لا توجد حسابات موقوفة'
                              : 'لا توجد حسابات',
                          style: const TextStyle(color: Colors.grey, fontSize: 16),
                        ),
                      ],
                    ),
                  )
                : RefreshIndicator(
                    onRefresh: _refresh,
                    child: ListView.builder(
                      controller: _listScrollController,
                      padding: const EdgeInsets.all(8),
                      itemExtent: 76,
                      itemCount: _filtered.length,
                      itemBuilder: (_, i) {
                        final c = _filtered[i];
                        return FutureBuilder<double>(
                          future: db.customerBalance(c.id!),
                          builder: (_, snap) {
                            final bal = snap.data ?? 0;
                            final overLimit = c.maxBalance != null && c.maxBalance! > 0 && bal >= c.maxBalance!;
                            final isDark = theme.brightness == Brightness.dark;
                            final textColor = bal > 0
                                ? (isDark ? Colors.red.shade300 : Colors.red.shade700)
                                : bal < 0
                                    ? (isDark ? Colors.green.shade300 : Colors.green.shade700)
                                    : theme.colorScheme.onSurfaceVariant;
                            return Card(
                              key: _customerKeys.putIfAbsent(c.id!, () => GlobalKey()),
                              color: !c.isActive
                                  ? theme.colorScheme.surfaceContainerHighest.withOpacity(0.5)
                                  : (overLimit ? Colors.red.withOpacity(0.08) : null),
                              child: ListTile(
                                dense: true,
                                
                                leading: Stack(
                                  children: [
                                    CircleAvatar(
                                      backgroundColor: !c.isActive ? Colors.grey : (overLimit ? Colors.red.shade700 : theme.colorScheme.primary),
                                      child: Text(c.name.characters.first, style: const TextStyle(color: Colors.white)),
                                    ),
                                    if (!c.isActive)
                                      Positioned(
                                        bottom: 0, right: 0,
                                        child: Container(
                                          padding: const EdgeInsets.all(2),
                                          decoration: BoxDecoration(color: Colors.orange, shape: BoxShape.circle, border: Border.all(color: theme.colorScheme.surface, width: 1.5)),
                                          child: const Icon(Icons.block, size: 10, color: Colors.white),
                                        ),
                                      ),
                                    if (c.isActive && overLimit)
                                      Positioned(
                                        bottom: 0, right: 0,
                                        child: Container(
                                          padding: const EdgeInsets.all(2),
                                          decoration: BoxDecoration(color: Colors.red.shade700, shape: BoxShape.circle, border: Border.all(color: theme.colorScheme.surface, width: 1.5)),
                                          child: const Icon(Icons.warning_amber, size: 10, color: Colors.white),
                                        ),
                                      ),
                                  ],
                                ),
                                title: Row(
                                  children: [
                                    Expanded(child: Text(c.name, style: TextStyle(fontWeight: FontWeight.bold, color: c.isActive ? null : Colors.grey))),
                                    if (c.isActive && overLimit)
                                      Container(padding: const EdgeInsets.all(2), decoration: BoxDecoration(color: Colors.red.withOpacity(0.15), shape: BoxShape.circle), child: const Icon(Icons.warning_amber, color: Colors.red, size: 14)),
                                    if (!c.isActive)
                                      Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), decoration: BoxDecoration(color: Colors.orange.withOpacity(0.2), borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.orange.withOpacity(0.5), width: 0.5)), child: const Text('موقوف', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.orange))),
                                  ],
                                ),
                                subtitle: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.primary.withOpacity(0.12),
                                        borderRadius: BorderRadius.circular(7),
                                        border: Border.all(color: theme.colorScheme.primary.withOpacity(0.35), width: 0.6),
                                      ),
                                      child: Text(
                                        AccountType.labelsAr[c.accountType] ?? '',
                                        style: TextStyle(fontSize: 10, color: c.isActive ? theme.colorScheme.primary : Colors.grey, fontWeight: FontWeight.w600),
                                      ),
                                    ),
                                    if (c.maxBalance != null && c.maxBalance! > 0) ...[
                                      const SizedBox(width: 5),
                                      Builder(builder: (_) {
                                        final ratio = bal / c.maxBalance!;
                                        final limitColor = ratio < 0.5
                                            ? (theme.brightness == Brightness.dark ? Colors.green.shade300 : Colors.green.shade700)
                                            : ratio < 0.8
                                                ? (theme.brightness == Brightness.dark ? Colors.amber.shade300 : Colors.amber.shade800)
                                                : (theme.brightness == Brightness.dark ? Colors.red.shade300 : Colors.red.shade700);
                                        return Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: limitColor.withOpacity(0.15),
                                            borderRadius: BorderRadius.circular(7),
                                            border: Border.all(color: limitColor.withOpacity(0.5), width: 0.6),
                                          ),
                                          child: Text(
                                            'الحد: ${c.maxBalance!.toStringAsFixed(0)} ريال',
                                            style: TextStyle(fontSize: 10, color: limitColor, fontWeight: FontWeight.bold),
                                          ),
                                        );
                                      }),
                                    ],
                                  ],
                                ),
                                trailing: Transform.translate(
                                  offset: const Offset(0, -3),
                                  child: Text('${bal.toStringAsFixed(0)} ريال', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: c.isActive ? textColor : Colors.grey)),
                                ),
                                onTap: () async {
                                  await Navigator.push(context, MaterialPageRoute(builder: (_) => CustomerScreen(customer: c)));
                                  _refresh();
                                },
                                onLongPress: () => _showMenu(c),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
          ),
          if (_search.isEmpty && _availableLetters.isNotEmpty)
            LayoutBuilder(
              builder: (context, constraints) {
                final letters = _availableLetters;
                void selectAt(double y) {
                  if (letters.isEmpty || constraints.maxHeight <= 0) return;
                  final index = (y / constraints.maxHeight * letters.length)
                      .floor()
                      .clamp(0, letters.length - 1);
                  final letter = letters[index];
                  if (_selectedLetter != letter) _jumpToLetter(letter);
                }
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (details) => selectAt(details.localPosition.dy),
                  onVerticalDragStart: (details) => selectAt(details.localPosition.dy),
                  onVerticalDragUpdate: (details) => selectAt(details.localPosition.dy),
                  child: Container(
                    width: 28,
                    margin: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: letters.map((letter) => Expanded(
                        child: Center(
                          child: Text(
                            letter,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                              color: _selectedLetter == letter
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )).toList(),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

// تبويب العملاء v2: ربط صلاحيات المحاسب
// - add_customers       → زر "حساب" العائم
// - edit_customers      → تعديل بيانات عميل (من القائمة الطويلة)
// - delete_customers    → حذف عميل
// - toggle_customer_active → إيقاف/تفعيل الحساب
// - export_data         → تصدير Excel
// - add_transactions    → زر "عملية" و"تسجيل صوتي"
// - إخفاء عناصر القائمة الجانبية حسب الصلاحية
// - استدعاء PermissionCache.refresh() في initState
