import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/const/agents.dart';
import 'package:icarus/const/settings.dart';
import 'package:icarus/const/transition_data.dart';
import 'package:icarus/l10n/l10n.dart';
import 'package:icarus/providers/strategy_provider.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

List<ShadContextMenuItem> buildAdjacentPageCopyMenuItems(
  WidgetRef ref,
  String widgetId,
) {
  if (widgetId.isEmpty) return const [];
  final notifier = ref.read(strategyProvider.notifier);
  return _copyMenuItems(
    ref.read(l10nProvider),
    notifier.copyDirectionsForPlacedWidget(widgetId),
    (direction) => notifier.copyPlacedWidgetToAdjacentPage(
      widgetId: widgetId,
      direction: direction,
    ),
    followingCount: notifier.followingPageCountForPlacedWidget(widgetId),
    copyToFollowing: () =>
        notifier.copyPlacedWidgetToFollowingPages(widgetId: widgetId),
  );
}

/// The same items for the lineups [linkIds]: every lineup at the spot the
/// user right-clicked, copied together with the spots they aim at.
List<ShadContextMenuItem> buildLineUpAdjacentPageCopyMenuItems(
  WidgetRef ref,
  Set<String> linkIds,
) {
  if (linkIds.isEmpty) return const [];
  final notifier = ref.read(strategyProvider.notifier);
  return _copyMenuItems(
    ref.read(l10nProvider),
    notifier.copyDirectionsForLineUps(linkIds),
    (direction) => notifier.copyLineUpsToAdjacentPage(
      linkIds: linkIds,
      direction: direction,
    ),
    followingCount: notifier.followingPageCountForLineUps(linkIds),
    copyToFollowing: () =>
        notifier.copyLineUpsToFollowingPages(linkIds: linkIds),
  );
}

List<ShadContextMenuItem> _copyMenuItems(
  AppLocalizations l10n,
  List<PageTransitionDirection> directions,
  Future<PageCopyResult> Function(PageTransitionDirection direction) copyTo, {
  required int followingCount,
  required Future<PageCopyResult> Function() copyToFollowing,
}) {
  Future<void> copy(PageTransitionDirection direction) async {
    final result = await copyTo(direction);
    switch (result) {
      case PageCopyResult.alreadyThere:
        Settings.showToast(
          message: direction == PageTransitionDirection.forward
              ? l10n.canvasItemNextPageAlreadyHasIt
              : l10n.canvasItemPreviousPageAlreadyHasIt,
          backgroundColor: Settings.tacticalVioletTheme.primary,
        );
      case PageCopyResult.copied ||
            PageCopyResult.unavailable ||
            PageCopyResult.toldOnScreen:
        break;
    }
  }

  Future<void> copyAllFollowing() async {
    final result = await copyToFollowing();
    if (result == PageCopyResult.alreadyThere) {
      Settings.showToast(
        message: 'All following pages already have this item.',
        backgroundColor: Settings.tacticalVioletTheme.primary,
      );
    }
  }

  return [
    if (directions.contains(PageTransitionDirection.backward))
      ShadContextMenuItem(
        leading: const Icon(LucideIcons.arrowUp, size: 16),
        child: Text(l10n.canvasItemCopyToPreviousPage),
        onPressed: () => copy(PageTransitionDirection.backward),
      ),
    if (directions.contains(PageTransitionDirection.forward))
      ShadContextMenuItem(
        leading: const Icon(LucideIcons.arrowDown, size: 16),
        child: Text(l10n.canvasItemCopyToNextPage),
        onPressed: () => copy(PageTransitionDirection.forward),
      ),
    if (followingCount > 1)
      ShadContextMenuItem(
        leading: const Icon(LucideIcons.chevronsDown, size: 16),
        child: const Text('Copy to all following pages'),
        onPressed: copyAllFollowing,
      ),
  ];
}

List<ShadContextMenuItem> buildAgentWithUtilFollowingCopyMenuItem(
  WidgetRef ref, {
  required String agentWidgetId,
  required AgentType agentType,
}) {
  if (agentWidgetId.isEmpty) return const [];
  final notifier = ref.read(strategyProvider.notifier);
  final followingCount =
      notifier.followingPageCountForPlacedWidget(agentWidgetId);
  if (followingCount < 1) return const [];
  return [
    ShadContextMenuItem(
      leading: const Icon(LucideIcons.chevronsDown, size: 16),
      child: Text(
        followingCount == 1
            ? 'Copy agent & utility to next page'
            : 'Copy agent & utility to all following pages',
      ),
      onPressed: () async {
        final result = await notifier.copyAgentAndUtilToFollowingPages(
          agentWidgetId: agentWidgetId,
          agentType: agentType,
        );
        if (result == PageCopyResult.alreadyThere) {
          Settings.showToast(
            message: followingCount == 1
                ? 'Next page already has this agent & utility.'
                : 'All following pages already have this agent & utility.',
            backgroundColor: Settings.tacticalVioletTheme.primary,
          );
        }
      },
    ),
  ];
}
