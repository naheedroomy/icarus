import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:icarus/collab/convex_strategy_repository.dart';
import 'package:icarus/const/settings.dart';
import 'package:icarus/l10n/l10n.dart';
import 'package:icarus/providers/collab/remote_library_provider.dart';
import 'package:icarus/providers/folder_provider.dart';
import 'package:icarus/providers/library_navigation_provider.dart';
import 'package:icarus/providers/library_workspace_provider.dart';
import 'package:icarus/providers/strategy_provider.dart';
import 'package:icarus/services/strategy_route_path.dart';
import 'package:icarus/services/web_url_sync.dart';
import 'package:icarus/strategy/local_library_view.dart';
import 'package:icarus/strategy/strategy_page_models.dart';
import 'package:shadcn_ui/shadcn_ui.dart';

/// Looks up a cloud strategy's actual containing folder from Convex so the
/// breadcrumb stays accurate after a hard reload or quick-switcher jump.
final _cloudStrategyFolderIdProvider =
    FutureProvider.autoDispose.family<String?, String>((ref, strategyId) async {
  try {
    final inventory =
        await ref.read(convexStrategyRepositoryProvider).fetchInventory();
    return inventory.strategies[strategyId];
  } catch (_) {
    return null;
  }
});

/// Clickable folder breadcrumb bar shown in the top-left of the strategy
/// viewer/editor, matching [LibraryBreadcrumb]. Clicking any crumb exits the
/// strategy (respecting unsaved-changes guards) and lands directly in that
/// folder or library root.
class StrategyBreadcrumb extends ConsumerWidget {
  const StrategyBreadcrumb({
    super.key,
    required this.onLeave,
  });

  /// Runs the strategy view's normal leave flow and returns `true` if the user
  /// actually left (i.e. did not cancel an unsaved-changes prompt).
  final Future<bool> Function() onLeave;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final strategy = ref.watch(
      strategyProvider.select(
        (s) => (id: s.strategyId, name: s.strategyName, source: s.source),
      ),
    );
    final isCloud = strategy.source == StrategySource.cloud;
    final store = isCloud ? LibraryWorkspace.cloud : LibraryWorkspace.local;
    final tab = ref.watch(libraryTabProvider);
    final pathFolders = _pathFolders(ref, strategy.id, isCloud);
    final parentFolder = pathFolders.isNotEmpty ? pathFolders.last : null;

    Future<void> leaveAndGoTo({String? folderId}) async {
      final left = await onLeave();
      if (!left) return;
      if (folderId == null) {
        final navigation = ref.read(libraryNavigationProvider);
        if (tab == LibraryTab.shared) {
          navigation.showShared();
        } else {
          navigation.showLibrary();
        }
      } else {
        ref
            .read(folderProvider.notifier)
            .openFolder(folderId: folderId, store: store);
      }
    }

    final rootLabel = tab == LibraryTab.shared
        ? context.l10n.libraryBreadcrumbSharedWithMe
        : context.l10n.libraryTabMyLibrary;
    final strategyName = strategy.name?.trim();
    if (strategy.id != null && strategy.id!.isNotEmpty) {
      syncWebHashRoute(
        buildStrategyViewPath(
          folderNames: [for (final folder in pathFolders) folder.name],
          strategyName: strategyName,
          strategyId: strategy.id!,
        ),
      );
    }

    return Container(
      key: const ValueKey('strategy-breadcrumb'),
      height: 36,
      padding: const EdgeInsets.fromLTRB(4, 0, 12, 0),
      decoration: BoxDecoration(
        color: Settings.tacticalVioletTheme.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Settings.tacticalVioletTheme.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ShadIconButton.ghost(
            width: 28,
            height: 28,
            foregroundColor: Settings.tacticalVioletTheme.mutedForeground,
            hoverForegroundColor: Settings.tacticalVioletTheme.foreground,
            onPressed: () => leaveAndGoTo(folderId: parentFolder?.id),
            icon: const Icon(LucideIcons.chevronLeft300, size: 18),
          ),
          const SizedBox(width: 4),
          ShadBreadcrumb(
            lastItemTextColor: Settings.tacticalVioletTheme.foreground,
            textStyle: ShadTheme.of(context).textTheme.small,
            children: [
              ShadBreadcrumbLink(
                textStyle: ShadTheme.of(context).textTheme.small,
                onPressed: () => leaveAndGoTo(folderId: null),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(rootLabel),
                ),
              ),
              for (final folder in pathFolders)
                ShadBreadcrumbLink(
                  textStyle: ShadTheme.of(context).textTheme.small,
                  onPressed: () => leaveAndGoTo(folderId: folder.id),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Text(folder.name),
                  ),
                ),
              if (strategyName != null && strategyName.isNotEmpty)
                Text(
                  strategyName,
                  style: ShadTheme.of(context).textTheme.small.copyWith(
                        color: Settings.tacticalVioletTheme.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  List<Folder> _pathFolders(
    WidgetRef ref,
    String? strategyId,
    bool isCloud,
  ) {
    if (isCloud) {
      final cloudFolders =
          (ref.watch(cloudAllFoldersProvider).valueOrNull ?? const [])
              .map((entry) => entry.folder)
              .toList(growable: false);
      final resolvedFolderId = strategyId != null
          ? ref.watch(_cloudStrategyFolderIdProvider(strategyId)).valueOrNull
          : null;
      final folderId = resolvedFolderId ??
          ref
              .read(folderProvider.notifier)
              .currentFolderIdForWorkspace(LibraryWorkspace.cloud);
      if (folderId == null) return const [];
      Folder? current =
          cloudFolders.where((item) => item.id == folderId).firstOrNull;
      final path = <Folder>[];
      while (current != null) {
        path.insert(0, current);
        final parentId = current.parentID;
        current = parentId == null
            ? null
            : cloudFolders.where((item) => item.id == parentId).firstOrNull;
      }
      return path;
    }

    final folderId = (strategyId != null
            ? ref.watch(localLibraryViewProvider).strategy(strategyId)?.folderId
            : null) ??
        ref
            .read(folderProvider.notifier)
            .currentFolderIdForWorkspace(LibraryWorkspace.local);
    if (folderId == null) return const [];
    final folders = ref.read(folderProvider.notifier);
    final folder = folders.findLocalFolderByID(folderId);
    if (folder == null) return const [];
    return folders
        .getFullPathIDs(folder)
        .map(folders.findLocalFolderByID)
        .whereType<Folder>()
        .toList(growable: false);
  }
}
