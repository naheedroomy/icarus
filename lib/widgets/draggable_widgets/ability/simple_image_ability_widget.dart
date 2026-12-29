import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/const/coordinate_system.dart';
import 'package:icarus/const/placed_classes.dart';
import 'package:icarus/providers/area_ability_opacity_provider.dart';
import 'package:icarus/providers/hovered_delete_target_provider.dart';
import 'package:icarus/widgets/draggable_widgets/ability/inactive_ability_trace.dart';
import 'package:icarus/widgets/mouse_watch.dart';
import 'package:icarus/widgets/draggable_widgets/ability/ability_range_opacity.dart';
import 'package:icarus/widgets/context_menu_region.dart';
import 'package:icarus/const/settings.dart';

class SimpleImageAbilityWidget extends ConsumerWidget {
  const SimpleImageAbilityWidget({
    super.key,
    required this.imagePath,
    required this.size,
    this.rotation,
    this.index,
    required this.id,
    this.landingId,
    this.visualState,
    this.inactiveTraceColor,
    this.watchMouse = true,
    this.contextMenuItems,
  });

  final double size;
  final String imagePath;
  final double? rotation;
  final int? index;
  final String? id;
  final String? landingId;
  final AbilityVisualState? visualState;
  final Color? inactiveTraceColor;
  final bool watchMouse;
  final ContextMenuItemsBuilder? contextMenuItems;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rangeOpacity = AbilityRangeOpacity.of(context);
    final smokeOpacity = ref.watch(smokeOpacityProvider);
    final coordinateSystem = CoordinateSystem.instance;
    final deleteTarget = landingId != null
        ? HoveredDeleteTarget.lineup(id: landingId!, ownerToken: Object())
        : (id?.isNotEmpty ?? false)
            ? HoveredDeleteTarget.ability(id: id!, ownerToken: Object())
            : null;
    final supportsInactiveState = inactiveTraceColor != null;
    final isActive =
        !supportsInactiveState || (visualState?.showRangeFill ?? true);
    final angle = rotation ?? 0;
    // Smoke WebP art has ~60-70% alpha baked in. Above 70%, boost the alpha
    // channel via ColorFilter so 100% renders fully opaque while transparent
    // corners stay transparent; below 70%, fade opacity smoothly down.
    final double alphaGain = smokeOpacity >= 0.70
        ? 1.0 + ((smokeOpacity - 0.70) / 0.30) * 1.5
        : 1.0;
    final double activeOpacity = smokeOpacity >= 0.70
        ? rangeOpacity
        : rangeOpacity * (smokeOpacity / 0.70);
    final Widget smokeArt = alphaGain > 1.001
        ? ColorFiltered(
            colorFilter: ColorFilter.matrix(<double>[
              1, 0, 0, 0, 0,
              0, 1, 0, 0, 0,
              0, 0, 1, 0, 0,
              0, 0, 0, alphaGain, 0,
            ]),
            child: Image.asset(imagePath),
          )
        : Image.asset(imagePath);

    final image = SizedBox(
      width: coordinateSystem.scale(size),
      height: coordinateSystem.scale(size),
      child: Stack(
        fit: StackFit.expand,
        clipBehavior: Clip.none,
        children: [
          AnimatedOpacity(
            key: const ValueKey('image-ability-active-layer'),
            opacity: isActive ? activeOpacity : 0,
            duration: abilityStateTransitionDuration,
            curve: Settings.easeOut,
            child: smokeArt,
          ),
          if (supportsInactiveState)
            AnimatedOpacity(
              key: const ValueKey('image-ability-inactive-layer'),
              opacity: isActive ? 0 : rangeOpacity,
              duration: abilityStateTransitionDuration,
              curve: Settings.easeOut,
              child: InactiveCircleAbilityTrace(
                color: inactiveTraceColor!,
              ),
            ),
          Center(
            child: Opacity(
              key: const ValueKey('image-ability-center-dot'),
              opacity: rangeOpacity,
              child: IgnorePointer(
                child: _CenterDot(
                  size: coordinateSystem.scale(Settings.smokeCenterDotSize),
                ),
              ),
            ),
          ),
          if (supportsInactiveState)
            Center(
              child: Transform.translate(
                offset: Offset(0, coordinateSystem.scale(11)),
                child: Transform.rotate(
                  angle: -angle,
                  child: AbilityStatePill(
                    label: isActive ? 'ORB UP' : 'ORB DOWN',
                    isUp: isActive,
                    accentColor: inactiveTraceColor!,
                    fontSize: coordinateSystem.scale(7.5).clamp(6.5, 11.0),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    final content =
        angle == 0 ? image : Transform.rotate(angle: angle, child: image);

    if (!watchMouse) {
      return content;
    }

    return MouseWatch(
      lineUpLandingId: landingId,
      cursor: SystemMouseCursors.click,
      deleteTarget: deleteTarget,
      contextMenuItems: contextMenuItems,
      child: content,
    );
  }
}

/// Marks a smoke's center, so it can be lined up against a wall corner for a
/// one-way. Faint and light with a dark rim, so it reads on dark and light
/// smoke art alike.
class _CenterDot extends StatelessWidget {
  const _CenterDot({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: size,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Settings.smokeCenterDotFill,
          border: Border.all(
            color: Settings.smokeCenterDotRim,
            width: size * 0.2,
            strokeAlign: BorderSide.strokeAlignOutside,
          ),
        ),
      ),
    );
  }
}
