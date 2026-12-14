import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';
import 'package:printing/printing.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/customer.dart';
import '../models/transaction.dart';
import '../db/database_helper.dart';

class PdfService {
  static const int _transactionsPerPage = 20;

  /// إنشاء كشف حساب PDF (عن طريق تحويل Widget إلى صورة)
  static Future<File> generateStatement(
    Customer customer, {
    DateTime? fromDate,
    DateTime? toDate,
    String fontName = 'Tajawal',
  }) async {
    final db = DatabaseHelper.instance;
    final allTx = await db.customerTransactions(customer.id!);

    // ===== إعدادات عرض =====
    final prefs = await SharedPreferences.getInstance();
    final hideCategory = prefs.getBool('pdf_hide_category') ?? false;
    final hideAccountType = prefs.getBool('pdf_hide_account_type') ?? false;
    final showCodes = prefs.getBool('pdf_show_codes') ?? true;

    // ===== 1. الرصيد الافتتاحي =====
    double openingBalance = 0;
    if (fromDate != null) {
      final fromStart = DateTime(fromDate.year, fromDate.month, fromDate.day);
      for (final t in allTx) {
        final d = DateTime.parse(t.createdAt);
        if (d.isBefore(fromStart)) {
          if (t.type == 'debt') {
            openingBalance += t.amount;
          } else {
            openingBalance -= t.amount;
          }
        }
      }
    }

    // ===== 2. فلترة المعاملات =====
    List<Transaction> tx = allTx;
    if (fromDate != null) {
      final fromStart = DateTime(fromDate.year, fromDate.month, fromDate.day);
      tx = tx.where((t) {
        final d = DateTime.parse(t.createdAt);
        return !d.isBefore(fromStart);
      }).toList();
    }
    if (toDate != null) {
      final toEnd = DateTime(
        toDate.year,
        toDate.month,
        toDate.day,
        23,
        59,
        59,
      );
      tx = tx.where((t) {
        final d = DateTime.parse(t.createdAt);
        return !d.isAfter(toEnd);
      }).toList();
    }

    // ===== 3. تقسيم المعاملات لصفحات =====
    final List<List<Transaction>> pages = [];
    if (tx.isEmpty) {
      pages.add([]);
    } else {
      for (int i = 0; i < tx.length; i += _transactionsPerPage) {
        final end = (i + _transactionsPerPage < tx.length)
            ? i + _transactionsPerPage
            : tx.length;
        pages.add(tx.sublist(i, end));
      }
    }

    // ===== 4. إنشاء PDF =====
    final doc = pw.Document();

    for (int pageIndex = 0; pageIndex < pages.length; pageIndex++) {
      final pageTx = pages[pageIndex];
      final isFirstPage = pageIndex == 0;
      final isLastPage = pageIndex == pages.length - 1;

      final widget = _buildStatementWidget(
        customer: customer,
        transactions: pageTx,
        fromDate: fromDate,
        toDate: toDate,
        openingBalance: openingBalance,
        totalTransactions: tx.length,
        pageNumber: pageIndex + 1,
        totalPages: pages.length,
        isFirstPage: isFirstPage,
        isLastPage: isLastPage,
        hideCategory: hideCategory,
        hideAccountType: hideAccountType,
        showCodes: showCodes,
      );

      final imageBytes = await _widgetToImage(widget);
      final image = pw.MemoryImage(imageBytes);

      doc.addPage(
        pw.Page(
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(15),
          build: (context) => pw.Center(
            child: pw.Image(
              image,
              width: 565,
              fit: pw.BoxFit.contain,
            ),
          ),
        ),
      );
    }

    // ===== 5. حفظ الملف =====
    final dir = await getApplicationDocumentsDirectory();
    final safeName =
        customer.name.replaceAll(RegExp(r'[^\w\u0600-\u06FF]'), '_');
    final file = File(
      '${dir.path}/statement_${safeName}_${DateTime.now().millisecondsSinceEpoch}.pdf',
    );
    await file.writeAsBytes(await doc.save());

    return file;
  }

  /// تحويل Widget إلى صورة PNG
  static Future<Uint8List> _widgetToImage(Widget widget) async {
    final repaintBoundary = RenderRepaintBoundary();

    final view = ui.PlatformDispatcher.instance.views.first;
    final renderView = RenderView(
      view: view,
      child: RenderPositionedBox(
        alignment: Alignment.topCenter,
        child: repaintBoundary,
      ),
      configuration: ViewConfiguration(
        logicalConstraints: BoxConstraints(
          maxWidth: view.physicalSize.width / view.devicePixelRatio,
          maxHeight: view.physicalSize.height / view.devicePixelRatio,
        ),
        devicePixelRatio: view.devicePixelRatio,
      ),
    );

    final pipelineOwner = PipelineOwner();
    final buildOwner = BuildOwner(focusManager: FocusManager());

    pipelineOwner.rootNode = renderView;
    renderView.prepareInitialFrame();

    final rootElement = RenderObjectToWidgetAdapter<RenderBox>(
      container: repaintBoundary,
      child: widget,
    ).attachToRenderTree(buildOwner);

    buildOwner.buildScope(rootElement);
    buildOwner.finalizeTree();

    pipelineOwner.flushLayout();
    pipelineOwner.flushCompositingBits();
    pipelineOwner.flushPaint();

    final image = await repaintBoundary.toImage(pixelRatio: 2.5);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  }

  /// بناء الإيصال كـ Widget
  static Widget _buildStatementWidget({
    required Customer customer,
    required List<Transaction> transactions,
    required double openingBalance,
    required int totalTransactions,
    required int pageNumber,
    required int totalPages,
    required bool isFirstPage,
    required bool isLastPage,
    required bool hideCategory,
    required bool hideAccountType,
    required bool showCodes,
    DateTime? fromDate,
    DateTime? toDate,
  }) {
    const bgColor = Color(0xFFFAFAFA);
    const cardColor = Colors.white;
    const primaryGreen = Color(0xFF1B6B3A);
    const textDark = Color(0xFF1F2937);
    const textGray = Color(0xFF6B7280);

    double totalDebt = 0;
    double totalPaid = 0;
    for (final t in transactions) {
      if (t.type == 'debt') {
        totalDebt += t.amount;
      } else {
        totalPaid += t.amount;
      }
    }

    final closingBalance = openingBalance + totalDebt - totalPaid;
    final isFiltered = fromDate != null || toDate != null;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        width: 800,
        padding: const EdgeInsets.all(14),
        color: bgColor,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // ===== Header =====
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: primaryGreen,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'كشف حساب',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      if (totalPages > 1)
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.white24,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'صفحة $pageNumber / $totalPages',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    customer.name,
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _formatDate(DateTime.now()),
                    style: const TextStyle(color: Colors.white70, fontSize: 10),
                  ),
                  if (isFiltered) ...[
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: Colors.white24,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        'الفترة: ${fromDate != null ? _formatDate(fromDate) : "البداية"} - ${toDate != null ? _formatDate(toDate) : "اليوم"}',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 9),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 8),

            // ===== معلومات العميل =====
            if (isFirstPage) ...[
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFE5E7EB)),
                ),
                child: Column(
                  children: [
                    _row('الاسم', customer.name, textDark, textGray),
                    if (customer.phone != null && customer.phone!.isNotEmpty)
                      _row('الهاتف', customer.phone!, textDark, textGray),
                    if (!hideCategory)
                      _row('التصنيف', _categoryLabel(customer.category),
                          textDark, textGray),
                    if (!hideAccountType)
                      _row('النوع',
                          _accountTypeLabel(customer.accountType),
                          textDark, textGray),
                  ],
                ),
              ),
              const SizedBox(height: 8),

              // ===== الرصيد =====
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: closingBalance > 0
                      ? const Color(0xFFFEF2F2)
                      : const Color(0xFFF0FDF4),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: closingBalance > 0
                        ? const Color(0xFFFCA5A5)
                        : const Color(0xFF86EFAC),
                    width: 2,
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      isFiltered ? 'الرصيد الختامي' : 'الرصيد المتبقي',
                      style: TextStyle(fontSize: 11, color: textGray),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${closingBalance.toStringAsFixed(0)} ريال',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                        color: closingBalance > 0
                            ? const Color(0xFFB91C1C)
                            : const Color(0xFF15803D),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),

              // ===== الرصيد الافتتاحي =====
              if (isFiltered) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: const Color(0xFF93C5FD)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.history,
                          color: Color(0xFF2563EB), size: 16),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          'الرصيد السابق (قبل الفترة)',
                          style: TextStyle(
                            fontSize: 11,
                            color: textDark,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      Text(
                        '${openingBalance.toStringAsFixed(0)} ريال',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFF2563EB),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
              ],

              // ===== الإجماليات =====
              Row(
                children: [
                  Expanded(
                    child: _miniStatCard('ديون الفترة', totalDebt,
                        const Color(0xFFDC2626), textDark, textGray),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _miniStatCard('مدفوع الفترة', totalPaid,
                        const Color(0xFF16A34A), textDark, textGray),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],

            // ===== جدول المعاملات =====
            if (transactions.isNotEmpty)
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFFE5E7EB)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isFirstPage && totalPages > 1
                          ? 'سجل المعاملات ($totalTransactions) - صفحة $pageNumber'
                          : 'سجل المعاملات (${transactions.length})',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                        color: textDark,
                      ),
                    ),
                    const SizedBox(height: 6),
                    // ===== رأس الجدول =====
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 5),
                      decoration: BoxDecoration(
                        color: primaryGreen,
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Row(
                        children: [
                          const Expanded(
                            flex: 2,
                            child: Text('التاريخ',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 10)),
                          ),
                          const Expanded(
                            flex: 1,
                            child: Text('النوع',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 10)),
                          ),
                          const Expanded(
                            flex: 2,
                            child: Text('المبلغ',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 10)),
                          ),
                          if (showCodes)
                            const Expanded(
                              flex: 2,
                              child: Text('الرمز',
                                  style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 10)),
                            ),
                          const Expanded(
                            flex: 4,
                            child: Text('الأصناف / البيان',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 10)),
                          ),
                        ],
                      ),
                    ),
                    // ===== صفوف البيانات =====
                    ...transactions.asMap().entries.map((entry) {
                      final i = entry.key;
                      final t = entry.value;
                      final isDebt = t.type == 'debt';
                      final isReturn = t.items.startsWith('مرتجع');

                      String typeLabel;
                      if (isReturn) {
                        typeLabel = 'مرتجع';
                      } else if (isDebt) {
                        typeLabel = 'دين';
                      } else {
                        typeLabel = 'سداد';
                      }

                      final items = t.items.isEmpty
                          ? '-'
                          : t.items.replaceFirst(RegExp(r'^مرتجع:?\s*'), '');

                      return Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 4),
                        decoration: BoxDecoration(
                          color: i % 2 == 0
                              ? const Color(0xFFF9FAFB)
                              : Colors.white,
                          border: const Border(
                            bottom: BorderSide(
                              color: Color(0xFFE5E7EB),
                              width: 0.5,
                            ),
                          ),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: Text(
                                _formatDateShort(t.createdAt),
                                style:
                                    TextStyle(fontSize: 9, color: textDark),
                              ),
                            ),
                            Expanded(
                              flex: 1,
                              child: Text(
                                typeLabel,
                                style:
                                    TextStyle(fontSize: 9, color: textDark),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                '${t.amount.toStringAsFixed(0)} ${t.currency}',
                                style:
                                    TextStyle(fontSize: 9, color: textDark),
                              ),
                            ),
                            if (showCodes)
                              Expanded(
                                flex: 2,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 4, vertical: 1),
                                  decoration: (t.code != null &&
                                          t.code!.isNotEmpty)
                                      ? BoxDecoration(
                                          color: const Color(0xFFEFF6FF),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                          border: Border.all(
                                            color: const Color(0xFF93C5FD),
                                            width: 0.5,
                                          ),
                                        )
                                      : null,
                                  child: Text(
                                    (t.code != null && t.code!.isNotEmpty)
                                        ? t.code!
                                        : '-',
                                    style: TextStyle(
                                      fontSize: 9,
                                      fontWeight: FontWeight.bold,
                                      color: (t.code != null &&
                                              t.code!.isNotEmpty)
                                          ? const Color(0xFF2563EB)
                                          : textGray,
                                    ),
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ),
                            Expanded(
                              flex: 4,
                              child: Text(
                                items,
                                style:
                                    TextStyle(fontSize: 9, color: textDark),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                  ],
                ),
              ),

            // ===== Footer =====
            if (isLastPage) ...[
              const SizedBox(height: 8),
              Center(
                child: Column(
                  children: [
                    const Text('🌟', style: TextStyle(fontSize: 16)),
                    const SizedBox(height: 2),
                    Text(
                      'شكراً لتعاملكم معنا',
                      style: TextStyle(fontSize: 10, color: textGray),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static Widget _row(
      String label, String value, Color textColor, Color labelColor) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 70,
            child: Text(
              '$label:',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: labelColor,
              ),
            ),
          ),
          Expanded(
            child: Text(value,
                style: TextStyle(fontSize: 10, color: textColor)),
          ),
        ],
      ),
    );
  }

  static Widget _miniStatCard(
      String label, double value, Color color, Color textColor, Color labelColor) {
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withOpacity(0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 9, color: labelColor)),
          const SizedBox(height: 2),
          Text(
            '${value.toStringAsFixed(0)} ريال',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
        ],
      ),
    );
  }


  /// Creates a printable PDF from the already formatted Arabic text statement.
  /// Pages are rendered through Flutter first so Arabic shaping remains intact.
  static Future<void> printTextStatement(
    String customerName,
    String statement,
  ) async {
    final lines = statement.split('\n');
    const linesPerPage = 17;
    final pages = <String>[];
    for (var i = 0; i < lines.length; i += linesPerPage) {
      final end = (i + linesPerPage < lines.length)
          ? i + linesPerPage
          : lines.length;
      pages.add(lines.sublist(i, end).join('\n'));
    }

    final doc = pw.Document();
    for (final pageText in pages) {
      final widget = Directionality(
        textDirection: TextDirection.rtl,
        child: Container(
          width: 330,
          padding: const EdgeInsets.all(12),
          color: Colors.white,
          child: Text(
            pageText,
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 13,
              height: 1.35,
              color: Colors.black,
            ),
          ),
        ),
      );
      final bytes = await _widgetToImage(widget);
      final image = pw.MemoryImage(bytes);
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(20),
        build: (_) => pw.Center(
          child: pw.Image(image, fit: pw.BoxFit.contain),
        ),
      ));
    }

    final safeName =
        customerName.replaceAll(RegExp(r'[^\w\u0600-\u06FF]'), '_');
    final dir = await getApplicationDocumentsDirectory();
    final file = File(
      '${dir.path}/statement_text_${safeName}_${DateTime.now().millisecondsSinceEpoch}.pdf',
    );
    await file.writeAsBytes(await doc.save());
    await Printing.layoutPdf(
      onLayout: (_) async => file.readAsBytes(),
      name: 'كشف حساب ${customerName}',
    );
  }

  static Future<void> share(File file, String customerName) async {
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/pdf')],
      text: 'كشف حساب $customerName',
      subject: 'كشف حساب $customerName',
    );
  }

  static String _formatDate(DateTime dt) {
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
  }

  static String _formatDateShort(String iso) {
    try {
      final dt = DateTime.parse(iso);
      return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
    } catch (_) {
      return iso;
    }
  }

  static String _categoryLabel(String cat) {
    return {
      'normal': 'عادي',
      'vip': 'VIP',
      'new': 'جديد',
      'blocked': 'محظور',
      'family': 'عائلة',
    }[cat] ?? 'عادي';
  }

  static String _accountTypeLabel(String t) {
    return {
      'customer': 'عميل',
      'supplier': 'مورد',
      'other': 'أخرى',
    }[t] ?? 'عميل';
  }
}
