import 'dart:convert';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ذاكرة الأساليب الصوتية المعتمدة. تحفظ معرف وظيفة مسموحاً به فقط.
class VoiceLearningResponse {
  final String? prompt;
  final String? message;
  final String? actionId;
  const VoiceLearningResponse({this.prompt, this.message, this.actionId});
}

class VoiceLearningService {
  static const String _storageKey = 'voice_learning_skills_v1';
  static String? _teachingStep;
  static String? _pendingPhrase;
  static String? _pendingAction;

  static const Map<String, List<String>> _builtInAliases = {
    'theme_dark': ['حول التطبيق الى الوضع الليلي', 'حول الثيم الى الوضع الليلي', 'غير ثيم التطبيق الى الوضع الليلي', 'اجعل التطبيق داكنا', 'اجعل الشاشة داكنة', 'الوضع المظلم', 'فعل الوضع الليلي'],
    'theme_light': ['حول التطبيق الى الوضع النهاري', 'حول الثيم الى الوضع النهاري', 'غير ثيم التطبيق الى الوضع النهاري', 'اجعل التطبيق فاتحا', 'اجعل الشاشة فاتحة', 'الوضع الفاتح', 'فعل الوضع النهاري'],
    'open_advanced_settings': ['افتح الاعدادات المتقدمة', 'اذهب الى الاعدادات المتقدمة', 'افتح اعدادات المطور', 'افتح خيارات المطور', 'افتح مركز التحكم المتقدم'],
    'tab_debts': ['افتح دفتر الديون', 'افتح تبويب الديون', 'اذهب الى الديون'],
    'tab_customers': ['افتح العملاء', 'افتح الحسابات', 'اذهب الى الحسابات'],
    'tab_transactions': ['افتح العمليات', 'افتح سجل العمليات', 'اذهب الى العمليات'],
    'tab_logs': ['افتح السجل', 'افتح سجل النشاط', 'اذهب الى السجل'],
    'tab_settings': ['افتح الاعدادات الاساسية', 'افتح الاعدادات', 'اذهب الى الاعدادات'],
    'stats': ['افتح التقارير', 'افتح الاحصائيات', 'اعرض الاحصائيات'],
  };

  static String _normalize(String value) => value.trim()
      .replaceAll(RegExp(r'[\u064B-\u065F\u0670ـ]'), '')
      .replaceAll('أ', 'ا').replaceAll('إ', 'ا').replaceAll('آ', 'ا')
      .replaceAll('ى', 'ي').replaceAll(RegExp(r'[؟?!،,.؛:]+'), '')
      .replaceAll(RegExp(r'\s+'), ' ').toLowerCase();

  static bool _isAllowed(String id) => _builtInAliases.containsKey(id);

  static Future<File> _learningFile() async {
    final directory = await getApplicationDocumentsDirectory();
    return File('${directory.path}/voice_learning.json');
  }

  static List<Map<String, String>> _decodeSkills(String raw) {
    try {
      final decoded = jsonDecode(raw);
      final list = decoded is Map ? decoded['skills'] : decoded;
      if (list is! List) return [];
      return list.whereType<Map>().map((e) => {
        'phrase': (e['phrase'] ?? '').toString(),
        'actionId': (e['actionId'] ?? '').toString(),
      }).where((e) => e['phrase']!.isNotEmpty && _isAllowed(e['actionId']!)).toList();
    } catch (_) { return []; }
  }

  static Future<List<Map<String, String>>> _load() async {
    try {
      final file = await _learningFile();
      if (await file.exists()) {
        return _decodeSkills(await file.readAsString());
      }
    } catch (_) {}
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_storageKey);
    return raw == null || raw.isEmpty ? [] : _decodeSkills(raw);
  }

  static Future<void> _save(List<Map<String, String>> skills) async {
    final payload = jsonEncode({'version': 1, 'skills': skills});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_storageKey, payload);
    try {
      final file = await _learningFile();
      await file.writeAsString(payload, flush: true);
    } catch (_) {
      // تبقى النسخة في SharedPreferences إذا تعذر الوصول إلى ملف المستندات.
    }
  }

  static Future<String> exportLearningFile() async {
    final payload = jsonEncode({'version': 1, 'skills': await _load()});
    final file = await _learningFile();
    await file.writeAsString(payload, flush: true);
    return payload;
  }

  static Future<String> shareLearningFile() async {
    await exportLearningFile();
    final file = await _learningFile();
    await Share.shareXFiles([XFile(file.path)], text: 'نسخة احتياطية من أساليب الحوار الصوتي');
    return 'تم تجهيز ملف التعلم للمشاركة أو الحفظ.';
  }

  static Future<String> importLearningFileFromPicker() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (picked == null || picked.files.single.path == null) {
      return 'تم إلغاء استيراد ملف التعلم.';
    }
    final file = File(picked.files.single.path!);
    await importLearningFile(await file.readAsString());
    return 'تم استيراد أساليب التعلم بنجاح.';
  }

  static Future<String> learningFilePath() async => (await _learningFile()).path;

  static Future<void> importLearningFile(String json) async {
    final decoded = jsonDecode(json);
    if (decoded is! Map || decoded['skills'] is! List) {
      throw const FormatException('ملف تعلم غير صالح');
    }
    final skills = (decoded['skills'] as List).whereType<Map>().map((e) => {
      'phrase': (e['phrase'] ?? '').toString().trim(),
      'actionId': (e['actionId'] ?? '').toString(),
    }).where((e) => e['phrase']!.isNotEmpty && _isAllowed(e['actionId']!)).toList();
    await _save(skills);
  }

  static Future<List<Map<String, String>>> listSkills() => _load();

  /// خريطة القدرات التي يمكن استدعاؤها بأمان من الحوار الصوتي.
  static List<Map<String, String>> listCapabilities() => const [
    {'id': 'tab_debts', 'label': 'دفتر الديون', 'group': 'التبويبات'},
    {'id': 'tab_customers', 'label': 'الحسابات والعملاء', 'group': 'التبويبات'},
    {'id': 'tab_transactions', 'label': 'العمليات', 'group': 'التبويبات'},
    {'id': 'tab_logs', 'label': 'السجل', 'group': 'التبويبات'},
    {'id': 'tab_settings', 'label': 'الإعدادات الأساسية', 'group': 'التبويبات'},
    {'id': 'open_advanced_settings', 'label': 'الإعدادات المتقدمة', 'group': 'الشاشات'},
    {'id': 'stats', 'label': 'التقارير والإحصائيات', 'group': 'الشاشات'},
    {'id': 'statement', 'label': 'كشف حساب عميل', 'group': 'العمليات'},
    {'id': 'print_statement', 'label': 'طباعة كشف حساب', 'group': 'العمليات'},
    {'id': 'send_statement', 'label': 'إرسال كشف حساب', 'group': 'العمليات'},
    {'id': 'search', 'label': 'البحث عن حساب', 'group': 'العمليات'},
    {'id': 'last_transaction', 'label': 'آخر عملية', 'group': 'العمليات'},
    {'id': 'add_account', 'label': 'إضافة حساب', 'group': 'العمليات'},
    {'id': 'debt', 'label': 'تسجيل دين', 'group': 'العمليات'},
    {'id': 'payment', 'label': 'تسجيل سداد', 'group': 'العمليات'},
    {'id': 'return', 'label': 'تسجيل مرتجع', 'group': 'العمليات'},
    {'id': 'theme_dark', 'label': 'الوضع الليلي', 'group': 'المظهر'},
    {'id': 'theme_light', 'label': 'الوضع النهاري', 'group': 'المظهر'},
    {'id': 'export_learning', 'label': 'تصدير ذاكرة التعلم', 'group': 'التعلم'},
    {'id': 'import_learning', 'label': 'استيراد ذاكرة التعلم', 'group': 'التعلم'},
  ];

  static Future<VoiceLearningResponse?> process(String text) async {
    final normalized = _normalize(text);
    if (normalized.isEmpty) return null;

    if (normalized.contains('صدر ملف التعلم') || normalized.contains('شارك ملف التعلم') ||
        normalized.contains('صدر ذاكرة التعلم')) {
      return VoiceLearningResponse(message: await shareLearningFile());
    }
    if (normalized.contains('استورد ملف التعلم') || normalized.contains('استيراد ذاكرة التعلم')) {
      return VoiceLearningResponse(message: await importLearningFileFromPicker());
    }
    if (normalized.contains('اعرض الاساليب') || normalized.contains('ما الاساليب التي علمتك')) {
      final skills = await _load();
      final message = skills.isEmpty
          ? 'لم تعلمني أي أساليب حتى الآن.'
          : 'الأساليب التي علمتني إياها: ' + skills.map((e) => e['phrase']).join('، ');
      return VoiceLearningResponse(message: message);
    }
    if (normalized.contains('ما الذي تستطيع فعله') || normalized.contains('ماذا تستطيع ان تفعل')) {
      final labels = listCapabilities().map((e) => e['label']).join('، ');
      return VoiceLearningResponse(message: 'أستطيع مساعدتك في: ' + labels + '. ويمكنك تعليمي عبارات جديدة للوظائف المتاحة.');
    }

    if (_teachingStep == 'phrase') {
      _pendingPhrase = text.trim();
      _teachingStep = 'action';
      return const VoiceLearningResponse(prompt: 'ما الوظيفة التي تريد تنفيذها عند سماع هذه العبارة؟ قل مثلاً: الوضع الليلي، أو الوضع النهاري، أو فتح الإعدادات المتقدمة.');
    }

    if (_teachingStep == 'action') {
      final action = _inferAction(normalized);
      if (action == null) {
        return const VoiceLearningResponse(prompt: 'لم أتعرف على وظيفة مسموح بها. قل: الوضع الليلي، أو الوضع النهاري، أو فتح الإعدادات المتقدمة.');
      }
      _teachingStep = 'confirm';
      return VoiceLearningResponse(prompt: 'سأحفظ العبارة «' + (_pendingPhrase ?? '') + '» لتنفيذ ' + _actionLabel(action) + '. هل تعتمدها؟ قل نعم أو لا.');
    }

    if (_teachingStep == 'confirm') {
      if (_isYes(normalized)) {
        final action = _pendingAction;
        if (action == null || _pendingPhrase == null) {
          _clearTeaching();
          return const VoiceLearningResponse(message: 'تعذر اعتماد الأسلوب. حاول تعليمه مرة أخرى.');
        }
        final skills = await _load();
        skills.removeWhere((e) => _normalize(e['phrase']!) == _normalize(_pendingPhrase!));
        skills.add({'phrase': _pendingPhrase!, 'actionId': action});
        await _save(skills);
        final phrase = _pendingPhrase!;
        _clearTeaching();
        return VoiceLearningResponse(message: 'تم اعتماد الأسلوب «' + phrase + '» وحفظه في ذاكرة التعلم.');
      }
      if (_isNo(normalized)) {
        _clearTeaching();
        return const VoiceLearningResponse(message: 'لم أعتمد الأسلوب. يمكنك تعليمي عبارة أخرى متى شئت.');
      }
      return const VoiceLearningResponse(prompt: 'هل توافق على اعتماد هذا الأسلوب؟ قل نعم أو لا.');
    }

    if (_isTeachCommand(normalized)) {
      _teachingStep = 'phrase';
      _pendingPhrase = null;
      _pendingAction = null;
      return const VoiceLearningResponse(prompt: 'حسناً، ما العبارة الصوتية التي تريد أن أتعلمها؟');
    }

    for (final skill in await _load()) {
      if (_normalize(skill['phrase']!) == normalized) {
        return VoiceLearningResponse(actionId: skill['actionId'], message: 'تم التعرف على الأسلوب الذي علمتني إياه.');
      }
    }
    for (final entry in _builtInAliases.entries) {
      if (entry.value.any((alias) => _normalize(alias) == normalized)) {
        return VoiceLearningResponse(actionId: entry.key);
      }
    }
    return null;
  }

  static void _clearTeaching() {
    _teachingStep = null;
    _pendingPhrase = null;
    _pendingAction = null;
  }

  static bool _isTeachCommand(String t) =>
      (t.contains('اسلوب') || t.contains('طريقه') || t.contains('امر جديد')) &&
      (t.contains('اضاف') || t.contains('علمني') || t.contains('تعليم'));
  static bool _isYes(String t) => ['نعم', 'ايوه', 'ايوا', 'موافق', 'اعتمد', 'صحيح'].contains(t);
  static bool _isNo(String t) => ['لا', 'الغاء', 'مش موافق', 'لا تعتمد'].contains(t);

  static String? _inferAction(String text) {
    final dark = text.contains('ليلي') || text.contains('مظلم') || text.contains('داكن');
    final light = text.contains('نهاري') || text.contains('فاتح');
    if (dark && light) return null;
    if (dark) return _pendingAction = 'theme_dark';
    if (light) return _pendingAction = 'theme_light';
    if (text.contains('متقدم') || text.contains('مطوري') || text.contains('المطور')) {
      return _pendingAction = 'open_advanced_settings';
    }
    if (text.contains('دفتر الديون') || text.contains('تبويب الديون')) return _pendingAction = 'tab_debts';
    if (text.contains('العملاء') || text.contains('الحسابات')) return _pendingAction = 'tab_customers';
    if (text.contains('العمليات')) return _pendingAction = 'tab_transactions';
    if (text.contains('السجل')) return _pendingAction = 'tab_logs';
    if (text.contains('الاعدادات الاساسيه') || text.contains('الاعدادات الاساسية') || text == 'الاعدادات') return _pendingAction = 'tab_settings';
    if (text.contains('التقارير') || text.contains('الاحصائيات')) return _pendingAction = 'stats';
    return null;
  }

  static String _actionLabel(String action) => {
    'theme_dark': 'تغيير الثيم إلى الوضع الليلي',
    'theme_light': 'تغيير الثيم إلى الوضع النهاري',
    'open_advanced_settings': 'فتح الإعدادات المتقدمة',
    'tab_debts': 'فتح دفتر الديون',
    'tab_customers': 'فتح الحسابات والعملاء',
    'tab_transactions': 'فتح العمليات',
    'tab_logs': 'فتح السجل',
    'tab_settings': 'فتح الإعدادات الأساسية',
    'stats': 'فتح التقارير والإحصائيات',
  }[action] ?? 'الوظيفة المطلوبة';
}
