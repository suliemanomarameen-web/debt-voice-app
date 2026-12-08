import 'dart:io';

import 'package:flutter/material.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../services/appwrite_auth_service.dart';
import '../services/device_service.dart';

class DeviceRegistrationManagementSection extends StatefulWidget {
  const DeviceRegistrationManagementSection({
    super.key,
    required this.service,
  });

  final AppwriteAuthService service;

  @override
  State<DeviceRegistrationManagementSection> createState() =>
      _DeviceRegistrationManagementSectionState();
}

class _DeviceRegistrationManagementSectionState
    extends State<DeviceRegistrationManagementSection> {
  bool _loading = true;
  bool _busy = false;
  bool _registrationEnabled = false;
  bool _approvalEnabled = false;
  List<Map<String, dynamic>> _offices = [];
  final Map<String, List<Map<String, dynamic>>> _pendingByOffice = {};
  String? _selectedOfficeId;
  String? _deviceStatus;
  String? _error;
  String? _success;

  List<Map<String, dynamic>> get _activeOffices => _offices
      .where((office) => office['officeStatus'] == 'active')
      .toList(growable: false);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final registrationEnabled =
          await widget.service.isDeviceRegistrationEnabled();
      final approvalEnabled =
          await widget.service.isDeviceRegistrationApprovalEnabled();
      var offices = <Map<String, dynamic>>[];
      if (registrationEnabled) {
        offices = await widget.service.getDeviceRegistrationOffices();
      }
      final active = offices
          .where((office) => office['officeStatus'] == 'active')
          .toList(growable: false);
      final savedOfficeId = await DeviceService.getLicensedOfficeId();
      final selected = active.any(
        (office) => office['officeId'] == _selectedOfficeId,
      )
          ? _selectedOfficeId
          : active.any((office) => office['officeId'] == savedOfficeId)
              ? savedOfficeId
              : (active.length == 1
                  ? active.first['officeId']?.toString()
                  : null);
      final pending = <String, List<Map<String, dynamic>>>{};
      if (approvalEnabled) {
        for (final office in active) {
          if (office['role'] != 'primary_admin') continue;
          final officeId = office['officeId']?.toString();
          if (officeId == null || officeId.isEmpty) continue;
          pending[officeId] =
              await widget.service.listPendingDeviceRequests(officeId: officeId);
        }
      }
      final localStatus = await DeviceService.getStoredDeviceStatus();
      if (!mounted) return;
      setState(() {
        _registrationEnabled = registrationEnabled;
        _approvalEnabled = approvalEnabled;
        _offices = offices;
        _selectedOfficeId = selected;
        _pendingByOffice
          ..clear()
          ..addAll(pending);
        _deviceStatus = localStatus;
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

  String _friendlyError(Object error) {
    final message = error.toString().replaceFirst('Exception: ', '').trim();
    return message.isEmpty || message.length > 220
        ? 'تعذر تحميل بيانات الأجهزة. تحقق من الاتصال ثم حاول مجدداً.'
        : message;
  }

  String _platform() {
    if (Platform.isAndroid) return 'android';
    if (Platform.isIOS) return 'ios';
    if (Platform.isWindows) return 'windows';
    if (Platform.isMacOS) return 'macos';
    if (Platform.isLinux) return 'linux';
    return 'web';
  }

  Future<void> _registerThisDevice() async {
    final officeId = _selectedOfficeId;
    if (_busy || officeId == null || officeId.isEmpty) return;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      final deviceId = await DeviceService.getDeviceId();
      final savedName = await DeviceService.getDeviceName();
      final package = await PackageInfo.fromPlatform();
      final result = await widget.service.registerDevice(
        officeId: officeId,
        deviceInstallationId: deviceId,
        deviceName: savedName?.trim().isNotEmpty == true
            ? savedName!.trim()
            : (Platform.isAndroid ? 'جهاز Android' : 'جهاز الهاتف'),
        appVersion: package.version,
        platform: _platform(),
      );
      final status = result['deviceStatus']?.toString() ?? 'pending';
      await DeviceService.setLicensedOfficeId(officeId);
      await DeviceService.setDeviceStatus(status);
      if (!mounted) return;
      setState(() {
        _deviceStatus = status;
        _success = status == 'authorized'
            ? 'تم تسجيل هذا الجهاز واعتماده.'
            : 'تم إرسال طلب تسجيل الجهاز إلى المسؤول الأساسي للمكتب.';
      });
      await _load();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decide(
    String officeId,
    String deviceId, {
    required bool approve,
  }) async {
    String? reason;
    if (!approve) {
      final controller = TextEditingController();
      reason = await showDialog<String>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('رفض طلب الجهاز'),
          content: TextField(
            controller: controller,
            autofocus: true,
            minLines: 2,
            maxLines: 4,
            maxLength: 500,
            decoration: const InputDecoration(
              labelText: 'سبب الرفض',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                final value = controller.text.trim();
                if (value.length < 3) return;
                Navigator.pop(dialogContext, value);
              },
              child: const Text('تأكيد الرفض'),
            ),
          ],
        ),
      );
      controller.dispose();
      if (reason == null) return;
    }
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _success = null;
    });
    try {
      await widget.service.decideDeviceRegistration(
        deviceId: deviceId,
        approve: approve,
        reason: reason,
      );
      if (!mounted) return;
      setState(() {
        _success = approve ? 'تم اعتماد الجهاز.' : 'تم رفض طلب الجهاز.';
      });
      await _load();
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _friendlyError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _statusLabel(String? status) {
    switch (status) {
      case null:
        return 'غير مسجل';
      case 'authorized':
        return 'معتمد';
      case 'pending':
        return 'بانتظار موافقة المسؤول الأساسي';
      case 'rejected':
        return 'مرفوض';
      case 'revoked':
        return 'ملغى';
      default:
        return 'غير مسجل';
    }
  }

  Widget _messages() {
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
        style: TextStyle(
          color: isError ? Colors.red.shade800 : Colors.green.shade800,
          fontSize: 12,
        ),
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
    if (!_registrationEnabled && !_approvalEnabled) {
      return const SizedBox.shrink();
    }
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Row(
              children: [
                Icon(Icons.devices_other, color: Colors.teal),
                SizedBox(width: 8),
                Text(
                  'تسجيل الأجهزة وإدارتها',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _messages(),
            if (_registrationEnabled) ...[
              const Text(
                'اربط هذا الهاتف بمكتبك. إذا كانت السياسة تتطلب موافقة يظل الجهاز بانتظار قرار المسؤول الأساسي.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 10),
              if (_activeOffices.isEmpty)
                const Text('لا توجد مكاتب نشطة مرتبطة بهذا الحساب.')
              else ...[
                DropdownButtonFormField<String>(
                  value: _selectedOfficeId,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'المكتب',
                    border: OutlineInputBorder(),
                  ),
                  items: _activeOffices.map((office) {
                    final id = office['officeId']?.toString() ?? '';
                    final name = office['officeName']?.toString();
                    return DropdownMenuItem<String>(
                      value: id,
                      child: Text(name?.isNotEmpty == true ? name! : id),
                    );
                  }).toList(),
                  onChanged: _busy
                      ? null
                      : (value) async {
                          setState(() {
                            _selectedOfficeId = value;
                            _deviceStatus = null;
                          });
                          if (value != null && value.isNotEmpty) {
                            await DeviceService.setLicensedOfficeId(value);
                          } else {
                            await DeviceService.clearLicensedOfficeId();
                          }
                        },
                ),
                const SizedBox(height: 8),
                Text(
                  'حالة هذا الجهاز: ${_statusLabel(_deviceStatus)}',
                  style: const TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                FilledButton.icon(
                  onPressed: _busy || _selectedOfficeId == null
                      ? null
                      : _registerThisDevice,
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.phonelink_setup),
                  label: const Text('تسجيل هذا الجهاز'),
                ),
              ],
            ],
            if (_approvalEnabled) ...[
              const Divider(height: 24),
              const Text(
                'طلبات الأجهزة المعلّقة في مكاتبك',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              ..._activeOffices
                  .where((office) => office['role'] == 'primary_admin')
                  .expand((office) {
                final officeId = office['officeId']?.toString() ?? '';
                final officeName = office['officeName']?.toString() ?? officeId;
                final requests = _pendingByOffice[officeId] ?? const [];
                return [
                  if (requests.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 4),
                      child: Text(
                        officeName,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ...requests.map((request) {
                    final deviceId = request['deviceId']?.toString() ?? '';
                    final deviceName =
                        request['deviceName']?.toString() ?? 'جهاز جديد';
                    final platform = request['platform']?.toString() ?? '';
                    final version = request['appVersion']?.toString() ?? '';
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        border: Border.all(color: Colors.grey.shade300),
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(deviceName, style: const TextStyle(fontWeight: FontWeight.bold)),
                          Text(
                            [platform, version].where((v) => v.isNotEmpty).join(' · '),
                            style: const TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: FilledButton(
                                  onPressed: _busy || deviceId.isEmpty
                                      ? null
                                      : () => _decide(officeId, deviceId, approve: true),
                                  child: const Text('اعتماد'),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _busy || deviceId.isEmpty
                                      ? null
                                      : () => _decide(officeId, deviceId, approve: false),
                                  child: const Text('رفض'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  }),
                ];
              }),
              if (!_activeOffices.any((office) => office['role'] == 'primary_admin'))
                const Text(
                  'لا تملك صفة المسؤول الأساسي في أي مكتب؛ يمكنك متابعة حالة أجهزتك فقط.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
            ],
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy ? null : _load,
                icon: const Icon(Icons.refresh),
                label: const Text('تحديث حالة الأجهزة'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
