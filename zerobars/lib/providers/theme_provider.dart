import 'package:flutter/material.dart';
import '../services/storage_service.dart';

class ThemeProvider extends ChangeNotifier {
  bool isDark = false;

  ThemeProvider() {
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    final saved = await StorageService.getItem('theme_mode');

    isDark = saved == 'dark';

    notifyListeners();
  }

  Future<void> toggle() async {
    isDark = !isDark;

    // Update the UI immediately.
    notifyListeners();

    // Persist the selected theme.
    await StorageService.setItem(
      'theme_mode',
      isDark ? 'dark' : 'light',
    );
  }

  ThemeData get themeData => isDark ? _darkTheme : _lightTheme;

  static final ThemeData _lightTheme = ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: const Color(0xFFF8F6F2),
    fontFamily: 'SF Pro Display',
  );

  static final ThemeData _darkTheme = ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF0A0910),
    fontFamily: 'SF Pro Display',
  );
}
