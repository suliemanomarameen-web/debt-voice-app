import 'package:flutter/foundation.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;

class SpeechService {
  static final SpeechService _instance = SpeechService._internal();
  factory SpeechService() => _instance;
  SpeechService._internal();

  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _available = false;
  bool _initializing = false;
  String _locale = 'ar_YE';
  static const Duration _defaultPauseFor = Duration(milliseconds: 2500);

  String _lastText = '';

  bool get isListening => _speech.isListening;
  bool get isAvailable => _available;
  bool get isReady => _available;
  String get lastText => _lastText;

  void setLocale(String loc) => _locale = loc;

  Future<bool> init() async {
    if (_available) return true;

    if (_initializing) {
      for (int i = 0; i < 50; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        if (_available) return true;
        if (!_initializing) break;
      }
      return _available;
    }

    _initializing = true;
    try {
      _available = await _speech.initialize(
        onError: (e) {
          debugPrint('STT Error: $e');
          // تجاهل الأخطاء المتعلقة بعدم فهم الكلام
          if (e.errorMsg != 'error_no_match' &&
              e.errorMsg != 'error_speech_timeout' &&
              e.errorMsg != 'error_client') {
            _available = false;
          }
        },
        onStatus: (s) => debugPrint('STT Status: $s'),
      );
      
      if (_available) {
        // اختر لهجة عربية مثبتة فعلياً على الجهاز بدلاً من افتراض توفر ar_YE.
        try {
          final availableLocales = await _speech.locales();
          final arabicLocales = availableLocales
              .where((locale) => locale.localeId.toLowerCase().startsWith('ar'))
              .toList();
          String? selectedLocale;
          for (final preferred in ['ar_YE', 'ar-SA', 'ar_SA', 'ar']) {
            final match = arabicLocales.where(
              (locale) => locale.localeId.toLowerCase() == preferred.toLowerCase(),
            );
            if (match.isNotEmpty) {
              selectedLocale = match.first.localeId;
              break;
            }
          }
          selectedLocale ??= arabicLocales.isNotEmpty
              ? arabicLocales.first.localeId
              : null;
          if (selectedLocale != null) {
            _locale = selectedLocale;
          } else {
            debugPrint('⚠️ [SpeechService] No installed Arabic locale found; retaining $_locale');
          }
        } catch (e) {
          debugPrint('⚠️ [SpeechService] Could not enumerate locales: $e');
        }
      }

      debugPrint('✅ [SpeechService] initialized=$_available locale=$_locale');
    } catch (e) {
      debugPrint('❌ STT Init error: $e');
      _available = false;
    } finally {
      _initializing = false;
    }
    return _available;
  }

  Future<void> reset() async {
    try {
      await _speech.cancel();
    } catch (_) {}
    _available = false;
    _initializing = false;
    _lastText = '';
  }

  Future<void> listen({
    required void Function(String text, bool isFinal) onResult,
    Duration listenFor = const Duration(seconds: 30),
    Duration pauseFor = _defaultPauseFor,
    @Deprecated('استخدم listenFor بدلًا منه')
    Duration? timeout,
  }) async {
    final effectiveListenFor = timeout ?? listenFor;

    if (!_available) {
      final ok = await init();
      if (!ok) {
        debugPrint('⚠️ [SpeechService] not available — cannot listen');
        return;
      }
    }

    _lastText = '';
\n
    try {
      await _speech.listen(
        localeId: _locale,
        listenFor: effectiveListenFor,
        pauseFor: pauseFor,
        partialResults: true,
        onResult: (r) {
          final text = r.recognizedWords.trim();
          _lastText = text;
          onResult(text, r.finalResult);
        },
        onSoundLevelChange: (level) {},
      );
    } catch (e) {
      debugPrint('❌ [SpeechService] listen error: $e');
      _available = false;
      _initializing = false;
    }
  }

  Future<void> stop() async {
    try {
      await _speech.stop();
    } catch (e) {
      debugPrint('⚠️ [SpeechService] stop error: $e');
    }
  }

  Future<void> cancel() async {
    try {
      await _speech.cancel();
    } catch (e) {
      debugPrint('⚠️ [SpeechService] cancel error: $e');
    }
    _lastText = '';
  }
}

// Speech Service v1: النسخة الأساسية (STT بسيط)
// Speech Service v2: تحسين التعرف الصوتي + try/finally
// Speech Service v2.1: إعادة timeout كمعامل قديم للتوافق مع overlay_widget (سيُزال في v7)
// Speech Service v2.2: إضافة تأخير 400ms بعد التهيئة وتجاهل أخطاء عدم الفهم
