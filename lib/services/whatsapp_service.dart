import 'package:url_launcher/url_launcher.dart';
import 'whatsapp_template_service.dart';

class WhatsAppService {
  /// فتح واتساب مع رسالة تذكير بالرصيد
  static Future<void> sendReminder({
    String? phone,
    required String customerName,
    required double balance,
  }) async {
    final String formattedBalance = balance.toStringAsFixed(0);

    final String message = '''
السلام عليكم $customerName،
نود تذكيركم بالرصيد المتبقي:
$formattedBalance ريال

شكراً لتعاملكم معنا
''';

    await _openWhatsApp(phone: phone, message: message);
  }

  /// فتح رسالة العملية وفق النموذج المعتمد.
  /// يفتح واتساب والرسالة جاهزة؛ ضغط المستخدم على إرسال مطلوب.
  static Future<void> sendTransactionNotification({
    String? phone,
    required String customerName,
    required String type,
    required double amount,
    required double newBalance,
    String? code,
    String? items,
    String? accountant,
    String? createdAt,
  }) async {
    if (phone == null || phone.trim().isEmpty) return;
    final message = await WhatsAppTemplateService.renderMessage(
      customerName: customerName,
      type: type,
      amount: amount,
      newBalance: newBalance,
      code: code,
      items: items,
      accountant: accountant,
      createdAt: createdAt,
    );
    await _openWhatsApp(phone: phone, message: message);
  }

  /// دالة مساعدة لفتح واتساب
  static Future<void> _openWhatsApp({
    String? phone,
    required String message,
  }) async {
    final String encodedMessage = Uri.encodeComponent(message);

    final Uri whatsappUrl;
    if (phone != null && phone.isNotEmpty) {
      final String cleanPhone = phone.replaceAll(RegExp(r'[^\d]'), '');
      whatsappUrl = Uri.parse('https://wa.me/$cleanPhone?text=$encodedMessage');
    } else {
      whatsappUrl = Uri.parse('https://wa.me/?text=$encodedMessage');
    }

    if (await canLaunchUrl(whatsappUrl)) {
      await launchUrl(whatsappUrl, mode: LaunchMode.externalApplication);
    } else {
      throw Exception('تعذر فتح واتساب. تأكد من تثبيت التطبيق.');
    }
  }
}
