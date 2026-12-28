import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/const/agents.dart';
import 'package:icarus/const/line_provider.dart';
import 'package:icarus/providers/ability_provider.dart';
import 'package:icarus/providers/action_provider.dart';
import 'package:icarus/providers/agent_provider.dart';
import 'package:icarus/providers/collab/strategy_capabilities_provider.dart';
import 'package:icarus/providers/strategy_page_session_provider.dart';
import 'package:icarus/providers/strategy_provider.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

enum _RemoveAgentScope { currentPage, allPages }

/// Removes all placed instances of [agentType], all abilities belonging to
/// [agentType], and all lineups involving [agentType] on the active page in a
/// single undoable transaction.
void removeAgentAndUtilFromCurrentPage(WidgetRef ref, AgentType agentType) {
  if (!ref.read(currentStrategyCapabilitiesProvider).canEditPages) return;

  final agentIds = ref
      .read(agentProvider)
      .where((agent) => agent.type == agentType)
      .map((agent) => agent.id)
      .toList(growable: false);
  final abilityIds = ref
      .read(abilityProvider)
      .where((ability) => ability.data.type == agentType)
      .map((ability) => ability.id)
      .toList(growable: false);
  final lineUpState = ref.read(lineUpProvider);
  final originIds = lineUpState.origins
      .where((origin) => origin.agent.type == agentType)
      .map((origin) => origin.id)
      .toList(growable: false);
  final landingIds = lineUpState.landings
      .where((landing) => landing.ability.data.type == agentType)
      .map((landing) => landing.id)
      .toList(growable: false);

  if (agentIds.isEmpty &&
      abilityIds.isEmpty &&
      originIds.isEmpty &&
      landingIds.isEmpty) {
    return;
  }

  ref.read(actionProvider.notifier).performTransaction(
    groups: const [
      ActionGroup.agent,
      ActionGroup.ability,
      ActionGroup.lineUp,
    ],
    mutation: () {
      final agentNotifier = ref.read(agentProvider.notifier);
      for (final id in agentIds) {
        agentNotifier.removeAgentAsAction(id);
      }

      final abilityNotifier = ref.read(abilityProvider.notifier);
      for (final id in abilityIds) {
        abilityNotifier.removeAbilityAsAction(id);
      }

      final lineUpNotifier = ref.read(lineUpProvider.notifier);
      for (final id in originIds) {
        lineUpNotifier.deleteOrigin(id);
      }
      for (final id in landingIds) {
        lineUpNotifier.deleteLanding(id);
      }
    },
  );
}

/// Removes all placed instances of [agentType], their abilities, and their
/// lineups across every page in the open strategy, returning to the original
/// page afterwards.
Future<void> removeAgentAndUtilFromAllPages(
  WidgetRef ref,
  AgentType agentType,
) async {
  if (!ref.read(currentStrategyCapabilitiesProvider).canEditPages) return;

  final session = ref.read(strategyPageSessionProvider);
  final originalPageId = session.activePageId;
  final pageIds = List<String>.from(session.availablePageIds);

  if (pageIds.isEmpty) {
    removeAgentAndUtilFromCurrentPage(ref, agentType);
    return;
  }

  // Clear the active page first before switching to other pages.
  if (originalPageId != null) {
    removeAgentAndUtilFromCurrentPage(ref, agentType);
  }

  final strategyNotifier = ref.read(strategyProvider.notifier);
  for (final pageId in pageIds) {
    if (pageId == originalPageId) continue;
    await strategyNotifier.setActivePage(pageId);
    if (ref.read(strategyPageSessionProvider).activePageId != pageId) {
      continue;
    }
    removeAgentAndUtilFromCurrentPage(ref, agentType);
  }

  if (originalPageId != null &&
      ref.read(strategyPageSessionProvider).activePageId != originalPageId) {
    await strategyNotifier.setActivePage(originalPageId);
  }
}

Future<void> showRemoveAgentAndUtilDialog(
  BuildContext context,
  WidgetRef ref,
  AgentData agent,
) async {
  final pageCount =
      ref.read(strategyPageSessionProvider).availablePageIds.length;
  final choice = await showShadDialog<_RemoveAgentScope>(
    context: context,
    builder: (dialogContext) => ShadDialog(
      title: Text('Remove ${agent.name}'),
      description: Text(
        'Remove ${agent.name}, all their utility, and lineups from the current page or all pages in this strategy?',
      ),
      actions: [
        ShadButton.outline(
          onPressed: () => Navigator.of(dialogContext).pop(null),
          child: const Text('Cancel'),
        ),
        ShadButton.destructive(
          onPressed: () =>
              Navigator.of(dialogContext).pop(_RemoveAgentScope.currentPage),
          child: const Text('Current page'),
        ),
        if (pageCount > 1)
          ShadButton.destructive(
            onPressed: () =>
                Navigator.of(dialogContext).pop(_RemoveAgentScope.allPages),
            child: Text('All pages ($pageCount)'),
          ),
      ],
    ),
  );

  if (choice == null) return;
  switch (choice) {
    case _RemoveAgentScope.currentPage:
      removeAgentAndUtilFromCurrentPage(ref, agent.type);
    case _RemoveAgentScope.allPages:
      await removeAgentAndUtilFromAllPages(ref, agent.type);
  }
}
