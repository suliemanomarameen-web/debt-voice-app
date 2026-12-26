import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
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
import '../widgets/account_transfer_dialog.dart';
import '../widgets/account_transfer_icon.dart';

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
  bool _showQuickActions = true;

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

  Future<void> _showFiltersSheet() async {
    var status = _statusFilter;
    var type = _filterType;
    var balance = _balanceFilter;
    var limit = _limitFilter;
    var inactivity = _inactivityFilter;
    var sortMode = _sortMode;
    var descending = _sortDescending;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheetState) {
          final theme = Theme.of(sheetContext);
          Widget choice(String label, bool selected, VoidCallback onTap) {
            return ChoiceChip(
              label: Text(label),
              selected: selected,
              onSelected: (_) => setSheetState(onTap),
              showCheckmark: true,
            );
          }

          Widget section(String key, List<Widget> choices) {
            return Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Icon(_filterIcons[key], size: 20,
                        color: theme.colorScheme.primary),
                    const SizedBox(width: 8),
                    Text(_filterTitle(key),
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.bold,
                        )),
                  ]),
                  const SizedBox(height: 9),
                  Wrap(spacing: 8, runSpacing: 2, children: choices),
                ],
              ),
            );
          }

          return FractionallySizedBox(
            heightFactor: 0.9,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 12, 12, 8),
                  child: Row(children: [
                    Container(
                      width: 38, height: 4,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.onSurfaceVariant.withOpacity(.35),
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    const Spacer(),
                    Text('تصفية الحسابات',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        )),
                    const Spacer(),
                    IconButton(
                      tooltip: 'إغلاق',
                      onPressed: () => Navigator.pop(sheetContext),
                      icon: const Icon(Icons.close),
                    ),
                  ]),
                ),
                Divider(height: 1, color: theme.dividerColor),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(18, 18, 18, 12),
                    children: [
                      section('status', [
                        choice('كل الحالات', status == CustomerStatusFilter.all,
                            () => status = CustomerStatusFilter.all),
                        choice('الحسابات النشطة', status == CustomerStatusFilter.active,
                            () => status = CustomerStatusFilter.active),
                        choice('الحسابات الموقوفة', status == CustomerStatusFilter.inactive,
                            () => status = CustomerStatusFilter.inactive),
                      ]),
                      section('type', [
                        choice('كل التصنيفات', type == null, () => type = null),
                        ...AccountType.all.map((item) => choice(
                          AccountType.labelsAr[item] ?? item,
                          type == item,
                          () => type = item,
                        )),
                      ]),
                      section('balance', [
                        choice('كل الأرصدة', balance == 'all', () => balance = 'all'),
                        choice('عليه مبلغ', balance == 'debt', () => balance = 'debt'),
                        choice('له رصيد', balance == 'credit', () => balance = 'credit'),
                        choice('رصيد متعادل', balance == 'zero', () => balance = 'zero'),
                      ]),
                      section('limit', [
                        choice('كل الحالات', limit == 'all', () => limit = 'all'),
                        choice('تجاوز السقف', limit == 'exceeded', () => limit = 'exceeded'),
                        choice('اقترب من السقف', limit == 'near', () => limit = 'near'),
                        choice('ضمن السقف', limit == 'safe', () => limit = 'safe'),
                        choice('دون سقف ائتماني', limit == 'none', () => limit = 'none'),
                      ]),
                      section('activity', [
                        choice('كل الفترات', inactivity == 'all', () => inactivity = 'all'),
                        choice('لم يسجل حركة منذ 7 أيام', inactivity == '7', () => inactivity = '7'),
                        choice('لم يسجل حركة منذ 30 يوماً', inactivity == '30', () => inactivity = '30'),
                      ]),
                      section('sort', [
                        choice('الاسم: أ إلى ي', sortMode == 'name' && !descending,
                            () { sortMode = 'name'; descending = false; }),
                        choice('الاسم: ي إلى أ', sortMode == 'name' && descending,
                            () { sortMode = 'name'; descending = true; }),
                        choice('المبلغ: الأعلى أولاً', sortMode == 'amount' && descending,
                            () { sortMode = 'amount'; descending = true; }),
                        choice('المبلغ: الأقل أولاً', sortMode == 'amount' && !descending,
                            () { sortMode = 'amount'; descending = false; }),
                        choice('النشاط: الأحدث أولاً', sortMode == 'activity' && descending,
                            () { sortMode = 'activity'; descending = true; }),
                        choice('النشاط: الأقدم أولاً', sortMode == 'activity' && !descending,
                            () { sortMode = 'activity'; descending = false; }),
                      ]),
                      OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(sheetContext);
                          _customizeFilterTitles();
                        },
                        icon: const Icon(Icons.edit_outlined),
                        label: const Text('تخصيص أسماء مجموعات الفلاتر'),
                      ),
                    ],
                  ),
                ),
                Divider(height: 1, color: theme.dividerColor),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                  child: Row(children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          setSheetState(() {
                            status = CustomerStatusFilter.all;
                            type = null;
                            balance = 'all';
                            limit = 'all';
                            inactivity = 'all';
                            sortMode = 'name';
                            descending = false;
                          });
                        },
                        child: const Text('إعادة ضبط'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: FilledButton.icon(
                        onPressed: () {
                          setState(() {
                            _statusFilter = status;
                            _filterType = type;
                            _balanceFilter = balance;
                            _limitFilter = limit;
                            _inactivityFilter = inactivity;
                            _sortMode = sortMode;
                            _sortDescending = descending;
                            _selectedLetter = null;
                            _applyFilters();
                          });
                          Navigator.pop(sheetContext);
                        },
                        icon: const Icon(Icons.check),
                        label: const Text('تطبيق الفلاتر'),
                      ),
                    ),
                  ]),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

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
              IconButton(
                tooltip: 'فلاتر الحسابات والترتيب',
                icon: Icon(
                  Icons.tune_rounded,
                  color: (_statusFilter != CustomerStatusFilter.all ||
                          _filterType != null ||
                          _hasExtraFilters ||
                          _sortMode != 'name')
                      ? theme.colorScheme.primary
                      : null,
                ),
                onPressed: _showFiltersSheet,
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
      floatingActionButton: AnimatedSlide(
        offset: _showQuickActions ? Offset.zero : const Offset(0, 1.5),
        duration: const Duration(milliseconds: 220),
        child: AnimatedOpacity(
          opacity: _showQuickActions ? 1 : 0,
          duration: const Duration(milliseconds: 180),
          child: IgnorePointer(
            ignoring: !_showQuickActions,
            child: Column(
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
              if (PermissionCache.has('add_transactions')) ...[
                FloatingActionButton(
                  heroTag: 'transfer_customers',
                  onPressed: () async {
                    final changed = await AccountTransferDialog.show(context);
                    if (changed == true) _refresh();
                  },
                  backgroundColor: Colors.deepPurple,
                  foregroundColor: Colors.white,
                  tooltip: 'تحويل',
                  child: const AccountTransferIcon(size: 30),
                ),
                const SizedBox(width: 10),
              ],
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
    ),
  ),
),
      body: NotificationListener<UserScrollNotification>(
        onNotification: (notification) {
          if (notification.direction == ScrollDirection.reverse &&
              _showQuickActions) {
            setState(() => _showQuickActions = false);
          } else if (notification.direction == ScrollDirection.forward &&
              !_showQuickActions) {
            setState(() => _showQuickActions = true);
          }
          return false;
        },
        child: Row(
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
                      itemExtent: 60,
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
                                visualDensity: const VisualDensity(horizontal: -2, vertical: -3),
                                minVerticalPadding: 0,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 0),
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
                                    Expanded(
                                      child: Text(
                                        c.name,
                                        maxLines: 2,
                                        softWrap: true,
                                        overflow: TextOverflow.clip,
                                        textAlign: TextAlign.right,
                                        style: TextStyle(fontSize: 14, height: 1.15, fontWeight: FontWeight.bold, color: c.isActive ? null : Colors.grey),
                                      ),
                                    ),
                                    if (c.isActive && overLimit)
                                      Container(padding: const EdgeInsets.all(2), decoration: BoxDecoration(color: Colors.red.withOpacity(0.15), shape: BoxShape.circle), child: const Icon(Icons.warning_amber, color: Colors.red, size: 14)),
                                    if (!c.isActive)
                                      Container(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2), decoration: BoxDecoration(color: Colors.orange.withOpacity(0.2), borderRadius: BorderRadius.circular(6), border: Border.all(color: Colors.orange.withOpacity(0.5), width: 0.5)), child: const Text('موقوف', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.orange))),
                                  ],
                                ),
                                trailing: SizedBox(
                                  width: 132,
                                  child: Transform.translate(
                                    offset: const Offset(-8, 0),
                                    child: Column(
                                      mainAxisAlignment: MainAxisAlignment.center,
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Align(
                                          alignment: Alignment.centerLeft,
                                          child: FittedBox(
                                            fit: BoxFit.scaleDown,
                                            alignment: Alignment.centerLeft,
                                            child: Text('${bal.toStringAsFixed(0)} ريال', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: c.isActive ? textColor : Colors.grey)),
                                          ),
                                        ),
                                        Padding(
                                            padding: const EdgeInsets.only(top: 10),
                                            child: Wrap(
                                              alignment: WrapAlignment.start,
                                              spacing: 4,
                                              runSpacing: 2,
                                              children: [
                                                if (c.maxBalance != null && c.maxBalance! > 0)
                                                  Builder(builder: (_) {
                                                    final ratio = bal / c.maxBalance!;
                                                    final limitColor = ratio < 0.5
                                                        ? (theme.brightness == Brightness.dark ? Colors.green.shade300 : Colors.green.shade700)
                                                        : ratio < 0.8
                                                            ? (theme.brightness == Brightness.dark ? Colors.amber.shade300 : Colors.amber.shade800)
                                                            : (theme.brightness == Brightness.dark ? Colors.red.shade300 : Colors.red.shade700);
                                                    return Container(
                                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                      decoration: BoxDecoration(color: limitColor.withOpacity(0.15), borderRadius: BorderRadius.circular(7), border: Border.all(color: limitColor.withOpacity(0.5), width: 0.6)),
                                                      child: Text('الحد: ${c.maxBalance!.toStringAsFixed(0)}', maxLines: 1, style: TextStyle(fontSize: 9, color: limitColor, fontWeight: FontWeight.bold)),
                                                    );
                                                  }),
                                                Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                                    decoration: BoxDecoration(color: theme.colorScheme.primary.withOpacity(0.12), borderRadius: BorderRadius.circular(7), border: Border.all(color: theme.colorScheme.primary.withOpacity(0.35), width: 0.6)),
                                                    child: Text(AccountType.labelsAr[c.accountType] ?? 'عميل', maxLines: 1, style: TextStyle(fontSize: 9, color: c.isActive ? theme.colorScheme.primary : Colors.grey, fontWeight: FontWeight.w600)),
                                                  ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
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
                      mainAxisAlignment: MainAxisAlignment.start,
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

// Customer filters use a grouped bottom sheet.

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// Account card typography: names use the same fixed size and wrap to two lines.

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT

// ONE_TIME_EXPERIMENTAL_APK_ARTIFACT
