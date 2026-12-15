import 'package:flutter/material.dart';
import '../services/whatsapp_template_service.dart';
import '../services/sync_service.dart';

class WhatsAppTemplatesScreen extends StatefulWidget {
  const WhatsAppTemplatesScreen({super.key});
  @override
  State<WhatsAppTemplatesScreen> createState() => _WhatsAppTemplatesScreenState();
}

class _WhatsAppTemplatesScreenState extends State<WhatsAppTemplatesScreen> {
  Map<String, dynamic> _config = {};
  bool _loading = true;
  bool _saving = false;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    final value = await WhatsAppTemplateService.loadConfiguration();
    if (!mounted) return;
    setState(() { _config = value; _loading = false; });
  }

  List<Map<String, dynamic>> get _templates =>
      (_config['templates'] as List? ?? []).cast<Map<String, dynamic>>();

  Future<void> _save(Map<String, dynamic> value) async {
    setState(() => _saving = true);
    try {
      await WhatsAppTemplateService.saveConfiguration(value);
      await SyncService.notifySharedConfigurationChanged();
      if (!mounted) return;
      setState(() { _config = value; _saving = false; });
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('تم حفظ النماذج. ستتزامن مع أجهزة المحاسبين عند توفر الاتصال.'),
        backgroundColor: Color(0xFF168C4B),
      ));
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('تعذر الحفظ: $e')));
    }
  }

  Future<void> _edit({Map<String, dynamic>? existing}) async {
    final fields = Map<String, dynamic>.from(existing?['fields'] as Map? ??
      {for (final key in WhatsAppTemplateService.fieldLabels.keys) key: true});
    final name = TextEditingController(text: existing?['name']?.toString() ?? '');
    final body = TextEditingController(text: existing?['body']?.toString() ??
      'السلام عليكم {customerName}،\nتم تسجيل {type} بقيمة {amount} ريال.\n'
      'البيان: {items}\nالرصيد الحالي: {balance} ريال\nرقم العملية: {code}\nشكراً لكم.');
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) =>
        Directionality(textDirection: TextDirection.rtl, child: AlertDialog(
          title: Text(existing == null ? 'إنشاء نموذج جديد' : 'تعديل النموذج'),
          content: SizedBox(width: 520, child: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(controller: name, decoration: const InputDecoration(
                labelText: 'اسم النموذج', prefixIcon: Icon(Icons.edit_note), border: OutlineInputBorder())),
              const SizedBox(height: 12),
              const Text('محتوى الرسالة', style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              TextField(controller: body, minLines: 7, maxLines: 12,
                decoration: const InputDecoration(border: OutlineInputBorder(), alignLabelWithHint: true)),
              const SizedBox(height: 8),
              const Text('المتغيرات: {customerName} {code} {type} {amount} {items} {balanceLabel} {balance} {date} {accountant}',
                style: TextStyle(fontSize: 11, color: Colors.grey)),
              const Divider(height: 24),
              const Text('البيانات التي تظهر للعميل', style: TextStyle(fontWeight: FontWeight.bold)),
              ...WhatsAppTemplateService.fieldLabels.entries.map((entry) =>
                CheckboxListTile(
                  dense: true, contentPadding: EdgeInsets.zero,
                  value: fields[entry.key] != false,
                  title: Text(entry.value, style: const TextStyle(fontSize: 13)),
                  onChanged: (v) => setDialog(() => fields[entry.key] = v ?? false),
                )),
            ],
          ))),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            FilledButton.icon(onPressed: () {
              if (name.text.trim().isEmpty || body.text.trim().isEmpty) return;
              Navigator.pop(ctx, {
                'id': existing?['id'] ?? DateTime.now().microsecondsSinceEpoch.toString(),
                'name': name.text.trim(), 'body': body.text.trim(),
                'style': existing?['style'] ?? 'custom', 'fields': fields,
              });
            }, icon: const Icon(Icons.save), label: const Text('حفظ النموذج')),
          ],
        ))),
    );
    name.dispose(); body.dispose();
    if (result == null) return;
    final next = Map<String, dynamic>.from(_config);
    final list = List<Map<String, dynamic>>.from(_templates);
    final index = list.indexWhere((t) => t['id'] == result['id']);
    if (index < 0) list.add(result); else list[index] = result;
    next['templates'] = list;
    next.putIfAbsent('defaultId', () => result['id']);
    await _save(next);
  }

  Future<void> _editReminder() async {
    final body = TextEditingController(
      text: (_config['reminderBody'] ?? WhatsAppTemplateService.defaultReminderBody()).toString(),
    );
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('تعديل نموذج تذكير الرصيد'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('اكتب رسالة التذكير كما تريد أن تظهر في واتساب.'),
                  const SizedBox(height: 10),
                  TextField(
                    controller: body,
                    minLines: 9,
                    maxLines: 16,
                    decoration: const InputDecoration(
                      border: OutlineInputBorder(),
                      alignLabelWithHint: true,
                      labelText: 'نص رسالة التذكير',
                    ),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    'المتغيرات المتاحة: {customerName} و {balance} و {balanceLabel}. '
                    'لجعل النص عريضاً في واتساب ضع نجمة حوله مثل *العنوان*.',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
            FilledButton.icon(
              onPressed: () {
                if (body.text.trim().isNotEmpty) Navigator.pop(ctx, body.text.trim());
              },
              icon: const Icon(Icons.save),
              label: const Text('حفظ التذكير'),
            ),
          ],
        ),
      ),
    );
    final value = body.text;
    body.dispose();
    if (result == null) return;
    final next = Map<String, dynamic>.from(_config);
    next['reminderBody'] = result;
    await _save(next);
  }

  Future<void> _makeDefault(String id) async {
    final next = Map<String, dynamic>.from(_config);
    next['defaultId'] = id;
    await _save(next);
  }

  Future<void> _delete(String id) async {
    if (_templates.length < 2) return;
    final ok = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('حذف النموذج؟'),
      content: const Text('لن تتأثر الرسائل السابقة.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('حذف')),
      ],
    ));
    if (ok != true) return;
    final next = Map<String, dynamic>.from(_config);
    final list = _templates.where((t) => t['id'] != id).toList();
    next['templates'] = list;
    if (next['defaultId'] == id) next['defaultId'] = list.first['id'];
    await _save(next);
  }

  String _preview(Map<String, dynamic> template) {
    final fields = Map<String, dynamic>.from(template['fields'] as Map);
    const sample = {
      'customerName':'أحمد محمد','code':'D-1024','type':'دين جديد',
      'amount':'15,000','items':'مواد غذائية','balance':'22,500','balanceLabel':'الرصيد المتبقي عليكم',
      'date':'14/12/2026','accountant':'المحاسب',
    };
    return (template['body'] as String).split('\n').where((line) {
      return !RegExp(r'\{([a-zA-Z]+)\}').allMatches(line)
        .any((m) => fields[m.group(1) == 'balanceLabel' ? 'balance' : m.group(1)] == false);
    }).map((line) => line.replaceAllMapped(
      RegExp(r'\{([a-zA-Z]+)\}'), (m) => sample[m.group(1)] ?? '',
    )).join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final active = _config['defaultId']?.toString();
    return Directionality(textDirection: TextDirection.rtl, child: Scaffold(
      appBar: AppBar(title: const Text('نماذج رسائل واتساب'),
        actions: [IconButton(onPressed: _saving ? null : () => _edit(),
          icon: const Icon(Icons.add_circle_outline), tooltip: 'نموذج جديد')]),
      body: _loading ? const Center(child: CircularProgressIndicator()) :
        ListView(padding: const EdgeInsets.all(14), children: [
          Container(padding: const EdgeInsets.all(17),
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF0C7B50), Color(0xFF20A66A)]),
              borderRadius: BorderRadius.circular(18)),
            child: const Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(Icons.chat_bubble_rounded, color: Colors.white, size: 25),
                SizedBox(width: 9),
                Text('رسائل احترافية لعملائك', style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
              ]),
              SizedBox(height: 8),
              Text('اختر تصميماً جاهزاً أو أنشئ نموذجك الخاص، وحدد التفاصيل التي تظهر للعميل. النموذج المعتمد ينتقل إلى أجهزة المحاسبين عبر المزامنة.',
                style: TextStyle(color: Colors.white, height: 1.5, fontSize: 12)),
            ])),
          const SizedBox(height: 16),
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(children: [
                    Icon(Icons.notifications_active_outlined, color: Color(0xFF168C4B)),
                    SizedBox(width: 9),
                    Expanded(child: Text('نموذج تذكير الرصيد', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15))),
                  ]),
                  const SizedBox(height: 8),
                  Text(
                    (_config['reminderBody'] ?? WhatsAppTemplateService.defaultReminderBody()).toString(),
                    maxLines: 7,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.tonalIcon(
                      onPressed: _saving ? null : _editReminder,
                      icon: const Icon(Icons.edit),
                      label: const Text('تعديل رسالة التذكير'),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          Row(children: [
            const Expanded(child: Text('النماذج المتاحة', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold))),
            Text(_templates.length.toString() + ' نماذج', style: const TextStyle(color: Colors.grey)),
          ]),
          const SizedBox(height: 8),
          ..._templates.map((t) {
            final selected = t['id'] == active;
            final style = t['style']?.toString();
            final icon = style == 'formal' ? Icons.workspace_premium_outlined :
              style == 'minimal' ? Icons.bolt_rounded :
              style == 'detailed' ? Icons.article_outlined : Icons.draw_outlined;
            return Card(
              elevation: selected ? 3 : 1,
              margin: const EdgeInsets.only(bottom: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16),
                side: BorderSide(color: selected ? const Color(0xFF168C4B) : Theme.of(context).dividerColor,
                  width: selected ? 1.6 : .7)),
              child: Padding(padding: const EdgeInsets.all(14), child: Column(
                crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Row(children: [
                    CircleAvatar(backgroundColor: const Color(0xFFE8F5E9),
                      child: Icon(icon, color: const Color(0xFF168C4B))),
                    const SizedBox(width: 10),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(t['name'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                      if (selected) const Text('النموذج المعتمد للإرسال',
                        style: TextStyle(color: Color(0xFF168C4B), fontSize: 11)),
                    ])),
                    PopupMenuButton<String>(onSelected: (v) {
                      if (v == 'edit') _edit(existing: t);
                      if (v == 'delete') _delete(t['id'].toString());
                    }, itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('تعديل')),
                      PopupMenuItem(value: 'delete', child: Text('حذف')),
                    ]),
                  ]),
                  const SizedBox(height: 12),
                  Container(width: double.infinity, padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface.withOpacity(.75),
                      borderRadius: BorderRadius.circular(12)),
                    child: Text(_preview(t), maxLines: 8, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12, height: 1.55))),
                  const SizedBox(height: 12),
                  SizedBox(width: double.infinity, child: selected
                    ? OutlinedButton.icon(onPressed: null, icon: const Icon(Icons.check_circle), label: const Text('معتمد حالياً'))
                    : FilledButton.tonalIcon(onPressed: _saving ? null : () => _makeDefault(t['id'].toString()),
                        icon: const Icon(Icons.verified_outlined), label: const Text('اعتماد هذا النموذج'))),
                ])),
            );
          }),
          if (_saving) const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())),
          const SizedBox(height: 8),
          const Row(children: [
            Icon(Icons.sync_rounded, size: 17, color: Colors.grey), SizedBox(width: 7),
            Expanded(child: Text('تُزامن النماذج مع المحاسبين عبر ملف المزامنة المشترك. عند انقطاع الاتصال تُحفظ التغييرات وتُرفع عند عودته.',
              style: TextStyle(fontSize: 11, color: Colors.grey, height: 1.4))),
          ]),
        ]),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _saving ? null : () => _edit(),
        icon: const Icon(Icons.add), label: const Text('نموذج جديد'),
        backgroundColor: const Color(0xFF168C4B), foregroundColor: Colors.white),
    ));
  }
}