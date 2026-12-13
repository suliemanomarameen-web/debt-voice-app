import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../services/appwrite_auth_service.dart';
import '../services/office_license_service.dart';
import '../services/office_member_invitation_service.dart';
import '../widgets/office_payment_submission_section.dart';

class LicenseAccountScreen extends StatefulWidget {
  const LicenseAccountScreen({super.key});

  @override
  State<LicenseAccountScreen> createState() => _LicenseAccountScreenState();
}

class _LicenseAccountScreenState extends State<LicenseAccountScreen> {
  final _service = AppwriteAuthService.instance;
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _officeName = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  final _inviteEmail = TextEditingController();
  final _inviteToken = TextEditingController();

  LicensingUser? _user;
  bool _loading = true;
  bool _busy = false;
  bool _registerMode = false;
  bool _registrationEnabled = false;
  bool _officeInvitationsEnabled = false;
  bool _showPassword = false;
  String? _error;
  String? _success;
  String? _requestId;
  String? _registrationSnapshot;
  String? _registrationIdempotencyKey;
  List<Map<String, dynamic>> _requests = [];
  Map<String, dynamic>? _licenseAccess;
  bool _checkingLicense = false;
  String? _licenseError;
  String? _createdInvitationToken;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    _officeName.dispose();
    _phone.dispose();
    _address.dispose();
    _inviteEmail.dispose();
    _inviteToken.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    try {
      final user = await _service.initialize();
      var enabled = false;
      var invitationsEnabled = false;
      var requests = <Map<String, dynamic>>[];
      if (user != null) {
        enabled = await _service.isRegistrationSubmissionEnabled();
        invitationsEnabled = await _service.isOfficeMemberInvitationsEnabled();
        if (enabled) {
          try { requests = await _service.listMyRegistrationRequests(); } catch (_) {}
        }
      }
      if (!mounted) return;
      setState(() {
        _user = user;
        _registrationEnabled = enabled;
        _officeInvitationsEnabled = invitationsEnabled;
        _requests = requests;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _friendlyError(error);
      });
    }
  }

  Future<void> _authenticate() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      final user = _registerMode
          ? await _service.signUp(
              name: _name.text,
              email: _email.text,
              password: _password.text,
            )
          : await _service.signIn(
              email: _email.text,
              password: _password.text,
            );
      final enabled = await _service.isRegistrationSubmissionEnabled();
      final invitationsEnabled = await _service.isOfficeMemberInvitationsEnabled();
      var requests = <Map<String, dynamic>>[];
      if (enabled) {
        try { requests = await _service.listMyRegistrationRequests(); } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _user = user;
        _registrationEnabled = enabled;
        _officeInvitationsEnabled = invitationsEnabled;
        _requests = requests;
        _password.clear();
        _success = _registerMode
            ? 'تم إنشاء الحساب وتسجيل الدخول.'
            : 'تم تسجيل الدخول بنجاح.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshLicense() async {
    if (_checkingLicense) return;
    setState(() { _checkingLicense = true; _licenseError = null; });
    try {
      final access = await OfficeLicenseService.instance.refresh();
      if (!mounted) return;
      setState(() => _licenseAccess = access);
    } catch (error) {
      if (!mounted) return;
      setState(() => _licenseError = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _checkingLicense = false);
    }
  }

  Future<void> _createAccountantInvitation() async {
    if (_busy) return;
    setState(() { _busy = true; _error = null; _success = null; _createdInvitationToken = null; });
    try {
      final result = await OfficeMemberInvitationService.instance
          .createAccountantInvitation(email: _inviteEmail.text);
      if (!mounted) return;
      setState(() {
        _createdInvitationToken = result['invitationToken']?.toString();
        _success = 'تم إنشاء دعوة المحاسب. شارك الرمز مع صاحب البريد المدعو فقط.';
        _inviteEmail.clear();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _acceptAccountantInvitation() async {
    if (_busy) return;
    if (_inviteToken.text.trim().isEmpty) {
      setState(() => _error = 'أدخل رمز الدعوة أولاً.');
      return;
    }
    setState(() { _busy = true; _error = null; _success = null; });
    try {
      await OfficeMemberInvitationService.instance.acceptAccountantInvitation(
        invitationToken: _inviteToken.text,
      );
      if (!mounted) return;
      setState(() {
        _inviteToken.clear();
        _success = 'تم قبول الدعوة وإضافة الحساب كمحاسب في المكتب.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signOut() async {
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      await _service.signOut();
      if (!mounted) return;
      setState(() {
        _user = null;
        _registrationEnabled = false;
        _officeInvitationsEnabled = false;
        _requests = [];
        _licenseAccess = null;
        _licenseError = null;
        _createdInvitationToken = null;
        _inviteToken.clear();
        _requestId = null;
        _success = 'تم تسجيل الخروج.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submitRegistration() async {
    if (_busy) return;
    if (_officeName.text.trim().isEmpty) {
      setState(() => _error = 'اكتب اسم المكتب أولاً.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
      _requestId = null;
    });
    final snapshot = jsonEncode([
      _officeName.text.trim(),
      _phone.text.trim(),
      _address.text.trim(),
    ]);
    if (_registrationIdempotencyKey == null || _registrationSnapshot != snapshot) {
      _registrationSnapshot = snapshot;
      _registrationIdempotencyKey = 'registration-${const Uuid().v4()}';
    }
    try {
      final result = await _service.submitRegistrationRequest(
        officeName: _officeName.text,
        phone: _phone.text,
        address: _address.text,
        idempotencyKey: _registrationIdempotencyKey,
      );
      var requests = <Map<String, dynamic>>[];
      try { requests = await _service.listMyRegistrationRequests(); } catch (_) {}
      if (!mounted) return;
      setState(() {
        _requests = requests;
        _requestId = result['registrationRequestId']?.toString();
        _success = 'تم إرسال طلب تسجيل المكتب. سيبقى الطلب قيد المراجعة.';
        _registrationSnapshot = null;
        _registrationIdempotencyKey = null;
        _officeName.clear();
        _phone.clear();
        _address.clear();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _requestStatusLabel(String? status) {
    switch (status) {
      case 'pending':
        return 'قيد المراجعة';
      case 'approved':
        return 'تم قبول الطلب؛ بانتظار التفعيل';
      case 'rejected':
        return 'مرفوض';
      default:
        return 'حالة غير معروفة';
    }
  }

  Widget _requestHistoryCard(Map<String, dynamic> request) {
    final status = request['status']?.toString();
    final createdAt = request['createdAt']?.toString() ?? '';
    final officeName = request['officeName']?.toString() ?? 'مكتب بدون اسم';
    final rejectionReason = request['rejectionReason']?.toString() ?? '';
    final color = status == 'approved'
        ? Colors.green
        : status == 'rejected'
            ? Colors.red
            : Colors.orange;
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: Icon(
          status == 'approved'
              ? Icons.check_circle_outline
              : status == 'rejected'
                  ? Icons.cancel_outlined
                  : Icons.hourglass_empty,
          color: color,
        ),
        title: Text(officeName),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_requestStatusLabel(status)),
            if (createdAt.isNotEmpty)
              Text('تاريخ الطلب: ${createdAt.length >= 10 ? createdAt.substring(0, 10) : createdAt}'),
            if (status == 'rejected' && rejectionReason.isNotEmpty)
              Text('السبب: $rejectionReason', style: const TextStyle(color: Colors.red)),
          ],
        ),
        isThreeLine: status == 'rejected' && rejectionReason.isNotEmpty,
      ),
    );
  }

  String _friendlyError(Object error) {
    final text = error.toString().replaceFirst('Exception: ', '').trim();
    if (text.isEmpty) return 'حدث خطأ غير متوقع. حاول مرة أخرى.';
    if (text.contains('user_already_exists')) return 'هذا البريد مسجل مسبقاً؛ استخدم تسجيل الدخول.';
    if (text.contains('user_invalid_credentials')) return 'البريد الإلكتروني أو كلمة المرور غير صحيحة.';
    if (text.contains('user_password')) return 'كلمة المرور غير مقبولة. استخدم 8 أحرف على الأقل.';
    if (text.length > 240) return 'تعذر إكمال العملية. تحقق من الاتصال ثم حاول مرة أخرى.';
    return text;
  }

  Widget _message() {
    if (_error == null && _success == null) return const SizedBox.shrink();
    final isError = _error != null;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isError ? Colors.red.withOpacity(.08) : Colors.green.withOpacity(.08),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: isError ? Colors.red.shade200 : Colors.green.shade200),
      ),
      child: Text(
        _error ?? _success!,
        style: TextStyle(
          color: isError ? Colors.red.shade800 : Colors.green.shade800,
          fontSize: 13,
        ),
      ),
    );
  }

  InputDecoration _decoration(String label, IconData icon) {
    return InputDecoration(
      labelText: label,
      prefixIcon: Icon(icon),
      border: const OutlineInputBorder(),
      isDense: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('حساب المكتب والتراخيص')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _message(),
                  if (_user == null) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Icon(Icons.verified_user_outlined, size: 42, color: Colors.teal),
                            const SizedBox(height: 8),
                            Text(
                              _registerMode ? 'إنشاء حساب Appwrite' : 'تسجيل الدخول',
                              textAlign: TextAlign.center,
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 16),
                            if (_registerMode) ...[
                              TextField(
                                controller: _name,
                                textInputAction: TextInputAction.next,
                                decoration: _decoration('الاسم الكامل', Icons.person_outline),
                              ),
                              const SizedBox(height: 12),
                            ],
                            TextField(
                              controller: _email,
                              keyboardType: TextInputType.emailAddress,
                              textInputAction: TextInputAction.next,
                              autocorrect: false,
                              decoration: _decoration('البريد الإلكتروني', Icons.email_outlined),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _password,
                              obscureText: !_showPassword,
                              textInputAction: TextInputAction.done,
                              decoration: _decoration('كلمة المرور', Icons.lock_outline).copyWith(
                                suffixIcon: IconButton(
                                  onPressed: () => setState(() => _showPassword = !_showPassword),
                                  icon: Icon(_showPassword ? Icons.visibility_off : Icons.visibility),
                                ),
                              ),
                              onSubmitted: (_) { _authenticate(); },
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _busy ? null : _authenticate,
                              child: _busy
                                  ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                                  : Text(_registerMode ? 'إنشاء الحساب' : 'دخول'),
                            ),
                            TextButton(
                              onPressed: _busy ? null : () => setState(() {
                                _registerMode = !_registerMode;
                                _error = null;
                                _success = null;
                              }),
                              child: Text(_registerMode ? 'لديك حساب؟ تسجيل الدخول' : 'ليس لديك حساب؟ إنشاء حساب'),
                            ),
                            const Text(
                              'هذا الحساب مخصص لهوية المكتب في نظام التراخيص، ولا يغيّر كلمة مرور قفل التطبيق المحلي.',
                              textAlign: TextAlign.center,
                              style: TextStyle(fontSize: 11, color: Colors.grey),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ] else ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Row(
                              children: [
                                Icon(Icons.account_circle, color: Colors.teal, size: 32),
                                SizedBox(width: 8),
                                Text('الحساب متصل', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Text(_user!.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                            Text(_user!.email, textDirection: TextDirection.ltr),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                Icon(
                                  _user!.emailVerified ? Icons.verified : Icons.info_outline,
                                  size: 16,
                                  color: _user!.emailVerified ? Colors.green : Colors.orange,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  _user!.emailVerified ? 'البريد موثّق' : 'البريد لم يتم توثيقه بعد',
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ],
                            ),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: _busy ? null : _signOut,
                                icon: const Icon(Icons.logout),
                                label: const Text('تسجيل الخروج'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('حالة ترخيص المكتب والجهاز',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                            const SizedBox(height: 8),
                            if (_licenseAccess != null) ...[
                              Text('المكتب: ${_licenseAccess!['officeId'] ?? '—'}'),
                              Text('حالة الجهاز: ${_licenseAccess!['deviceStatus'] ?? '—'}'),
                              Text('حالة الترخيص: ${_licenseAccess!['access'] ?? '—'}'),
                              if (_licenseAccess!['subscriptionEndsAt'] != null)
                                Text('انتهاء الاشتراك: ${_licenseAccess!['subscriptionEndsAt']}'),
                            ] else
                              const Text('لم يتم التحقق من ترخيص هذا الجهاز بعد.',
                                  style: TextStyle(color: Colors.grey)),
                            if (_licenseError != null) ...[
                              const SizedBox(height: 6),
                              Text(_licenseError!, style: const TextStyle(color: Colors.red)),
                            ],
                            const SizedBox(height: 10),
                            OutlinedButton.icon(
                              onPressed: _checkingLicense ? null : _refreshLicense,
                              icon: _checkingLicense
                                  ? const SizedBox(width: 16, height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2))
                                  : const Icon(Icons.verified_user_outlined),
                              label: Text(_checkingLicense ? 'جارٍ التحقق...' : 'التحقق من الترخيص وتسجيل الجهاز'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (_officeInvitationsEnabled) ...[
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text('دعوات أعضاء المكتب',
                                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                            const SizedBox(height: 6),
                            const Text(
                              'يستطيع المسؤول الأساسي دعوة محاسب. بعد إنشاء الدعوة انسخ الرمز وشاركه مع صاحب البريد المحدد. يجب أن يسجل المحاسب الدخول بالبريد نفسه وأن يكون موثقاً.',
                              style: TextStyle(fontSize: 12, color: Colors.grey),
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _inviteEmail,
                              keyboardType: TextInputType.emailAddress,
                              autocorrect: false,
                              decoration: _decoration('بريد المحاسب الإلكتروني', Icons.email_outlined),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed: _busy || !_user!.emailVerified ? null : _createAccountantInvitation,
                              icon: const Icon(Icons.person_add_alt_1),
                              label: const Text('إنشاء دعوة محاسب'),
                            ),
                            if (_createdInvitationToken != null) ...[
                              const SizedBox(height: 8),
                              const Text('رمز الدعوة — انسخه وشاركه مع المحاسب فقط:',
                                  style: TextStyle(fontWeight: FontWeight.w600)),
                              SelectableText(_createdInvitationToken!,
                                  textDirection: TextDirection.ltr),
                            ],
                            const Divider(height: 24),
                            TextField(
                              controller: _inviteToken,
                              autocorrect: false,
                              decoration: _decoration('رمز الدعوة المستلم', Icons.key_outlined),
                            ),
                            const SizedBox(height: 8),
                            FilledButton.icon(
                              onPressed: _busy || !_user!.emailVerified ? null : _acceptAccountantInvitation,
                              icon: const Icon(Icons.group_add_outlined),
                              label: const Text('قبول دعوة المحاسب'),
                            ),
                            if (!_user!.emailVerified)
                              const Text('يجب توثيق البريد الإلكتروني أولاً قبل إرسال الدعوات أو قبولها.',
                                  style: TextStyle(color: Colors.orange, fontSize: 12)),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    ] else ...[
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Text(
                            'خدمة دعوات أعضاء المكتب غير مفعّلة على الخادم حالياً.',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    OfficePaymentSubmissionSection(service: _service),
                    const SizedBox(height: 12),
                    if (_registrationEnabled) ...[
                      if (_requests.isNotEmpty) ...[
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 8),
                          child: Text('طلبات التسجيل السابقة', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                        ),
                        ..._requests.map(_requestHistoryCard),
                      ],
                      Card(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const Text('طلب تسجيل مكتب', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                              const SizedBox(height: 8),
                              const Text(
                                'إرسال الطلب لا يفعّل المكتب. بعد المراجعة سيبقى المكتب والاشتراك بانتظار اعتماد الدفع أو المنحة المجانية.',
                                style: TextStyle(fontSize: 12, color: Colors.grey),
                              ),
                              const SizedBox(height: 14),
                              TextField(
                                controller: _officeName,
                                textInputAction: TextInputAction.next,
                                decoration: _decoration('اسم المكتب', Icons.business_outlined),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _phone,
                                keyboardType: TextInputType.phone,
                                textInputAction: TextInputAction.next,
                                decoration: _decoration('رقم الهاتف (اختياري)', Icons.phone_outlined),
                              ),
                              const SizedBox(height: 10),
                              TextField(
                                controller: _address,
                                textInputAction: TextInputAction.done,
                                decoration: _decoration('العنوان (اختياري)', Icons.location_on_outlined),
                              ),
                              const SizedBox(height: 14),
                              FilledButton.icon(
                                onPressed: _busy ? null : _submitRegistration,
                                icon: const Icon(Icons.send),
                                label: _busy
                                    ? const Text('جارٍ الإرسال...')
                                    : const Text('إرسال طلب التسجيل'),
                              ),
                              if (_requestId != null) ...[
                                const SizedBox(height: 10),
                                SelectableText('رقم الطلب: $_requestId', textDirection: TextDirection.ltr),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ] else ...[
                      const Card(
                        child: Padding(
                          padding: EdgeInsets.all(16),
                          child: Column(
                            children: [
                              Icon(Icons.hourglass_empty, color: Colors.orange, size: 32),
                              SizedBox(height: 8),
                              Text(
                                'استقبال طلبات تسجيل المكاتب غير متاح حالياً',
                                style: TextStyle(fontWeight: FontWeight.bold),
                                textAlign: TextAlign.center,
                              ),
                              SizedBox(height: 6),
                              Text(
                                'تم تجهيز ربط الحساب، وسيظهر نموذج الطلب بعد تفعيل الخدمة الآمنة على الخادم.',
                                style: TextStyle(fontSize: 12, color: Colors.grey),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ],
              ),
      ),
    );
  }
}
