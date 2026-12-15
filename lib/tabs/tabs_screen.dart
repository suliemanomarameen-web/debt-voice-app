import 'package:flutter/material.dart';
import 'debts_tab.dart';
import 'customers_tab.dart';
import 'transactions_tab.dart';
import 'logs_tab.dart';
import 'settings_tab.dart';

class TabsScreen extends StatefulWidget {
  static final GlobalKey<_TabsScreenState> globalKey = GlobalKey<_TabsScreenState>();

  const TabsScreen({super.key});

  static void openTab(int index) {
    globalKey.currentState?._selectTab(index);
  }
  @override
  State<TabsScreen> createState() => _TabsScreenState();
}

class _TabsScreenState extends State<TabsScreen> {
  int _currentIndex = 0;

  void _selectTab(int i) {
    if (i < 0 || i > 4) return;
    setState(() => _currentIndex = i);
    if (i == 2) {
      Future.delayed(const Duration(milliseconds: 100), () {
        final state = TransactionsTab.globalKey.currentState;
        if (state != null && state.mounted) state.reload();
      });
    }
    if (i == 3) {
      Future.delayed(const Duration(milliseconds: 100), () {
        final state = LogsTab.globalKey.currentState;
        if (state != null && state.mounted) state.reload();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: IndexedStack(
          index: _currentIndex,
          children: [
            const DebtsTab(),
            const CustomersTab(),
            // 🆕 استخدام globalKey الموحّد
            TransactionsTab(key: TransactionsTab.globalKey),
            // 🆕 استخدام globalKey الموحّد
            LogsTab(key: LogsTab.globalKey),
            const SettingsTab(),
          ],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _currentIndex,
          onDestinationSelected: _selectTab,
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.book_outlined),
              selectedIcon: Icon(Icons.book),
              label: 'دفتر الديون',
            ),
            const NavigationDestination(
              icon: Icon(Icons.people_outline),
              selectedIcon: Icon(Icons.people),
              label: 'الحسابات',
            ),
            const NavigationDestination(
              icon: Icon(Icons.receipt_long_outlined),
              selectedIcon: Icon(Icons.receipt_long),
              label: 'العمليات',
            ),
            // 🆕 تبويب السجل مع شارة التنبيهات
            const NavigationDestination(
              icon: LogsTabIcon(selected: false),
              selectedIcon: LogsTabIcon(selected: true),
              label: 'السجل',
            ),
            const NavigationDestination(
              icon: Icon(Icons.settings_outlined),
              selectedIcon: Icon(Icons.settings),
              label: 'الإعدادات',
            ),
          ],
        ),
      ),
    );
  }
}
