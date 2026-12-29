import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

const double defaultAreaAbilityOpacity = 0.60;
const double minAreaAbilityOpacity = 0.10;
const double maxAreaAbilityOpacity = 1.00;
const String _prefsKey = 'icarus.area_ability_opacity';

/// User-configurable fill opacity (`0.10`–`1.00`) for rectangular/beam area
/// abilities (`SquareAbility` and `ResizableSquareAbility`), excluding
/// `CenterSquareAbility` (Astra's Cosmic Divide).
final areaAbilityOpacityProvider =
    NotifierProvider<AreaAbilityOpacityNotifier, double>(
  AreaAbilityOpacityNotifier.new,
);

class AreaAbilityOpacityNotifier extends Notifier<double> {
  bool _loaded = false;

  @override
  double build() {
    if (!_loaded) {
      _loaded = true;
      unawaited(_load());
    }
    return defaultAreaAbilityOpacity;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getDouble(_prefsKey);
      if (saved != null) {
        state = saved.clamp(minAreaAbilityOpacity, maxAreaAbilityOpacity);
      }
    } catch (_) {
      // Keep default if storage is unavailable.
    }
  }

  void setOpacity(double value) {
    final clamped = value.clamp(minAreaAbilityOpacity, maxAreaAbilityOpacity);
    if (state == clamped) return;
    state = clamped;
    unawaited(_save(clamped));
  }

  Future<void> _save(double value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_prefsKey, value);
    } catch (_) {
      // Ignore persistence failures.
    }
  }
}
