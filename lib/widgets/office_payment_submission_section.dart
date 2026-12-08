import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../services/appwrite_auth_service.dart';

class OfficePaymentSubmissionSection extends StatefulWidget {
  const OfficePaymentSubmissionSection({super.key, required this.service});
  final AppwriteAuthService service;

  @override
  State<OfficePaymentSubmissionSection> createState() => _OfficePaymentSubmissionSectionState();
}

class _OfficePaymentSubmissionSectionState extends State<OfficePaymentSubmissionSection> {
  static const int _defaultMaxProofBytes = 10 * 1024 * 1024;
  static const Map<String, String> _mimeTypes = {
    'pdf': 'application/pdf',
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
  };

  final TextEditingController _reference = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  bool _enabled = false;
  bool _proofUploaded = false;
  bool _submitted = false;
  int _maxProofBytes = _defaultMaxProofBytes;
  List<Map<String, dynamic>> _offices = [];
  List<Map<String, dynamic>> _plans = [];
  String? _officeId;
  String? _planId;
  String _paymentMethod = 'bank_transfer';
  PlatformFile? _proofFile;
  Map<String, dynamic>? _uploadIntent;
  String? _idempotencyKey;
  String? _paymentId;
  String? _error;
  String? _success;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _reference.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (mounted) setState(() { _loading = true; _error = null; });
    try {
      final enabled = await widget.service.isOfficePaymentSubmissionEnabled();
      if (!enabled) {
        if (!mounted) return;
        setState(() { _enabled = false; _loading = false; });
        return;
      }
      final context = await widget.service.getOfficePaymentContext();
      final offices = (context['offices'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false);
      final plans = (context['plans'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false);
      final maxBytes = context['maxProofBytes'];
      if (!mounted) return;
      setState(() {
        _enabled = true;
        _offices = offices;
        _plans = plans;
        _officeId = offices.any((item) => item['officeId'] == _officeId)
            ? _officeId
            : (offices.length == 1 ? offices.first['officeId']?.toString() : null);
        _planId = plans.any((item) => item['planId'] == _planId)
            ? _planId
            : (plans.length == 1 ? plans.first['planId']?.toString() : null);
        _maxProofBytes = maxBytes is int && maxBytes > 0 ? maxBytes : _defaultMaxProofBytes;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() { _loading = false; _error = _friendlyError(error); });
    }
  }

  String _friendlyError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '').trim();
    if (message.isEmpty || message.length > 220) {
      return 'تعذر تحميل خيارات الدفع. تحقق من الاتصال ثم حاول مجدداً.';
    }
    return message;
  }

  void _resetSubmissionKey() => _idempotencyKey = null;

  Future<void> _pickProof() async {
    if (_busy || _submitted) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: _mimeTypes.keys.toList(growable: false),
        allowMultiple: false,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final extension = file.extension?.toLowerCase() ??
          (file.name.contains('.') ? file.name.split('.').last.toLowerCase() : '');
      if (!_mimeTypes.containsKey(extension)) {
        setState(() => _error = 'نوع الملف غير مدعوم. اختر PDF أو JPG أو PNG أو WEBP.');
        return;
      }
      if (file.size < 1 || file.size > _maxProofBytes) {
        setState(() => _error = 'حجم الملف يجب ألا يتجاوز 10 ميجابايت.');
        return;
      }
      if ((file.path == null || file.path!.isEmpty) &&
          (file.bytes == null || file.bytes!.isEmpty)) {
        setState(() => _error = 'تعذر قراءة الملف المحدد. اختر الملف مرة أخرى.');
        return;
      }
      if (!mounted) return;
      setState(() {
        _proofFile = file;
        _uploadIntent = null;
        _proofUploaded = false;
        _resetSubmissionKey();
        _error = null;
        _success = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    }
  }

  String _planLabel(Map<String, dynamic> plan) {
    final name = plan['planName']?.toString() ?? 'خطة اشتراك';
    final period = plan['billingPeriod'] == 'yearly' ? 'سنوي' : 'شهري';
    final price = plan['priceMinorUnits']?.toString() ?? '—';
    final currency = plan['currency']?.toString() ?? '';
    final devices = plan['deviceLimit']?.toString() ?? '—';
    return '$name • $period • $price $currency (بالوحدات الصغرى) • $devices أجهزة';
  }

  Future<void> _submit() async {
    final officeId = _officeId;
    final planId = _planId;
    final file = _proofFile;
    if (_busy || _submitted) return;
    if (officeId == null || planId == null || file == null) {
      setState(() => _error = 'اختر المكتب والخطة وأرفق إثبات الدفع أولاً.');
      return;
    }
    final reference = _reference.text.trim();
    if (['bank_transfer', 'mobile_money'].contains(_paymentMethod) && reference.isEmpty) {
      setState(() => _error = 'أدخل مرجع التحويل أو رقم العملية.');
      return;
    }
    setState(() { _busy = true; _error = null; _success = null; });
    try {
      _uploadIntent ??= await widget.service.createOfficePaymentUploadIntent(officeId: officeId);
      final intent = _uploadIntent!;
      final fileId = intent['fileId']?.toString() ?? '';
      final bucketId = intent['bucketId']?.toString() ?? '';
      if (fileId.isEmpty || bucketId.isEmpty) {
        throw Exception('استجابة تجهيز رفع الإثبات غير مكتملة.');
      }
      if (!_proofUploaded) {
        final extension = file.extension?.toLowerCase() ?? file.name.split('.').last.toLowerCase();
        final mimeType = _mimeTypes[extension];
        if (mimeType == null) throw Exception('نوع ملف الإثبات غير مدعوم.');
        await widget.service.uploadOfficePaymentProof(
          bucketId: bucketId,
          fileId: fileId,
          fileName: file.name,
          contentType: mimeType,
          path: file.path,
          bytes: file.bytes,
        );
        _proofUploaded = true;
      }
      _idempotencyKey ??= const Uuid().v4();
      final result = await widget.service.submitOfficePayment(
        officeId: officeId,
        planId: planId,
        paymentMethod: _paymentMethod,
        paymentReference: reference,
        proofFileId: fileId,
        uploadIntentId: fileId,
        idempotencyKey: _idempotencyKey!,
      );
      if (!mounted) return;
      setState(() {
        _submitted = true;
        _paymentId = result['paymentId']?.toString();
        _success = 'تم إرسال إثبات الدفع. سيبقى المكتب والاشتراك بانتظار مراجعة المسؤول الأعلى.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _message() {
    if (_error == null && _success == null) return const SizedBox.shrink();
    final isError = _error != null;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isError ? Colors.red.withOpacity(.07) : Colors.green.withOpacity(.07),
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        _error ?? _success!,
        style: TextStyle(color: isError ? Colors.red.shade800 : Colors.green.shade800, fontSize: 12),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Card(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    if (!_enabled && _error == null) return const SizedBox.shrink();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.receipt_long_outlined, color: Colors.teal),
                SizedBox(width: 8),
                Text('الاشتراك وإرسال إثبات الدفع',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ],
            ),
            const SizedBox(height: 8),
            _message(),
            if (!_enabled)
              const Text('خدمة الدفع غير متاحة حالياً.')
            else if (_submitted) ...[
              const Text('حالة الطلب: بانتظار مراجعة المسؤول الأعلى.'),
              if (_paymentId != null)
                SelectableText('رقم طلب الدفع: $_paymentId', textDirection: TextDirection.ltr),
            ] else if (_offices.isEmpty)
              const Text('لا يوجد مكتب بانتظار التفعيل مرتبط بهذا الحساب حالياً.')
            else if (_plans.isEmpty)
              const Text('لا توجد خطط اشتراك نشطة متاحة حالياً.')
            else ...[
              const Text('اختر خطة الاشتراك وأرفق إثبات التحويل. إرسال الطلب لا يفعّل المكتب تلقائياً.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _officeId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'المكتب', border: OutlineInputBorder()),
                items: _offices.map((office) {
                  final id = office['officeId']?.toString() ?? '';
                  final name = office['officeName']?.toString() ?? id;
                  return DropdownMenuItem<String>(value: id, child: Text(name));
                }).toList(),
                onChanged: _busy ? null : (value) => setState(() {
                  _officeId = value;
                  _uploadIntent = null;
                  _proofUploaded = false;
                  _resetSubmissionKey();
                  _error = null;
                }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _planId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'خطة الاشتراك', border: OutlineInputBorder()),
                items: _plans.map((plan) {
                  final id = plan['planId']?.toString() ?? '';
                  return DropdownMenuItem<String>(
                    value: id,
                    child: Text(_planLabel(plan), maxLines: 2, overflow: TextOverflow.ellipsis),
                  );
                }).toList(),
                onChanged: _busy ? null : (value) => setState(() {
                  _planId = value;
                  _resetSubmissionKey();
                }),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _paymentMethod,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'طريقة الدفع', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'bank_transfer', child: Text('تحويل بنكي')),
                  DropdownMenuItem(value: 'mobile_money', child: Text('محفظة إلكترونية')),
                  DropdownMenuItem(value: 'cash', child: Text('نقداً')),
                  DropdownMenuItem(value: 'other', child: Text('طريقة أخرى')),
                ],
                onChanged: _busy ? null : (value) => setState(() {
                  _paymentMethod = value ?? 'bank_transfer';
                  _resetSubmissionKey();
                }),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _reference,
                enabled: !_busy,
                maxLength: 128,
                decoration: const InputDecoration(labelText: 'مرجع التحويل / رقم العملية', border: OutlineInputBorder()),
                onChanged: (_) => _resetSubmissionKey(),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _busy ? null : _pickProof,
                icon: const Icon(Icons.attach_file),
                label: Text(_proofFile == null
                    ? 'اختيار إثبات الدفع (PDF أو صورة)'
                    : 'تغيير الملف: ${{_proofFile!.name}'),
              ),
              if (_proofFile != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'حجم الملف: ${{(_proofFile!.size / (1024 * 1024)).toStringAsFixed(2)} ميجابايت',
                    style: const TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _submit,
                icon: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
                label: Text(_busy ? 'جارٍ رفع الإثبات وإرسال الطلب...' : 'إرسال طلب الاشتراك'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
