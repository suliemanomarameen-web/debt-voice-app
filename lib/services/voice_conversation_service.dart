import 'package:flutter/foundation.dart';
import '../config/app_settings.dart';
import '../db/database_helper.dart';
import '../models/customer.dart';
import '../models/voice_session.dart';
import '../services/accountant_service.dart';
import '../services/code_service.dart';
import '../services/logger_service.dart';
import '../services/parser_service.dart';
import '../services/settings_service.dart';
import '../handlers/transaction_handler.dart';
import '../services/voice_prompts_service.dart';
import '../services/voice_learning_service.dart';
import '../services/query_service.dart'; // 🆕 لمعالجة الاستعلامات
import '../models/transaction.dart'; // 🆕 لآخر عملية

/// 🆕 نوع الخطوة التالية في الحوار
enum ConversationStep {
  /// اسأل المستخدم سؤالًا وابدأ التسجيل تلقائيًا
  askQuestion,

  /// اعرض قائمة مرشحين (حسابات مشابهة) أو "أضف جديد"
  showCandidates,

  /// الجلسة اكتملت وحُفظت
  saved,

  /// فشلت الجلسة (تجاوز المحاولات أو خطأ)
  failed,
}

/// 🆕 نتيجة كل خطوة من خطوات الحوار
class VoiceConversationResult {
  final ConversationStep step;

  /// النص الذي يُعرض في الواجهة (سؤال أو رسالة)
  final String? prompt;

  /// النص الذي يُقرأ بصوت (TTS)
  final String? ttsMessage;

  /// هل تبدأ الواجهة التسجيل تلقائيًا الآن؟
  final bool startListening;

  /// الحسابات المرشحة (عند showCandidates)
  final List<Customer>? candidates;

  /// الحساب المختار (عند saved)
  final Customer? matchedCustomer;

  /// رسالة الخطأ (عند failed)
  final String? errorMessage;

  /// 🆕 الشاشة التي يجب فتحها بعد التنفيذ (مثلاً 'stats', 'print', 'search')
  final String? targetScreen;

  VoiceConversationResult({
    required this.step,
    this.prompt,
    this.ttsMessage,
    this.startListening = false,
    this.candidates,
    this.matchedCustomer,
    this.errorMessage,
    this.targetScreen,
  });

  bool get isTerminal =>
      step == ConversationStep.saved || step == ConversationStep.failed;

  @override
  String toString() =>
      'VoiceConversationResult(step=$step, prompt=$prompt, candidates=${candidates?.length}, error=$errorMessage, targetScreen=$targetScreen)';
}

/// 🆕 خدمة الحوار الصوتي التفاعلي
class VoiceConversationService {
  static VoiceSession? _session;
  static List<Customer> _lastCandidates = [];

  // ═══════════════════════════════════════════════════════════
  // إدارة الجلسة
  // ═══════════════════════════════════════════════════════════

  /// ابدأ جلسة جديدة
  static VoiceSession startSession({String source = 'voice_screen'}) {
    _session = VoiceSession(source: source);
    _lastCandidates = [];
    debugPrint('🎤 [VoiceConv] Session started (source=$source)');
    return _session!;
  }

  static VoiceSession? get currentSession => _session;
  static bool get hasActiveSession => _session != null;
  static List<Customer> get lastCandidates =>
      List<Customer>.unmodifiable(_lastCandidates);

  /// ألغِ الجلسة (مسح كل شيء)
  static void cancelSession() {
    _session = null;
    _lastCandidates = [];
    debugPrint('🎤 [VoiceConv] Session cancelled');
  }

  // ═══════════════════════════════════════════════════════════
  // المعالجة الرئيسية
  // ═══════════════════════════════════════════════════════════

  /// فحص موحّد لأوامر الإلغاء قبل تحليل أي نص أو دمجه في الجلسة.
  /// الرسالة الموحدة التي تُعرض وتُنطق عند إلغاء أي مسار صوتي.
  /// تُحترم العبارة المخصصة في الإعدادات، مع نص احتياطي عند فراغها.
  static String getCancellationMessage() {
    final configuredMessage = VoicePromptsService.getResponse(
      VoicePromptsService.rCancelled,
    ).trim();
    return configuredMessage.isEmpty ? 'تم إلغاء العملية' : configuredMessage;
  }

  static bool isCancelCommand(String text) {
    final normalized = text
        .trim()
        .replaceAll('ـ', '')
        .replaceAll(RegExp(r'[.!،,؟?]+$'), '')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) return false;

    final configuredWord = VoicePromptsService.getPrompt(
      VoicePromptsService.pCancelWord,
    ).trim();
    if (configuredWord.isNotEmpty && normalized == configuredWord) {
      return true;
    }

    const cancelCommands = {
      'إلغاء', 'الغاء', 'الغي', 'الغى', 'ألغي', 'ألغى',
      'إلغاء العملية', 'إلغاء العمليه',
      'الغاء العملية', 'الغاء العمليه',
      'الغ العملية', 'الغ العمليه',
      'الغي العملية', 'الغي العمليه',
      'ألغي العملية', 'ألغى العملية',
      'إلغاء الأمر', 'الغاء الامر',
    };
    return cancelCommands.contains(normalized);
  }

  static Future<VoiceConversationResult> processText(
    String text, {
    String? expecting,
  }) async {
    // فحص الإلغاء قبل إنشاء جلسة أو تحليل/دمج أي جزء من الأمر.
    if (isCancelCommand(text)) {
      cancelSession();
      final message = getCancellationMessage();
      return VoiceConversationResult(
        step: ConversationStep.failed,
        errorMessage: message.isEmpty ? 'تم إلغاء العملية' : message,
        ttsMessage: message.isEmpty ? 'تم إلغاء العملية' : message,
      );
    }

    if (_session == null) startSession();
    final session = _session!;

    if (session.isCompleted) {
      return _fail('الجلسة منتهية بالفعل');
    }

    // أوامر التعليم الصوتي والمهارات المعتمدة تسبق تحليل المعاملات.
    final learning = await VoiceLearningService.process(text);
    if (learning != null) {
      if (learning.prompt != null) {
        session.expectingField = 'voiceLearning';
        return VoiceConversationResult(
          step: ConversationStep.askQuestion,
          prompt: learning.prompt,
          ttsMessage: learning.prompt,
          startListening: true,
        );
      }
      session.markCompleted();
      return VoiceConversationResult(
        step: ConversationStep.saved,
        ttsMessage: learning.message ?? 'تم تنفيذ الأمر.',
        targetScreen: learning.actionId,
      );
    }

    final correctionField = _correctionField(text);
    if (correctionField != null) {
      if (correctionField == 'intent') {
        // إذا ذكر المستخدم النوع الجديد في نفس أمر التصحيح، طبّقه مباشرة.
        // وإذا قال فقط "غير نوع العملية"، اسأله عن النوع المطلوب.
        final corrected = ParserService.parsePartial(
          text,
          expecting: 'intent',
        );
        if (!corrected.hasIntent) {
          return _askForField(session, 'intent');
        }

        final previousIntent = session.intent;
        session.intent = corrected.intent;
        session.resetAttemptsFor('intent');
        session.expectingField = null;

        if (session.intent == 'return') {
          // لا نحتفظ باتجاه قديم عند التحويل إلى مرتجع جديد.
          session.items = (session.items ?? '')
              .replaceFirst(
                RegExp(r'^مرتجع(?:\s+(?:له|عليه|على|لها))?\s*:?\s*'),
                '',
              )
              .trim();
        } else if (previousIntent == 'return') {
          // التحويل من مرتجع إلى دين/سداد يزيل وسم الاتجاه فقط.
          session.items = (session.items ?? '')
              .replaceFirst(
                RegExp(r'^مرتجع(?:\s+(?:له|عليه|على|لها))?\s*:?\s*'),
                '',
              )
              .trim();
        }
        }

        // لا نعيد تحليل عبارة التصحيح كأنها عملية جديدة؛ وإلا قد يُستبدل
        // اسم العميل أو البيان بكلمات مثل "دين" و"سداد".
        if (!session.hasCustomer) {
          return _askForField(session, 'customerName');
        }
        if (!session.hasAmount) {
          return _askForField(session, 'amount');
        }
        if (session.intent == 'return') {
          return _askForField(session, 'returnDirection');
        }
        return _askTransactionConfirmation(session);
      } else {
        if (correctionField == 'customerName') {
          session.matchedCustomer = null;
          _lastCandidates = [];
        }
        return _askForField(session, correctionField);
      }
    }

    // 🆕 1. فحص الاستعلام المباشر (كشف حساب، رصيد، إلخ) إذا لم نكن في منتصف حوار.
    // أوامر إنشاء الحساب لها أولوية؛ فكلمة "حساب" قد تجعل QueryService
    // يصنف "أضف حساب باسم وليد" خطأً على أنه استعلام كشف حساب.
    final initialParse = ParserService.parsePartial(text);
    final isAddAccountCommand = initialParse.intent == 'add_account';
    if (!isAddAccountCommand &&
        expecting == null &&
        session.collectedTexts.isEmpty &&
        session.expectingField == null) {
      try {
        if (QueryService.isQuery(text)) {
          final qResult = await QueryService.query(text);
          session.markCompleted();
          return VoiceConversationResult(
            step: ConversationStep.saved,
            ttsMessage: qResult.spokenAnswer,
            startListening: false,
          );
        }
      } catch (e) {
        debugPrint('❌ [VoiceConv] Query error: $e');
      }
    }

    final prevExpecting = session.expectingField ?? expecting;

    if (prevExpecting == 'confirmTransaction') {
      final answer = text.trim().replaceAll('أ', 'ا').replaceAll('إ', 'ا');
      if (['نعم', 'ايوه', 'ايوا', 'موافق', 'احفظ', 'تاكيد', 'تأكيد'].contains(answer)) {
        final found = await _findCustomerWithCandidates(session.customerName ?? '');
        if (found.$1 == null) return _handleUnknownCustomer(session, found.$2);
        session.matchedCustomer = _customerToMap(found.$1!);
        session.expectingField = null;
        return _saveTransaction(session, found.$1!);
      }
      if (['لا', 'الغاء', 'إلغاء', 'لا تحفظ'].contains(answer)) {
        cancelSession();
        return _fail('تم إلغاء العملية، ولم يتم حفظ أي بيانات.');
      }
      return _askTransactionConfirmation(session);
    }
    if (prevExpecting != null) {
      session.incrementAttempt(prevExpecting);
      final maxRounds = SettingsService.getInt(
        AppSettings.voiceMaxConversationRounds,
        defaultValue: 3,
      );
      if (session.attemptsFor(prevExpecting) >= maxRounds) {
        return _failAfterMaxAttempts();
      }
    }

    // 🆕 2. معالجة تأكيد الحذف
    if (prevExpecting == 'confirmDelete') {
      final normalized = text.trim().toLowerCase();
      if (normalized == 'نعم' ||
          normalized == 'ايوه' ||
          normalized == 'أيوه' ||
          normalized == 'اكيد' ||
          normalized == 'أكيد') {
        return _executeDelete(session);
      } else {
        session.expectingField = null;
        return _fail('تم إلغاء الحذف');
      }
    }

    // اتجاه المرتجع إجابة سياقية مستقلة؛ لا تمررها إلى محلل النوايا
    // أو استخراج اسم الحساب حتى لا تتحول "له/عليه" إلى اسم أو نية جديدة.
    if (prevExpecting == 'returnDirection') {
      final directionText = text
          .trim()
          .replaceAll('أ', 'ا')
          .replaceAll('إ', 'ا')
          .replaceAll('آ', 'ا')
          .replaceAll('ـ', '')
          .replaceAll(RegExp(r'[.!،,؟?]+'), '')
          .replaceAll(RegExp(r'\s+'), ' ');
      final normalizedDirection = directionText.trim();
      final isReturnToCustomer = normalizedDirection == 'له' ||
          normalizedDirection == 'مرتجع له';
      final isReturnFromCustomer = normalizedDirection == 'عليه' ||
          normalizedDirection == 'مرتجع عليه';

      if (!isReturnToCustomer && !isReturnFromCustomer) {
        return _askForField(session, 'returnDirection');
      }

      session.items = _returnItemsWithDirection(
        session.items,
        isReturnToCustomer ? 'مرتجع له' : 'مرتجع عليه',
      );
      session.expectingField = null;
      session.resetAttemptsFor('returnDirection');
    } else {
      // 3. تحليل النص ودمجه عندما لا نكون في انتظار اتجاه المرتجع.
      final previousIntent = session.intent;
      final partial = ParserService.parsePartial(
        text,
        expecting: prevExpecting,
      );

      // لا تسمح لإجابة قصيرة أو كلمة اتجاه بأن تستبدل اسم الحساب.
      // احتفظ بالاسم السابق واطلب الاسم الكامل مجدداً عند الالتباس.
      if (prevExpecting == 'customerName') {
        final candidateName = (partial.customerName ?? '').trim();
        final normalizedName = candidateName
            .replaceAll('أ', 'ا')
            .replaceAll('إ', 'ا')
            .replaceAll('آ', 'ا')
            .trim();
        const nonNames = {'ه', 'ل', 'له', 'عليه', 'على', 'لها'};
        if (normalizedName.length < 2 || nonNames.contains(normalizedName)) {
          return _askForField(session, 'customerName');
        }
      }

      session.merge(partial);
      session.expectingField = null;

      // عند تحويل مرتجع إلى دين/سداد، أزل وسم الاتجاه فقط
      // مع الاحتفاظ بوصف الأصناف/البيان نفسه.
      if (previousIntent == 'return' &&
          (session.intent == 'debt' || session.intent == 'payment')) {
        session.items = (session.items ?? '')
            .replaceFirst(
              RegExp(r'^مرتجع(?:\s+(?:له|عليه|على|لها))?\s*:?\s*'),
              '',
            )
            .trim();
      }
    }

    // لا يُطلب اتجاه إلا للمرتجع الحقيقي.
    if (session.intent == 'return' &&
        !(session.items ?? '').startsWith('مرتجع له') &&
        !(session.items ?? '').startsWith('مرتجع عليه')) {
      return _askForField(session, 'returnDirection');
    }

    debugPrint('🎤 [VoiceConv] After merge: ${session.summary}');

    // ═══════════════════════════════════════════════════════════
    // 4. فحص الحقول الناقصة حسب النية
    // ═══════════════════════════════════════════════════════════

    // أ. إذا لم تكن هناك نية ولكن يوجد اسم عميل (فقط "محمد")
    if (!session.hasIntent && session.hasCustomer) {
      return _askForField(session, 'intentForCustomer');
    }

    if (!session.hasIntent) {
      return _askForField(session, 'intent');
    }

    // ب. عملية عامة (process): اسأل عن النوع
    if (session.intent == 'process') {
      return _askForField(session, 'processType');
    }

    // ج. النوايا التي لا تحتاج اسم عميل (إحصائيات)
    if (session.intent == 'statistics') {
      return _executeStatistics(session);
    }

    // د. البحث يحتاج كلمة بحث فقط
    if (session.intent == 'search') {
      if (prevExpecting == 'searchQuery') {
        return _executeSearch(session, text);
      }
      return _askForField(session, 'searchQuery');
    }

    // هـ. النوايا التي تحتاج اسم عميل فقط
    final needsCustomerOnly = [
      'statement',
      'block_account',
      'unblock_account',
      'print_statement',
      'send_statement',
      'last_transaction',
      'delete_customer',
      'edit_customer',
    ];
    if (needsCustomerOnly.contains(session.intent) && !session.hasCustomer) {
      return _askForField(session, 'customerName');
    }

    // و. تحديد السقف يحتاج اسم ومبلغ
    if (session.intent == 'set_limit') {
      if (!session.hasCustomer) return _askForField(session, 'customerName');
      if (!session.hasAmount) return _askForField(session, 'limitAmount');
    }

    // ز. العمليات المالية تحتاج اسم ومبلغ
    if (['debt', 'payment', 'return'].contains(session.intent)) {
      if (!session.hasCustomer) return _askForField(session, 'customerName');
      if (!session.hasAmount) return _askForField(session, 'amount');
    }

    // ح. إضافة حساب
    // لا تبحث عن الاسم في الحسابات الموجودة؛ فالاسم هنا اسم حساب جديد.
    // _addNewCustomer يتولى فحص التكرار ثم الإنشاء.
    if (session.intent == 'add_account') {
      if (!session.hasCustomer) {
        return _askForField(session, 'customerName');
      }
      return _addNewCustomer(session);
    }

    // ═══════════════════════════════════════════════════════════
    // 5. البحث عن العميل (إذا لزم)
    // ═══════════════════════════════════════════════════════════
    Customer? customer;
    if (session.hasCustomer) {
      final found = await _findCustomerWithCandidates(session.customerName!);
      if (found.$1 == null) {
        return _handleUnknownCustomer(session, found.$2);
      }
      customer = found.$1!;
      session.matchedCustomer = _customerToMap(customer);
    }

    // ═══════════════════════════════════════════════════════════
    // 6. التنفيذ بناءً على النية
    // ═══════════════════════════════════════════════════════════
    switch (session.intent) {
      case 'statement':
        return _executeStatement(session, customer!);
      case 'block_account':
        return _executeBlock(session, customer!);
      case 'unblock_account':
        return _executeUnblock(session, customer!);
      case 'set_limit':
        return _executeSetLimit(session, customer!);
      case 'print_statement':
        return _executePrint(session, customer!);
      case 'send_statement':
        return _executeSend(session, customer!);
      case 'last_transaction':
        return _executeLastTransaction(session, customer!);
      case 'delete_customer':
        session.expectingField = 'confirmDelete';
        final msg = VoicePromptsService.getPrompt(
          VoicePromptsService.pConfirmDeleteCustomer,
          vars: {'name': customer!.name},
        );
        return VoiceConversationResult(
          step: ConversationStep.askQuestion,
          prompt: msg,
          ttsMessage: msg,
          startListening: true,
        );
      case 'edit_customer':
        return _executeEdit(session, customer!);
      case 'debt':
      case 'payment':
      case 'return':
        if (session.intent == 'return' &&
            !(session.items ?? '').startsWith('مرتجع له') &&
            !(session.items ?? '').startsWith('مرتجع عليه')) {
          return _askForField(session, 'returnDirection');
        }
        final askItems = SettingsService.getBool(
          AppSettings.voiceAlwaysAskForItems,
          defaultValue: false,
        );
        if (askItems && session.items == null) {
          return _askForField(session, 'items');
        }
        return _askTransactionConfirmation(session, customer!);
      case 'add_account':
        return _addNewCustomer(session);
      default:
        return _fail('نية غير معروفة');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // اختيار مرشح من القائمة
  // ═══════════════════════════════════════════════════════════

  static Future<VoiceConversationResult> selectCandidate(int index) async {
    if (_session == null) return _fail('لا توجد جلسة نشطة');
    if (index < 0 || index >= _lastCandidates.length) return _fail('اختيار غير صالح');

    final chosen = _lastCandidates[index];
    _session!.matchedCustomer = _customerToMap(chosen);
    _session!.customerName = chosen.name;
    _lastCandidates = [];
    _session!.expectingField = null;
    _session!.resetAttemptsFor('customerName');

    // إعادة توجيه التنفيذ حسب النية الحالية
    switch (_session!.intent) {
      case 'statement': return _executeStatement(_session!, chosen);
      case 'block_account': return _executeBlock(_session!, chosen);
      case 'unblock_account': return _executeUnblock(_session!, chosen);
      case 'set_limit': return _executeSetLimit(_session!, chosen);
      case 'print_statement': return _executePrint(_session!, chosen);
      case 'send_statement': return _executeSend(_session!, chosen);
      case 'last_transaction': return _executeLastTransaction(_session!, chosen);
      case 'delete_customer':
        _session!.expectingField = 'confirmDelete';
        final msg = VoicePromptsService.getPrompt(
          VoicePromptsService.pConfirmDeleteCustomer,
          vars: {'name': chosen.name},
        );
        return VoiceConversationResult(
          step: ConversationStep.askQuestion,
          prompt: msg,
          ttsMessage: msg,
          startListening: true,
        );
      case 'edit_customer': return _executeEdit(_session!, chosen);
      default:
        final askItems = SettingsService.getBool(
          AppSettings.voiceAlwaysAskForItems,
          defaultValue: false,
        );
        if (askItems && _session!.items == null) {
          return _askForField(_session!, 'items');
        }
        return _askTransactionConfirmation(_session!, chosen);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // إضافة حساب جديد
  // ═══════════════════════════════════════════════════════════

  static Future<VoiceConversationResult> addNewCustomer() async {
    if (_session == null) return _fail('لا توجد جلسة نشطة');
    return _addNewCustomer(_session!);
  }

  static Future<VoiceConversationResult> _addNewCustomer(VoiceSession session) async {
    final name = session.customerName;
    if (name == null || name.trim().isEmpty) return _fail('اسم الحساب غير معروف');

    try {
      final db = DatabaseHelper.instance;
      final existing = await db.findAllByExactName(name.trim());
      if (existing.isNotEmpty) {
        return _handleUnknownCustomer(session, existing);
      }

      final accountant = await AccountantService.getAccountantName();
      final now = DateTime.now().toIso8601String();

      final customerId = await db.insertCustomer(Customer(
        name: name.trim(),
        accountType: session.accountType,
        createdBy: accountant,
        updatedBy: accountant,
        updatedAt: now,
        createdAt: now,
      ));

      final newCustomer = await db.getCustomer(customerId);
      if (newCustomer == null) return _fail('فشل إنشاء الحساب');

      await LoggerService.logCustomerAdded(newCustomer.name, accountant: accountant);
      session.markCompleted();
      
      return VoiceConversationResult(
        step: ConversationStep.saved,
        matchedCustomer: newCustomer,
        ttsMessage: VoicePromptsService.getResponse(
          VoicePromptsService.tAccountCreated,
          vars: {'name': newCustomer.name},
        ),
      );
    } catch (e) {
      debugPrint('❌ [VoiceConv] addNewCustomer: $e');
      return _fail('خطأ في إنشاء الحساب: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // التنفيذ الفعلي للعمليات (Execution)
  // ═══════════════════════════════════════════════════════════

  static Future<VoiceConversationResult> _executeStatement(VoiceSession session, Customer customer) async {
    final db = DatabaseHelper.instance;
    final balance = await db.customerBalance(customer.id!);
    final String tts;
    
    if (balance > 0) {
      tts = VoicePromptsService.getResponse(VoicePromptsService.tBalanceDebt, vars: {'customer': customer.name, 'balance': balance.toStringAsFixed(0), 'currency': session.currency});
    } else if (balance < 0) {
      tts = VoicePromptsService.getResponse(VoicePromptsService.tBalanceCredit, vars: {'customer': customer.name, 'balance': (-balance).toStringAsFixed(0), 'currency': session.currency});
    } else {
      tts = VoicePromptsService.getResponse(VoicePromptsService.tBalanceZero, vars: {'customer': customer.name});
    }
    session.markCompleted();
    return VoiceConversationResult(step: ConversationStep.saved, ttsMessage: tts);
  }

  static Future<VoiceConversationResult> _executeBlock(VoiceSession session, Customer customer) async {
    await DatabaseHelper.instance.setCustomerActive(customer.id!, false);
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rAccountBlocked, vars: {'name': customer.name}),
    );
  }

  static Future<VoiceConversationResult> _executeUnblock(VoiceSession session, Customer customer) async {
    await DatabaseHelper.instance.setCustomerActive(customer.id!, true);
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rAccountUnblocked, vars: {'name': customer.name}),
    );
  }

  static Future<VoiceConversationResult> _executeSetLimit(VoiceSession session, Customer customer) async {
    await DatabaseHelper.instance.updateCustomerFields(customer.id!, {'max_balance': session.amount});
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rLimitSet, vars: {'name': customer.name, 'amount': session.amount!.toStringAsFixed(0), 'currency': session.currency}),
    );
  }

  static Future<VoiceConversationResult> _executePrint(VoiceSession session, Customer customer) async {
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rPrintingStatement, vars: {'name': customer.name}),
      targetScreen: 'print',
      matchedCustomer: customer,
    );
  }

  static Future<VoiceConversationResult> _executeSend(VoiceSession session, Customer customer) async {
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rSendingStatement, vars: {'name': customer.name}),
      targetScreen: 'send',
      matchedCustomer: customer,
    );
  }

  static Future<VoiceConversationResult> _executeLastTransaction(VoiceSession session, Customer customer) async {
    final db = DatabaseHelper.instance;
    final txList = await db.customerTransactions(customer.id!);
    if (txList.isEmpty) {
      session.markCompleted();
      return VoiceConversationResult(step: ConversationStep.saved, ttsMessage: 'لا توجد عمليات لهذا الحساب');
    }
    final last = txList.first;
    final summary = '${last.type == 'debt' ? 'دين' : last.type == 'payment' ? 'سداد' : 'مرتجع'} ${last.amount.toStringAsFixed(0)} ${last.currency}';
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rLastTransaction, vars: {'summary': summary}),
    );
  }

  static Future<VoiceConversationResult> _executeDelete(VoiceSession session) async {
    if (session.matchedCustomer == null) return _fail('لم يتم تحديد الحساب');
    final customer = Customer.fromMap(session.matchedCustomer!);
    if (SettingsService.getBool(
      AppSettings.blockCustomerDeletion,
      defaultValue: false,
    )) {
      session.markCompleted();
      return _fail('منع حذف الحسابات مفعّل؛ لا يمكن نقل الحساب إلى سلة المحذوفات.');
    }
    await DatabaseHelper.instance.softDeleteCustomer(customer.id!);
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rCustomerDeleted, vars: {'name': customer.name}),
    );
  }

  static Future<VoiceConversationResult> _executeEdit(VoiceSession session, Customer customer) async {
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rEditSaved, vars: {'name': customer.name}),
      targetScreen: 'edit',
      matchedCustomer: customer,
    );
  }

  static Future<VoiceConversationResult> _executeStatistics(VoiceSession session) async {
    final total = await DatabaseHelper.instance.totalDebts();
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rShowingStats),
      targetScreen: 'stats',
    );
  }

  static Future<VoiceConversationResult> _executeSearch(VoiceSession session, String query) async {
    session.markCompleted();
    return VoiceConversationResult(
      step: ConversationStep.saved,
      ttsMessage: VoicePromptsService.getResponse(VoicePromptsService.rSearchResults, vars: {'count': '...'}),
      targetScreen: 'search',
    );
  }

  // ═══════════════════════════════════════════════════════════
  // الحفظ
  // ═══════════════════════════════════════════════════════════

  static VoiceConversationResult _askTransactionConfirmation(
    VoiceSession session, [
    Customer? customer,
  ]) {
    if (customer != null) {
      session.matchedCustomer = _customerToMap(customer);
      session.customerName = customer.name;
    }
    session.expectingField = 'confirmTransaction';
    final typeLabel = {
      'debt': 'دين',
      'payment': 'سداد',
      'return': 'مرتجع',
    }[session.intent] ?? 'عملية';
    final direction = session.intent == 'return'
        ? ((session.items ?? '').contains('عليه') ? ' (مرتجع عليه)' : ' (مرتجع له)')
        : '';
    final prompt = 'راجع العملية قبل الحفظ: ' + typeLabel + direction +
        '، المبلغ ' + (session.amount?.toStringAsFixed(0) ?? 'غير محدد') +
        ' ريال، الحساب ' + (session.customerName ?? 'غير محدد') +
        '، البيان ' + ((session.items?.trim().isNotEmpty == true) ? session.items! : 'بدون بيان') +
        '. هل أحفظها؟ قل نعم أو لا. ويمكنك قول غيّر المبلغ أو غيّر الحساب لتصحيحها.';
    session.lastPrompt = prompt;
    return VoiceConversationResult(
      step: ConversationStep.askQuestion,
      prompt: prompt,
      ttsMessage: prompt,
      startListening: true,
      matchedCustomer: customer,
    );
  }

  static Future<VoiceConversationResult> _saveTransaction(
    VoiceSession session,
    Customer customer,
  ) async {
    try {
      final db = DatabaseHelper.instance;

      final fakeParsed = _FakeParsed(
        intent: session.intent!,
        amount: session.amount!,
        currency: session.currency,
        items: session.items ?? '',
      );

      final ok = await TransactionHandler.save(
        customer: customer,
        parsed: fakeParsed,
        db: db,
        source: session.source,
        audioPath: null,
      );

      if (!ok) {
        return _fail('فشل حفظ العملية');
      }

      session.markCompleted();

      debugPrint('🎤 [VoiceConv] Transaction saved for ${customer.name}');

      return VoiceConversationResult(
        step: ConversationStep.saved,
        matchedCustomer: customer,
        ttsMessage: VoicePromptsService.getResponse(
          VoicePromptsService.rSavedSuccess,
        ),
      );
    } catch (e) {
      debugPrint('❌ [VoiceConv] save: $e');
      return _fail('فشل الحفظ: $e');
    }
  }

  // ═══════════════════════════════════════════════════════════
  // البحث عن العميل
  // ═══════════════════════════════════════════════════════════

  static Future<(Customer?, List<Customer>)> _findCustomerWithCandidates(
    String name,
  ) async {
    final db = DatabaseHelper.instance;

    // 1. البحث الدقيق (يجد كل المطابقات)
    final exactList = await db.findAllByExactName(name);
    if (exactList.length == 1) {
      return (exactList.first, <Customer>[]);
    }
    if (exactList.length > 1) {
      return (null, exactList);
    }

    // 2. البحث الجزئي
    final partial = await db.findCustomersContaining(name);
    if (partial.isNotEmpty) {
      return (null, partial.take(5).toList());
    }

    return (null, <Customer>[]);
  }

  static VoiceConversationResult _handleUnknownCustomer(
    VoiceSession session,
    List<Customer> candidates,
  ) {
    _lastCandidates = candidates;

    final name = session.customerName ?? '';

    session.expectingField = 'customerName';
    final prompt = candidates.isEmpty
        ? 'لم أجد حساباً باسم «$name». قل الاسم الكامل أو صحح الاسم صوتياً.'
        : 'وجدت حسابات متشابهة مع «$name». قل الاسم الكامل للحساب الذي تقصده.';
    final ttsMessage = candidates.isEmpty
        ? 'لم أجد حساباً باسم $name. أعد نطق الاسم كاملاً أو صححه.'
        : 'يوجد أكثر من حساب مشابه. قل الاسم الكامل للحساب الذي تقصده.';
    return VoiceConversationResult(
      step: ConversationStep.showCandidates,
      prompt: prompt,
      ttsMessage: ttsMessage,
      candidates: candidates,
      startListening: true,
    );
  }

  // ═══════════════════════════════════════════════════════════
  // السؤال عن حقل
  // ═══════════════════════════════════════════════════════════

  static VoiceConversationResult _askForField(
    VoiceSession session,
    String field,
  ) {
    session.expectingField = field;

    String prompt;
    switch (field) {
      case 'intent':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskIntent);
        break;

      case 'intentForCustomer':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskIntentForCustomer);
        break;

      case 'processType':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskProcessType);
        break;

      case 'customerName':
        if (session.intent == 'add_account') {
          prompt = VoicePromptsService.getPrompt(
            VoicePromptsService.pAskAddAccountName,
          );
        } else if (session.intent == 'statement' || session.intent == 'print_statement' || session.intent == 'send_statement') {
           prompt = 'أي حساب تريد؟'; // يمكن تعديلها من VoicePromptsService لاحقاً
        } else if (session.intent == 'block_account' || session.intent == 'unblock_account' || session.intent == 'delete_customer' || session.intent == 'edit_customer') {
           prompt = 'أي حساب تريد؟';
        } else if (session.intent == 'payment') {
          prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskCustomerPayment);
        } else if (session.intent == 'return') {
          prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskCustomerReturn);
        } else if (session.intent == 'debt') {
          prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskCustomerDebt);
        } else {
          prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskCustomerUnknown);
        }
        break;

      case 'amount':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskAmount);
        break;

      case 'limitAmount':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskLimitAmount);
        break;

      case 'items':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskItems);
        break;
      case 'returnDirection':
        prompt = 'هل المرتجع له أم عليه؟ قل: له، عليه، مرتجع له، أو مرتجع عليه.';
        break;

      case 'searchQuery':
        prompt = VoicePromptsService.getPrompt(VoicePromptsService.pAskSearchQuery);
        break;

      default:
        prompt = 'ماذا تريد؟';
    }

    session.lastPrompt = prompt;
    debugPrint('🎤 [VoiceConv] Asking for $field: "$prompt"');

    return VoiceConversationResult(
      step: ConversationStep.askQuestion,
      prompt: prompt,
      ttsMessage: prompt,
      startListening: true,
    );
  }

  // ═══════════════════════════════════════════════════════════
  // حالات الفشل
  // ═══════════════════════════════════════════════════════════

  static String _returnItemsWithDirection(String? current, String direction) {
    final details = (current ?? '')
        .replaceFirst(RegExp(r'^مرتجع(?:\s+(?:له|عليه|على|لها))?\s*:?\s*'), '')
        .trim();
    return details.isEmpty ? direction : '$direction: $details';
  }

  static String? _correctionField(String text) {
    final t = text.trim().replaceAll('أ', 'ا').replaceAll('إ', 'ا');
    final normalized = t
        .replaceAll('ى', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.contains('غير اتجاه المرتجع') ||
        normalized.contains('صحح اتجاه المرتجع')) return 'returnDirection';
    if (normalized.contains('غير نوع العملية') ||
        normalized.contains('غير نوع العمليه') ||
        normalized == 'غير النوع' ||
        normalized.startsWith('غير النوع ') ||
        normalized.contains('غير نوع') ||
        normalized.contains('غير العملية') ||
        normalized.contains('غير العمليه') ||
        normalized.contains('اجعل النوع') ||
        normalized.contains('حول النوع الى') ||
        normalized.contains('حوّل النوع إلى') ||
        normalized.contains('اجعلها سداد') ||
        normalized.contains('اجعلها دين') ||
        normalized.contains('اجعلها مرتجع') ||
        normalized.contains('حولها الى سداد') ||
        normalized.contains('حولها الى دين') ||
        normalized.contains('حولها الى مرتجع') ||
        normalized.contains('بدلها سداد') ||
        normalized.contains('بدلها دين') ||
        normalized.contains('بدلها مرتجع')) return 'intent';
    if (normalized.contains('غير المبلغ') ||
        normalized.contains('المبلغ خطا') ||
        normalized.contains('صحح المبلغ')) return 'amount';
    if (normalized.contains('صحح اسم الحساب') ||
        normalized.contains('غير الحساب') ||
        normalized.contains('غير اسم الحساب') ||
        normalized.contains('صحح الاسم') ||
        normalized.contains('غير الاسم')) return 'customerName';
    if (normalized.contains('غير البيان') ||
        normalized.contains('صحح البيان') ||
        normalized.contains('البيان خطا') ||
        normalized.contains('بدل البيان')) return 'items';
    return null;
  }

  static VoiceConversationResult _fail(String error) {
    return VoiceConversationResult(
      step: ConversationStep.failed,
      errorMessage: error,
    );
  }

  static Future<VoiceConversationResult> _failAfterMaxAttempts() async {
    final maxRounds = SettingsService.getInt(
      AppSettings.voiceMaxConversationRounds,
      defaultValue: 3,
    );

    final session = _session;
    if (session != null) {
      try {
        await _saveAsPendingUnclear(session);
      } catch (_) {}
      session.markCompleted();
    }

    final ttsMessage = VoicePromptsService.getResponse(
      VoicePromptsService.rUnknownMax,
      vars: {'max': '$maxRounds'},
    );

    debugPrint('🎤 [VoiceConv] Max attempts reached');

    return VoiceConversationResult(
      step: ConversationStep.failed,
      ttsMessage: ttsMessage,
      errorMessage: 'تجاوز $maxRounds محاولات',
    );
  }

  static Future<void> _saveAsPendingUnclear(VoiceSession session) async {
    await LoggerService.logVoicePending(
      rawText: session.collectedTexts.join(' / '),
      partialParse: {
        'intent': session.intent,
        'amount': session.amount,
        'customerName': session.customerName,
        'items': session.items,
      },
    );
  }

  // ═══════════════════════════════════════════════════════════
  // أدوات
  // ═══════════════════════════════════════════════════════════

  static Map<String, dynamic> _customerToMap(Customer c) {
    return {
      'id': c.id,
      'name': c.name,
      'phone': c.phone,
      'account_type': c.accountType,
    };
  }
}

/// نموذج توافق مع TransactionHandler (يستخدم dynamic)
class _FakeParsed {
  final String intent;
  final double amount;
  final String currency;
  final String items;

  _FakeParsed({
    required this.intent,
    required this.amount,
    required this.currency,
    required this.items,
  });
}

// VoiceConversationService v1: خدمة الحوار الصوتي التفاعلي
// - startSession/cancelSession لإدارة الجلسة
// - processText: المعالجة الرئيسية (يُرجع ConversationStep)
// - selectCandidate/addNewCustomer: للاختيار من المرشحين
// - _askForField: يسأل عن حقل ناقص مع TTS تلقائي
// - _saveTransaction: يستخدم TransactionHandler (توافق كامل)
// - _failAfterMaxAttempts: عند تجاوز المحاولات
// - _findCustomerWithCandidates: يبحث ويجمع المرشحين
// VoiceConversationService v2: منع الاختيار العشوائي عند تكرار الاسم
// VoiceConversationService v3: دعم كشف الحساب (statement)
// VoiceConversationService v4: دعم الاستعلام (كشف الحساب والرصيد) عبر QueryService
// VoiceConversationService v5: التنفيذ الفعلي لجميع النوايا الجديدة
// - كشف حساب، إيقاف، تفعيل، تحديد سقف
// - طباعة، إرسال، إحصائيات، آخر عملية
// - بحث، حذف (مع تأكيد)، تعديل
// - إضافة targetScreen للتنقل في الواجهة

// Account creation conversation fix notes:
// - Ask for the account name with its own configurable prompt.
// - Send a supplied new-account name directly to duplicate-check/create logic,
//   instead of looking it up as an existing customer first.
