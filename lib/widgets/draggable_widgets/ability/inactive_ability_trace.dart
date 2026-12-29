import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/const/line_provider.dart';
import 'package:icarus/const/placed_classes.dart';
import 'package:icarus/providers/ability_provider.dart';

const abilityStateTransitionDuration = Duration(milliseconds: 180);

/// 60% opacity for active wall bodies (Viper Toxic Screen, Phoenix Blaze).
Color abilityWallDisplayColor(Color color) => color.withAlpha(153);

const ColorFilter inactiveIconGrayscaleFilter = ColorFilter.matrix(<double>[
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0.2126, 0.7152, 0.0722, 0, 0,
  0, 0, 0, 1, 0,
]);

/// Toggles active/inactive (`showRangeFill`) for a placed ability or lineup
/// landing that supports an inactive state (e.g. Viper wall & Poison Cloud).
void toggleAbilityActiveState(
  WidgetRef ref, {
  String? id,
  String? landingId,
}) {
  if (landingId != null) {
    final landing = ref.read(lineUpProvider).landingById(landingId);
    if (landing == null) return;
    final current = landing.ability.visualState;
    ref.read(lineUpProvider.notifier).updateLandingAbilityVisualState(
          landingId: landingId,
          visualState: current.copyWith(showRangeFill: !current.showRangeFill),
        );
    return;
  }
  if (id == null || id.isEmpty) return;
  final abilities = ref.read(abilityProvider);
  final index = PlacedWidget.getIndexByID(id, abilities);
  if (index < 0) return;
  final current = abilities[index].visualState;
  ref.read(abilityProvider.notifier).updateVisualState(
        index,
        current.copyWith(showRangeFill: !current.showRangeFill),
      );
}

class InactiveCircleAbilityTrace extends StatelessWidget {
  const InactiveCircleAbilityTrace({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      key: const ValueKey('inactive-circle-trace'),
      painter: InactiveCircleAbilityTracePainter(
        color: abilityWallDisplayColor(color),
      ),
    );
  }
}

class InactiveWallAbilityTrace extends StatelessWidget {
  const InactiveWallAbilityTrace({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      key: const ValueKey('inactive-wall-trace'),
      painter: InactiveWallAbilityTracePainter(
        color: abilityWallDisplayColor(color),
      ),
    );
  }
}

class InactiveCircleAbilityTracePainter extends CustomPainter {
  const InactiveCircleAbilityTracePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 2.0;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    const inset = strokeWidth / 2;
    final boundary = Path()
      ..addOval(
        Rect.fromLTWH(
          inset,
          inset,
          math.max(0, size.width - strokeWidth),
          math.max(0, size.height - strokeWidth),
        ),
      );

    _drawDashedPath(canvas, boundary, paint);

    canvas.drawCircle(
      size.center(Offset.zero),
      3,
      Paint()
        ..color = color
        ..style = PaintingStyle.fill,
    );
  }

  @override
  bool shouldRepaint(InactiveCircleAbilityTracePainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

class InactiveWallAbilityTracePainter extends CustomPainter {
  const InactiveWallAbilityTracePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 2.0;
    const inset = strokeWidth / 2;
    final start = Offset(size.width / 2, inset);
    final end = Offset(size.width / 2, size.height - inset);
    final path = Path()
      ..moveTo(start.dx, start.dy)
      ..lineTo(end.dx, end.dy);
    final tracePaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    _drawDashedPath(canvas, path, tracePaint);

    // Small emitter canister dots along the wall (Valorant minimap style).
    final dotFill = Paint()
      ..color = color
      ..style = PaintingStyle.fill;
    final dotRim = Paint()
      ..color = const Color(0xCC09090B)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    const emitterSpacing = 32.0;
    const emitterRadius = 2.6;
    for (double y = emitterSpacing * 0.5;
        y < size.height - emitterRadius;
        y += emitterSpacing) {
      final center = Offset(size.width / 2, y);
      canvas.drawCircle(center, emitterRadius, dotFill);
      canvas.drawCircle(center, emitterRadius, dotRim);
    }
  }

  @override
  bool shouldRepaint(InactiveWallAbilityTracePainter oldDelegate) {
    return oldDelegate.color != color;
  }
}

void _drawDashedPath(
  Canvas canvas,
  Path path,
  Paint paint, {
  double dashLength = 8,
  double gapLength = 5,
}) {
  for (final metric in path.computeMetrics()) {
    double distance = 0;
    while (distance < metric.length) {
      final end = math.min(distance + dashLength, metric.length);
      canvas.drawPath(metric.extractPath(distance, end), paint);
      distance = end + gapLength;
    }
  }
}
