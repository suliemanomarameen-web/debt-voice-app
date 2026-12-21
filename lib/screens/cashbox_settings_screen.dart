import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../services/cashbox_service.dart';
import '../services/device_service.dart';
import '../services/sync_service.dart';

class CashboxSettingsScreen extends StatefulWidget {
  const CashboxSettingsScreen({super.key});

  @override
  State<CashboxSettingsScreen> createState() => _CashboxSettingsScreenState();
}

class _CashboxSettingsScreenState extends State<CashboxSettingsScreen> {
  bool _loading = true;
  bool _enabled = false;
  bool _isPrimary = false;
  List<Map<String, dynamic>> _boxes = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final primary = await DeviceService.isPrimaryDevice();
    final enabled = await CashboxService.isEnabled();
    final boxes = await CashboxService.getCashboxes();
    if (!mounted) return;
    setState(() {
      _isPrimary = primary;
      _enabled = enabled;
      _boxes = boxes;
      _loading = false;
    });
  }

  Future<void> _toggle(bool value) async {
    await CashboxService.setEnabled(value);
    await SyncService.notifySharedConfigurationChanged();
    await _load();
  }

  Future<void> _edit([Map<String, dynamic>? box]) async {
    final name = TextEditingController(
        text: box?['name'] as String? ?? '');
    List<String> keywords(String key) {
      final raw = box?[key] as String? ?? '[]';
      try {
        return (raw as String)
            .replaceAll('[', '')
            .replaceAll(']', '')
            .replaceAll('"', '')
            .split(',')
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
      } catch (_) {
        return [];
      }
    }

    final debt = TextEditingController(text: keywords('debt_keywords').join('، '));
    final payment = TextEditingController(text: keywords('payment_keywords').join('، '));
    final returns = TextEditingController(text: keywords('return_keywords').join('، '));
    var color = (box?['color'] as int?) ?? 0xFF4CAF50;

    List<String> split(TextEditingController c) => c.text
        .split(RegExp(r'[،,\n]'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: Text(box == null ? 'إضافة صندوق' : 'تعديل الصندوق'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: name,
                    decoration: const InputDecoration(labelText: 'اسم الصندوق'),
                  ),
                  const SizedBox(height: 10),
                  const Align(
                    alignment: Alignment.centerRight,
                    child: Text('لون الصندوق'),
                  ),
                  Wrap(
                    spacing: 8,
                    children: const [
                      0xFF4CAF50, 0xFF2196F3, 0xFFFF9800,
                      0xFF9C27B0, 0xFFF44336, 0xFF607D8B,
                    ].map((value) => value).map((value) => ChoiceChip(
                      label: const Text(' '),
                      selected: color == value,
                      onSelected: (_) => setDialogState(() => color = value),
                      backgroundColor: Color(value),
                      selectedColor: Color(value),
                    )).toList(),
                  ),
                  TextField(
                    controller: debt,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'كلمات الدين',
                      hintText: 'مثال: رصيد، باقة',
                    ),
                  ),
                  TextField(
                    controller: payment,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'كلمات السداد',
                      hintText: 'مثال: سداد رصيد، نقد رصيد',
                    ),
                  ),
                  TextField(
                    controller: returns,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'كلمات المرتجع',
                      hintText: 'مثال: مرتجع رصيد',
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حفظ'),
              ),
            ],
          ),
        ),
      ),
    );

    if (saved == true && name.text.trim().isNotEmpty) {
      final id = box?['cashbox_id'] as String? ?? 'cashbox_${const Uuid().v4()}';
      await CashboxService.saveCashbox(
        id: id,
        name: name.text,
        color: color,
        sortOrder: (box?['sort_order'] as int?) ?? _boxes.length,
        isEnabled: (box?['is_enabled'] as int? ?? 1) == 1,
        debtKeywords: split(debt),
        paymentKeywords: split(payment),
        returnKeywords: split(returns),
      );
      await SyncService.notifySharedConfigurationChanged();
      await _load();
    }
    name.dispose();
    debt.dispose();
    payment.dispose();
    returns.dispose();
  }

  Future<void> _toggleBox(Map<String, dynamic> box, bool value) async {
    await CashboxService.saveCashbox(
      id: box['cashbox_id'] as String,
      name: box['name'] as String,
      color: box['color'] as int,
      sortOrder: box['sort_order'] as int,
      isEnabled: value,
      debtKeywords: _readKeywords(box['debt_keywords']),
      paymentKeywords: _readKeywords(box['payment_keywords']),
      returnKeywords: _readKeywords(box['return_keywords']),
    );
    await SyncService.notifySharedConfigurationChanged();
    await _load();
  }

  List<String> _readKeywords(dynamic raw) {
    try {
      return (raw as String)
          .replaceAll('[', '')
          .replaceAll(']', '')
          .replaceAll('"', '')
          .split(',')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
    } catch (_) {
      return [];
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('إدارة الصناديق')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(12),
                children: [
                  SwitchListTile(
                    value: _enabled,
                    onChanged: _isPrimary ? _toggle : null,
                    title: const Text('تفعيل نظام الصناديق'),
                    subtitle: const Text(
                      'عند الإيقاف تعود العمليات الجديدة للنظام المعتاد دون حذف بيانات الصناديق.',
                    ),
                  ),
                  if (!_isPrimary)
                    const ListTile(
                      leading: Icon(Icons.lock_outline),
                      title: Text('إدارة الصناديق متاحة للمحاسب الأساسي فقط'),
                    ),
                  const Divider(),
                  ..._boxes.map((box) => Card(
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: Color(box['color'] as int),
                          ),
                          title: Text(box['name'] as String),
                          subtitle: Text(
                            'دين: ${_readKeywords(box['debt_keywords']).length} • '
                            'سداد: ${_readKeywords(box['payment_keywords']).length} • '
                            'مرتجع: ${_readKeywords(box['return_keywords']).length}',
                          ),
                          trailing: _isPrimary
                              ? Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Switch(
                                      value: (box['is_enabled'] as int) == 1,
                                      onChanged: (v) => _toggleBox(box, v),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.edit),
                                      onPressed: () => _edit(box),
                                    ),
                                  ],
                                )
                              : null,
                        ),
                      )),
                  if (_isPrimary)
                    FilledButton.icon(
                      onPressed: () => _edit(),
                      icon: const Icon(Icons.add),
                      label: const Text('إضافة صندوق'),
                    ),
                ],
              ),
      ),
    );
  }
}
