import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class WhatsAppTemplateService {
  static const String syncKey = 'whatsapp_message_templates_v1';
  static const Map<String, String> fieldLabels = {
    'customerName': 'اسم العميل',
    'code': 'مرجع العملية',
    'type': 'نوع العملية',
    'amount': 'المبلغ',
    'items': 'البيان / الأصناف',
    'balance': 'وصف الرصيد ومبلغه',
    'date': 'تاريخ العملية',
    'accountant': 'اسم المحاسب',
  };

  static Map<String, dynamic> _template(String id, String name, String body, String style) => {
    'id': id, 'name': name, 'body': body, 'style': style,
    'fields': {for (final key in fieldLabels.keys) key: true},
  };

  static Map<String, dynamic> defaultConfiguration() => {
    'version': 4,
    'reminderBody': "╭━━━━━━━━━━━━━━━━━━╮\n✨ *تذكير لطيف بالرصيد* ✨\n╰━━━━━━━━━━━━━━━━━━╯\n\n👋🏼 السلام عليكم *{customerName}*،\n\nنود تذكيركم بكل ودّ بأن:\n💰 *{balanceLabel}: {balance} ريال*\n\nنقدّر ثقتكم ونسعد دائماً بخدمتكم.\n🌹 *شكراً لتعاملكم معنا* 🌹",
    'defaultId': 'majed_default',
    'templates': [
      _template('majed_default', 'بقالة الماجد - الافتراضي',
        '👋🏼 مرحباً {customerName}،\n'
        '📝 تم تسجيل عملية في حسابكم.\n'
        '📅 بتاريخ : {date}\n\n'
        '#️⃣ مرجع : {code}\n'
        '📋 النوع : {type}\n'
        '💰 المبلغ : {amount} ريال\n'
        '📃 البيان : {items}\n'
        '📊 {balanceLabel}: {balance} ريال\n'
        '👤 المحاسب: {accountant}\n\n'
        'شكراً لتعاملكم معنا.\n'
        '*بقالة الماجد*',
        'majed'),

      _template('formal', 'رسمي أنيق',
        'السلام عليكم {customerName}،\n\n'
        'يسعدنا إشعاركم بأنه تم تسجيل عملية جديدة في حسابكم.\n\n'
        'مرجع : {code}\nنوع العملية: {type}\n'
        'المبلغ: {amount} ريال\nالبيان: {items}\n'
        '{balanceLabel}: {balance} ريال\nالتاريخ: {date}\n'
        'المحاسب: {accountant}\n\nنشكركم على ثقتكم وتعاملكم معنا.',
        'formal'),
      _template('minimal', 'مختصر وعملي',
        'مرحباً {customerName} 👋\n\nتم تسجيل {type} بقيمة {amount} ريال.\n'
        'البيان: {items}\n{balanceLabel}: {balance} ريال\n'
        'مرجع : {code}\n\nشكراً لكم.',
        'minimal'),
      _template('detailed', 'تفصيلي مميز',
        '╭─ إشعار حركة حساب ─╮\nالعميل: {customerName}\n'
        'مرجع : {code}\nالحركة: {type}\nالقيمة: {amount} ريال\n'
        'التفاصيل: {items}\n{balanceLabel}: {balance} ريال\n'
        'التاريخ: {date}\nالمسؤول: {accountant}\n'
        '╰────────────────╯\nتم إنشاء هذا الإشعار آلياً، مع خالص التقدير.',
        'detailed'),
    ],
  };

  static Future<Map<String, dynamic>> loadConfiguration() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(syncKey);
    if (raw == null || raw.trim().isEmpty) return defaultConfiguration();
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic> && decoded['templates'] is List &&
          (decoded['templates'] as List).isNotEmpty) {
        final normalized = _normalize(decoded);
        final prefsVersion = (decoded['version'] as num?)?.toInt() ?? 1;
        if (prefsVersion < 2) {
          final templates = (normalized['templates'] as List).cast<Map<String, dynamic>>();
          if (!templates.any((t) => t['id'] == 'majed_default')) {
            templates.insert(0, (defaultConfiguration()['templates'] as List)
                .cast<Map<String, dynamic>>().first);
          }
          normalized['templates'] = templates;
          normalized['defaultId'] = 'majed_default';
        }
        if (prefsVersion < 3) {
          normalized['version'] = 3;
          await prefs.setString(syncKey, jsonEncode(normalized));
        }
        if (prefsVersion < 4) {
          final templates = (normalized['templates'] as List).cast<Map<String, dynamic>>();
          for (final template in templates) {
            if (template['id'] == 'majed_default' && template['body'] == _legacyMajedDefaultBody()) {
              template['body'] = _newMajedDefaultBody();
            }
          }
          normalized['version'] = 4;
          await prefs.setString(syncKey, jsonEncode(normalized));
        }
        return normalized;
      }
    } catch (_) {}
    return defaultConfiguration();
  }

  static Map<String, dynamic> _normalize(Map<String, dynamic> source) {
    final fallback = defaultConfiguration();
    final list = (source['templates'] as List? ?? []).whereType<Map>().map((raw) {
      final t = Map<String, dynamic>.from(raw);
      final fields = t['fields'] is Map
          ? Map<String, dynamic>.from(t['fields'] as Map)
          : <String, dynamic>{};
      for (final key in fieldLabels.keys) { fields.putIfAbsent(key, () => true); }
      t['fields'] = fields;
      t['id'] = (t['id'] ?? '').toString();
      t['name'] = (t['name'] ?? 'نموذج').toString();
      t['body'] = (t['body'] ?? '').toString();
      return t;
    }).where((t) => (t['id'] as String).isNotEmpty && (t['body'] as String).isNotEmpty).toList();
    if (list.isEmpty) return fallback;
    final sourceVersion = (source['version'] as num?)?.toInt() ?? 1;
    if (sourceVersion < 2) {
      final brandedDefault = (fallback['templates'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((t) => t['id'] == 'majed_default');
      if (!list.any((t) => t['id'] == 'majed_default')) {
        list.insert(0, Map<String, dynamic>.from(brandedDefault));
      }
    }
    final wanted = sourceVersion < 2
        ? 'majed_default'
        : (source['defaultId'] ?? '').toString();
    return {
      'version': 4,
      'reminderBody': (source['reminderBody'] ?? fallback['reminderBody']).toString(),
      'defaultId': list.any((t) => t['id'] == wanted) ? wanted : list.first['id'],
      'templates': list,
    };
  }

  static String _legacyMajedDefaultBody() => [
    r'👋🏼 مرحباً {customerName}،\n',
    r'📝 تم تسجيل عملية في حسابكم.\n',
    r'📅 بتاريخ : {date}\n\n',
    r'#️⃣ رقم : {code}\n',
    r'📋 النوع : {type}\n',
    r'💰 المبلغ : {amount} ريال\n',
    r'📃 البيان : {items}\n',
    r'📊 {balanceLabel}: {balance} ريال\n',
    r'👤 المحاسب: {accountant}\n\n',
    r'شكراً لتعاملكم معنا.\n',
    r'*بقالة الماجد*',
  ].join();

  static String _newMajedDefaultBody() => [
    '👋🏼 مرحباً {customerName}،\n',
    '📝 تم تسجيل عملية في حسابكم.\n',
    '📅 بتاريخ : {date}\n\n',
    '#️⃣ مرجع : {code}\n',
    '📋 النوع : {type}\n',
    '💰 المبلغ : {amount} ريال\n',
    '📃 البيان : {items}\n',
    '📊 {balanceLabel}: {balance} ريال\n',
    '👤 المحاسب: {accountant}\n\n',
    'شكراً لتعاملكم معنا.\n',
    '*بقالة الماجد*',
  ].join();

  static String _normalizeLineBreaks(String value) => value
      .replaceAll(RegExp(r'\\+n'), '\n')
      .replaceAll(RegExp(r'\\+r'), '')
      .replaceAll(r'\*', '*');

  static String defaultReminderBody() => "╭━━━━━━━━━━━━━━━━━━╮\n✨ *تذكير لطيف بالرصيد* ✨\n╰━━━━━━━━━━━━━━━━━━╯\n\n👋🏼 السلام عليكم *{customerName}*،\n\nنود تذكيركم بكل ودّ بأن:\n💰 *{balanceLabel}: {balance} ريال*\n\nنقدّر ثقتكم ونسعد دائماً بخدمتكم.\n🌹 *شكراً لتعاملكم معنا* 🌹";

  static Future<String> renderReminder({
    required String customerName,
    required double balance,
  }) async {
    final config = await loadConfiguration();
    final body = _normalizeLineBreaks(
      (config['reminderBody'] ?? defaultReminderBody()).toString(),
    );
    final values = <String, String>{
      'customerName': customerName.trim(),
      'balance': balance.abs().toStringAsFixed(0),
      'balanceLabel': balance > 0
          ? 'الرصيد المتبقي عليكم'
          : balance < 0
              ? 'الرصيد المتبقي لكم'
              : 'الرصيد المتبقي متعادل',
    };
    return body.replaceAllMapped(
      RegExp(r'\{([a-zA-Z]+)\}'),
      (match) => values[match.group(1)] ?? '',
    ).trim();
  }

  static Future<void> saveConfiguration(Map<String, dynamic> value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(syncKey, jsonEncode(_normalize(value)));
  }

  static Future<String> getSerializedConfiguration() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(syncKey) ?? jsonEncode(defaultConfiguration());
  }

  static Future<void> importSerializedConfiguration(String value) async {
    final decoded = jsonDecode(value);
    if (decoded is Map<String, dynamic>) await saveConfiguration(decoded);
  }

  static Future<String> renderMessage({
    required String customerName,
    required String type,
    required double amount,
    required double newBalance,
    String? code,
    String? items,
    String? accountant,
    String? createdAt,
  }) async {
    final config = await loadConfiguration();
    final templates = (config['templates'] as List).cast<Map<String, dynamic>>();
    final template = templates.firstWhere(
      (t) => t['id'] == config['defaultId'], orElse: () => templates.first);
    final fields = Map<String, dynamic>.from(template['fields'] as Map);
    final body = _normalizeLineBreaks(template['body'] as String);
    final values = <String, String>{
      'customerName': customerName.trim(),
      'code': (code ?? '').trim().isEmpty ? 'غير متوفر' : code!.trim(),
      'type': _typeLabel(type, items),
      'amount': amount.toStringAsFixed(0),
      'items': (items ?? '').trim().isEmpty ? '—' : items!.trim(),
      'balance': (template['body'] as String).contains('{balanceLabel}')
          ? newBalance.abs().toStringAsFixed(0)
          : newBalance.toStringAsFixed(0),
      'balanceLabel': _balanceLabel(type, newBalance),
      'date': _formatDate(createdAt),
      'accountant': (accountant ?? '').trim().isEmpty ? '—' : accountant!.trim(),
    };
    final token = RegExp(r'\{([a-zA-Z]+)\}');
    final output = <String>[];
    for (final line in body.split('\n')) {
      final matches = token.allMatches(line).toList();
      if (matches.any((m) => fields[_fieldForToken(m.group(1)!)] == false)) continue;
      var rendered = line;
      for (final m in matches.reversed) {
        final key = m.group(1)!;
        rendered = rendered.replaceRange(m.start, m.end, values[key] ?? '');
      }
      output.add(rendered);
    }
    return output.join('\n').trim();
  }

  static String _fieldForToken(String token) =>
      token == 'balanceLabel' ? 'balance' : token;

  static String _balanceLabel(String type, double balance) {
    if (balance == 0) {
      return type == 'debt' ? 'الإجمالي متعادل' : 'المتبقي متعادل';
    }
    final suffix = balance > 0 ? 'عليكم' : 'لكم';
    if (type == 'debt') return 'الإجمالي $suffix';
    return 'المتبقي $suffix';
  }

  static String _typeLabel(String type, String? items) {
    if ((items ?? '').trim().startsWith('مرتجع')) return 'مرتجع';
    switch (type) {
      case 'debt': return 'دين جديد';
      case 'payment': return 'سداد';
      case 'return': return 'مرتجع';
      default: return 'عملية';
    }
  }

  static String _formatDate(String? value) {
    final date = DateTime.tryParse(value ?? '') ?? DateTime.now();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    return '$day/$month/' + date.year.toString();
  }
}