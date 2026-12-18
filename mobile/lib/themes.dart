/// Lighting themes (user JSON spec, versions 5 and 2).
///
/// Assumption (stated to the user): auto-switch at local noon --
/// before 12:00 the cold hi-tech LED theme (v5), from 12:00 the
/// golden-hour theme (v2). A manual override cycles Auto/Cold/Golden.
///
/// The JSON palettes define 8 zones (8x8 board); boards go up to
/// 12x12, so four extra harmonious zones are appended per theme
/// (teal, indigo, coral pink, lime -- distinct hues/lightness).
library;

import 'package:material_ui/material_ui.dart';

class LightingTheme {
  const LightingTheme({
    required this.name,
    required this.base,
    required this.surround,
    required this.zones,
    required this.highlight,
    required this.shadow,
    required this.crown,
    required this.xMark,
  });

  final String name;
  final Color base;
  final Color surround;
  final List<Color> zones;
  final Color highlight; // key-light colour, NE bevel / gloss
  final Color shadow; // SW bevel / shadow tint
  final Color crown;
  final Color xMark;
}

const coldTheme = LightingTheme(
  name: 'Cold LED',
  base: Color(0xFF2B3036),
  surround: Color(0xFF3B4046),
  zones: [
    Color(0xFF1B9E4B),
    Color(0xFF1E6FD9),
    Color(0xFF7B3FD6),
    Color(0xFFF07D1A),
    Color(0xFFD92B2B),
    Color(0xFF29A8DF),
    Color(0xFFE8C825),
    Color(0xFFC8329B),
    Color(0xFF12B5A5), // +4 to 12x12
    Color(0xFF5B5BD6),
    Color(0xFFFF6B9D),
    Color(0xFFA3C614),
  ],
  highlight: Color(0xFFE8F2FF),
  shadow: Color(0xFF1A2026),
  crown: Color(0xFFD8AE48),
  xMark: Color(0xFF4A4E54),
);

const goldenTheme = LightingTheme(
  name: 'Golden hour',
  base: Color(0xFF1F1D1B),
  surround: Color(0xFF2E2A27),
  zones: [
    Color(0xFF208E4A),
    Color(0xFF1D5BB8),
    Color(0xFF6C34B5),
    Color(0xFFE6781E),
    Color(0xFFC92A2A),
    Color(0xFF2499C7),
    Color(0xFFE0B92B),
    Color(0xFFB82F8A),
    Color(0xFF1FA08C), // +4 to 12x12
    Color(0xFF5550B8),
    Color(0xFFD95F7A),
    Color(0xFF93B81E),
  ],
  highlight: Color(0xFFFFB866),
  shadow: Color(0xFF17120E),
  crown: Color(0xFFE5B542),
  xMark: Color(0xFF3B3734),
);

/// Cold before local noon, golden from noon on.
LightingTheme themeForTime([DateTime? now]) {
  final t = now ?? DateTime.now();
  return t.hour < 12 ? coldTheme : goldenTheme;
}
