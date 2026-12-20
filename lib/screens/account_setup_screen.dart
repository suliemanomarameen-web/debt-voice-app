import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../services/accountants_service.dart';
import '../services/accountant_service.dart';
import '../services/crypto_service.dart';
import '../services/device_service.dart';
import '../services/gdrive_service.dart';
import '../services/sync_authorization_service.dart';
import '../services/sync_service.dart';
import 'link_to_primary_screen.dart';

/// يحجب واجهة التطبيق حتى يتم توثيق المحاسب والجهاز محلياً.
class AccountSetupGate extends StatefulWidget {
  final Widget child;
  const AccountSetupGate({super.key, required this.child});

  @override
  State<AccountSetupGate> createState() => _AccountSetupGateState();
}

class _AccountSetupGateState extends State<AccountSetupGate> {
  bool _checking = true;
  bool _verified = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final ok = await SyncAuthorizationService.isLocallyVerified();
    if (!mounted) return;
    setState(() {
      _verified = ok;
      _checking = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_checking) {
      return const Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(body: Center(child: CircularProgressIndicator())),
      );
    }
    if (_verified) return widget.child;
    return AccountSetupScreen(onCompleted: _refresh);
  }
}

class AccountSetupScreen extends StatefulWidget {
  final Future<void> Function() onCompleted;
  const AccountSetupScreen({super.key, required this.onCompleted});

  @override
  State<AccountSetupScreen> createState() => _AccountSetupScreenState();
}

class _AccountSetupScreenState extends State<AccountSetupScreen> {
  bool _busy = false;
  String? _email;
  String? _message;
  bool _messageIsError = true;

  @override
  void initState() {
    super.initState();
    _restoreSelectedGoogleAccount();
  }

  Future<void> _restoreSelectedGoogleAccount() async {
    if (!GDriveService.isSignedIn) {
      await GDriveService.trySilentSignIn();
    }
    if (!mounted) return;
    setState(() => _email = GDriveService.userEmail);
  }

  Future<void> _signIn() async {
    setState(() { _busy = true; _message = null; });
    final error = await GDriveService.signInWithError();
    if (!mounted) return;
    setState(() {
      _busy = false;
      _email = GDriveService.userEmail;
      _message = error;
      _messageIsError = error != null;
    });
  }

  Future<void> _linkExisting() async {
    if (!GDriveService.isSignedIn) {
      await _signIn();
      if (!GDriveService.isSignedIn || !mounted) return;
    }
    final linked = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const LinkToPrimaryScreen()),
    );
    if (linked == true) await widget.onCompleted();
  }

  Future<void> _createPrimary() async {
    if (!GDriveService.isSignedIn || GDriveService.userEmail == null) {
      setState(() => _message = 'سجّل الدخول بحساب Google أولاً.');
      return;
    }
    final nameCtrl = TextEditingController();
    final codeCtrl = TextEditingController();
    final passwordCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    String? dialogError;
    final hasPassword = await CryptoService.isEncryptionEnabled();

    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            title: const Text('إنشاء مساحة جديدة — محاسب أساسي'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'اسم المحاسب الأساسي *',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: codeCtrl,
                    maxLength: 5,
                    textCapitalization: TextCapitalization.characters,
                    decoration: const InputDecoration(
                      labelText: 'رمز المحاسب',
                      border: OutlineInputBorder(),
                      counterText: '',
                    ),
                  ),
                  if (!hasPassword) ...[
                    const SizedBox(height: 10),
                    TextField(
                      controller: passwordCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'كلمة مرور تشفير المزامنة *',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: confirmCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'تأكيد كلمة مرور التشفير *',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ] else
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                        'سيتم استخدام إعداد التشفير الموجود على هذا الجهاز.',
                        style: TextStyle(color: Colors.green, fontSize: 12),
                      ),
                    ),
                  if (dialogError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(dialogError!,
                          style: const TextStyle(color: Colors.red)),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: _busy ? null : () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: _busy ? null : () {
                  final name = nameCtrl.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() => dialogError = 'اسم المحاسب مطلوب.');
                    return;
                  }
                  if (!hasPassword &&
                      (passwordCtrl.text.length < 6 ||
                       passwordCtrl.text != confirmCtrl.text)) {
                    setDialogState(() => dialogError =
                        'أدخل كلمة مرور لا تقل عن 6 أحرف وأكدها بشكل صحيح.');
                    return;
                  }
                  Navigator.pop(ctx, true);
                },
                child: const Text('إنشاء'),
              ),
            ],
          ),
        ),
      ),
    );
    if (result != true || !mounted) return;

    setState(() { _busy = true; _message = null; });
    try {
      final myEmail = GDriveService.userEmail!.trim().toLowerCase();
      final myDeviceId = await DeviceService.getDeviceId();
      final existingPrimary = AccountantsService.getAll().where((a) =>
          a.isPrimary &&
          a.email?.trim().toLowerCase() == myEmail &&
          a.deviceId == myDeviceId).toList();

      if (existingPrimary.isEmpty) {
        if (await AccountantsService.hasAnyAccountants()) {
          throw StateError(
            'توجد سجلات محاسبين بالفعل. لا يمكن إنشاء مساحة جديدة فوقها؛ '
            'استخدم خيار الانضمام أو استعادة مساحة المحاسب الأساسي.',
          );
        }
        final ownedFile = await GDriveService.getSyncFileId();
        final sharedFile = await GDriveService.findSharedSyncFileId();
        if (ownedFile != null || sharedFile != null) {
          throw StateError(
            'عُثر على ملف مزامنة موجود. استخدم خيار الانضمام أو استعادة الحساب.',
          );
        }

        final workspaceId = const Uuid().v4();
        await DeviceService.setWorkspaceId(workspaceId);
        await DeviceService.setPrimaryEmail(myEmail);
        await DeviceService.setPrimaryDeviceId(myDeviceId);
        if (!hasPassword) {
          await CryptoService.setMasterPassword(passwordCtrl.text);
        }
        await DeviceService.setDeviceStatus(DeviceService.statusAuthorized);

        final permissions = Map<String, bool>.from(
          Accountant.defaultPermissions,
        )..updateAll((key, value) => true);
        final add = await AccountantsService.addAccountant(
          name: nameCtrl.text.trim(),
          code: codeCtrl.text.trim(),
          email: myEmail,
          deviceId: myDeviceId,
          permissions: permissions,
          isPrimary: true,
        );
        if (add['success'] != true) {
          throw StateError(
              add['message'] as String? ?? 'تعذر إنشاء المحاسب الأساسي.');
        }
        await AccountantService.setAccountantName(nameCtrl.text.trim());
      } else {
        // استكمال رفع أول ملف بعد انقطاع سابق دون إنشاء مساحة أو محاسب مكرر.
        await DeviceService.setPrimaryDeviceId(myDeviceId);
        await DeviceService.setPrimaryEmail(myEmail);
        await DeviceService.setDeviceStatus(DeviceService.statusAuthorized);
        await AccountantsService.updateAccountant(
          id: existingPrimary.single.id,
          deviceId: myDeviceId,
          status: 'active',
        );
      }

      final created = await SyncService.initializePrimaryWorkspace();
      if (!created) {
        await DeviceService.setDeviceStatus(DeviceService.statusPending);
        throw StateError(
          'تم حفظ بيانات التأسيس، لكن تعذر إنشاء ملف المزامنة المشفّر. '
          'تحقق من Google Drive ثم أعد المحاولة.',
        );
      }
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = 'تم إنشاء مساحة البيانات وتوثيق المحاسب الأساسي بنجاح.';
        _messageIsError = false;
      });
      await widget.onCompleted();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message = e.toString().replaceFirst('Bad state: ', '');
        _messageIsError = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('توثيق المحاسب والجهاز')),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(20),
            children: [
              const Icon(Icons.verified_user_outlined,
                  size: 64, color: Colors.teal),
              const SizedBox(height: 14),
              const Text(
                'قبل استخدام التطبيق يجب توثيق المحاسب والجهاز.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              const Text(
                'تسجيل الدخول إلى Google وحده لا يمنح صلاحية المحاسب ولا يسمح بالمزامنة.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey, height: 1.5),
              ),
              const SizedBox(height: 22),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.account_circle, color: Colors.blue),
                  title: Text(_email ?? 'لم يتم اختيار حساب Google'),
                  subtitle: const Text('حساب Google المستخدم في هذا التطبيق'),
                  trailing: TextButton(
                    onPressed: _busy ? null : _signIn,
                    child: const Text('اختيار'),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy || !GDriveService.isSignedIn
                    ? null : _linkExisting,
                icon: const Icon(Icons.link),
                label: const Text('الانضمام إلى مساحة موجودة / استعادة هاتف'),
                style: FilledButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52)),
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _busy || !GDriveService.isSignedIn
                    ? null : _createPrimary,
                icon: const Icon(Icons.admin_panel_settings),
                label: const Text('إنشاء مساحة جديدة كمحاسب أساسي'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 52)),
              ),
              if (_busy) ...[
                const SizedBox(height: 18),
                const Center(child: CircularProgressIndicator()),
              ],
              if (_message != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: (_messageIsError ? Colors.red : Colors.green)
                        .withOpacity(0.10),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _message!,
                    style: TextStyle(
                      color: _messageIsError ? Colors.red : Colors.green,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
