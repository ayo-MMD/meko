import 'dart:async';

import 'package:flutter/material.dart';

import '../services/vehicle_session.dart';
import '../ui/theme/meko_colors.dart';
import '../ui/theme/meko_text_styles.dart';
import 'bookings/appointments_page.dart';
import 'diagnostic/fault_list_page.dart';
import 'home/home_page.dart';
import 'settings/settings_page.dart';

/// Main navigation shell — wraps the 4 bottom-nav tabs.
///
/// Tabs: Home, Fault list, Appointments, Settings.
/// Each tab maintains its own widget so state is preserved when switching.
///
/// Loads the customer's saved faults and fuel economy on open, and shows the
/// number of unread faults on the Fault list tab.
class MainShell extends StatefulWidget {
  const MainShell({super.key, this.initialIndex = 0, this.session});

  /// Which tab to show initially (0 = Home, 1 = Fault list, etc.)
  final int initialIndex;

  /// Defaults to [VehicleSession.instance]; injectable for tests.
  final VehicleSession? session;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  late int _currentIndex;
  late final VehicleSession _session =
      widget.session ?? VehicleSession.instance;

  late final List<Widget> _pages = [
    HomePage(session: _session),
    FaultListPage(session: _session),
    const AppointmentsPage(),
    SettingsPage(session: _session),
  ];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    unawaited(_session.loadSavedData());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: _pages),
      bottomNavigationBar: ListenableBuilder(
        listenable: _session,
        builder: (context, _) => _navigationBar(_session.unreadFaultCount),
      ),
    );
  }

  Widget _navigationBar(int unreadFaults) {
    Widget faultIcon(IconData icon) => Badge(
      isLabelVisible: unreadFaults > 0,
      label: Text('$unreadFaults'),
      backgroundColor: MekoColors.severityHigh,
      child: Icon(icon),
    );
    return BottomNavigationBar(
      currentIndex: _currentIndex,
      onTap: (index) => setState(() => _currentIndex = index),
      type: BottomNavigationBarType.fixed,
      backgroundColor: MekoColors.surface,
      selectedItemColor: MekoColors.primary,
      unselectedItemColor: MekoColors.iconInactive,
      selectedLabelStyle: MekoTextStyles.navLabel,
      unselectedLabelStyle: MekoTextStyles.navLabel,
      items: [
        const BottomNavigationBarItem(
          icon: Icon(Icons.home_outlined),
          activeIcon: Icon(Icons.home),
          label: 'Home',
        ),
        BottomNavigationBarItem(
          icon: faultIcon(Icons.warning_amber_outlined),
          activeIcon: faultIcon(Icons.warning_amber_rounded),
          label: 'Fault list',
        ),
        const BottomNavigationBarItem(
          icon: Icon(Icons.calendar_today_outlined),
          activeIcon: Icon(Icons.calendar_today),
          label: 'Appointm...',
        ),
        const BottomNavigationBarItem(
          icon: Icon(Icons.settings_outlined),
          activeIcon: Icon(Icons.settings),
          label: 'Settings',
        ),
      ],
    );
  }
}
