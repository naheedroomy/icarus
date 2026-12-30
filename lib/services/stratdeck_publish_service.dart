import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:icarus/collab/cloud_library_models.dart';
import 'package:icarus/collab/collab_models.dart';
import 'package:icarus/collab/convex_strategy_repository.dart';
import 'package:icarus/const/placed_media_dimensions.dart';
import 'package:icarus/const/settings.dart';
import 'package:icarus/providers/auth_provider.dart';
import 'package:icarus/providers/collab/cloud_media_cache_provider.dart';
import 'package:icarus/providers/collab/remote_library_provider.dart';
import 'package:icarus/providers/folder_provider.dart';
import 'package:icarus/providers/library_workspace_provider.dart';
import 'package:icarus/providers/strategy_image_source.dart';
import 'package:icarus/providers/strategy_provider.dart';
import 'package:icarus/screenshot/capture_images.dart';
import 'package:icarus/screenshot/page_screenshot.dart';
import 'package:icarus/services/local_image_file.dart';
import 'package:icarus/strategy/local_library_view.dart';
import 'package:icarus/strategy/strategy_import_export.dart';
import 'package:icarus/strategy/strategy_page_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

String? _currentIcarusAuthHeader() {
  try {
    final token = Supabase.instance.client.auth.currentSession?.accessToken;
    if (token != null && token.isNotEmpty) {
      return 'Bearer $token';
    }
  } catch (_) {}
  return null;
}

Map<String, String> _publishHeaders(String token, {bool json = false}) {
  final userAuth = _currentIcarusAuthHeader();
  return {
    if (json) 'Content-Type': 'application/json',
    'Authorization': 'Bearer $token',
    if (userAuth != null) 'X-Icarus-Auth': userAuth,
  };
}

const String _compiledStratdeckPublishUrl = String.fromEnvironment(
  'ICARUS_STRATDECK_PUBLISH_URL',
);
const String _compiledStratdeckPublishToken = String.fromEnvironment(
  'ICARUS_STRATDECK_PUBLISH_TOKEN',
);

/// Only user "xeno" may see or trigger Publish / Sync to Stratdeck.
bool isStratdeckPublisherUser(AppAuthState auth) {
  if (!auth.isAuthenticated || auth.user == null) return false;
  final user = auth.user!;
  final metadata = user.userMetadata ?? const <String, dynamic>{};

  bool matchesXeno(Object? raw) {
    if (raw is! String) return false;
    return raw.trim().toLowerCase() == 'xeno';
  }

  if (matchesXeno(metadata['user_name']) ||
      matchesXeno(metadata['full_name']) ||
      matchesXeno(metadata['name']) ||
      matchesXeno(metadata['username'])) {
    return true;
  }

  final email = user.email?.trim().toLowerCase() ?? '';
  if (email.contains('@')) {
    final localPart = email.split('@').first;
    if (localPart == 'xeno') return true;
  }
  return false;
}

/// Classifies a child subfolder name into Stratdeck's `'attack'` or `'defense'`
/// side, ignoring `page.isAttack`. Returns null for unrelated subfolders.
String? classifySideSubfolderName(String name) {
  final normalized = name.trim().toLowerCase();
  if (normalized == 'attack' || normalized == 'att') return 'attack';
  if (normalized == 'defense' || normalized == 'defence' || normalized == 'def') {
    return 'defense';
  }
  return null;
}

/// Derives the Stratdeck / Discord category name from [folderName] and its
/// optional [parentFolderName] (e.g. `Haven` -> `Jett Viper Sova Omen Killjoy`
/// becomes `Haven - Jett Viper Sova Omen Killjoy`).
String resolvePublishedFolderName({
  required String folderName,
  String? parentFolderName,
}) {
  final cleanName = folderName.trim();
  final cleanParent = parentFolderName?.trim() ?? '';
  if (cleanParent.isEmpty) return cleanName;
  final lowerName = cleanName.toLowerCase();
  final lowerParent = cleanParent.toLowerCase();
  if (lowerName == lowerParent ||
      lowerName.startsWith('$lowerParent ') ||
      lowerName.startsWith('$lowerParent-') ||
      lowerName.startsWith('$lowerParent:') ||
      lowerName.startsWith('$lowerParent|') ||
      lowerName.startsWith('$lowerParent/')) {
    return cleanName;
  }
  return '$cleanParent - $cleanName';
}

class StratdeckPublishException implements Exception {
  const StratdeckPublishException(this.message);
  final String message;

  @override
  String toString() => message;
}

class StratdeckSyncedStrategy {
  const StratdeckSyncedStrategy({
    required this.revision,
    required this.name,
    required this.side,
  });

  final int? revision;
  final String? name;
  final String side;
}

class StratdeckSyncedFolder {
  const StratdeckSyncedFolder({
    required this.categoryId,
    required this.folderName,
    required this.visibility,
    required this.strategies,
  });

  final String categoryId;
  final String folderName;
  final String visibility;
  final Map<String, StratdeckSyncedStrategy> strategies;
}

class StratdeckSyncState {
  const StratdeckSyncState({
    this.enabled = false,
    this.mode = 'none',
    this.folders = const {},
    this.syncingFolderIds = const {},
  });

  final bool enabled;

  /// `'stratdeck'` (xeno), `'discord-only'` (allowlisted friends like blinky), or `'none'`.
  final String mode;
  final Map<String, StratdeckSyncedFolder> folders;
  final Set<String> syncingFolderIds;

  bool get isDiscordOnly => mode == 'discord-only';
  String get targetLabel => isDiscordOnly ? 'Discord' : 'Stratdeck';

  StratdeckSyncState copyWith({
    bool? enabled,
    String? mode,
    Map<String, StratdeckSyncedFolder>? folders,
    Set<String>? syncingFolderIds,
  }) =>
      StratdeckSyncState(
        enabled: enabled ?? this.enabled,
        mode: mode ?? this.mode,
        folders: folders ?? this.folders,
        syncingFolderIds: syncingFolderIds ?? this.syncingFolderIds,
      );
}

/// Returns true if the signed-in user can see and trigger folder publishing
/// (either xeno for Stratdeck+Discord, or an allowlisted Discord-only user).
bool canPublishToExternalTarget(
  AppAuthState auth,
  StratdeckSyncState syncState,
) {
  if (!auth.isAuthenticated) return false;
  return isStratdeckPublisherUser(auth) || syncState.enabled;
}

final stratdeckSyncProvider =
    NotifierProvider<StratdeckSyncNotifier, StratdeckSyncState>(
  StratdeckSyncNotifier.new,
);

class StratdeckSyncNotifier extends Notifier<StratdeckSyncState> {
  @override
  StratdeckSyncState build() => const StratdeckSyncState();

  Future<Map<String, StratdeckSyncedFolder>> refreshStatus() async {
    final token = _compiledStratdeckPublishToken.trim();
    if (token.isEmpty) return state.folders;
    try {
      final uri = resolveStratdeckSyncStatusUri();
      final response = await http.get(
        uri,
        headers: _publishHeaders(token),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return state.folders;
      }
      final decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return state.folders;
      final enabled = decoded['enabled'] is bool
          ? decoded['enabled'] as bool
          : decoded.containsKey('folders');
      final mode = (decoded['mode'] as String?) ??
          (enabled ? 'stratdeck' : 'none');
      final rawFolders = decoded['folders'];
      final parsed = <String, StratdeckSyncedFolder>{};
      if (rawFolders is Map<String, dynamic>) {
        for (final entry in rawFolders.entries) {
          final v = entry.value;
          if (v is! Map<String, dynamic>) continue;
          final rawStrats = v['strategies'];
          final strats = <String, StratdeckSyncedStrategy>{};
          if (rawStrats is Map<String, dynamic>) {
            for (final se in rawStrats.entries) {
              final sv = se.value;
              if (sv is! Map<String, dynamic>) continue;
              strats[se.key] = StratdeckSyncedStrategy(
                revision: sv['revision'] is int ? sv['revision'] as int : null,
                name: sv['name'] as String?,
                side: (sv['side'] as String?) ?? 'attack',
              );
            }
          }
          parsed[entry.key] = StratdeckSyncedFolder(
            categoryId: (v['categoryId'] as String?) ?? '',
            folderName: (v['folderName'] as String?) ?? '',
            visibility: (v['visibility'] as String?) ?? 'private',
            strategies: strats,
          );
        }
      }
      state = state.copyWith(
        enabled: enabled,
        mode: mode,
        folders: parsed,
      );
      return parsed;
    } catch (_) {
      return state.folders;
    }
  }

  void markSyncing(String folderId, bool syncing) {
    final next = {...state.syncingFolderIds};
    if (syncing) {
      next.add(folderId);
    } else {
      next.remove(folderId);
    }
    state = state.copyWith(syncingFolderIds: next);
  }
}

class StratdeckPublishResult {
  const StratdeckPublishResult({
    required this.categoryId,
    required this.visibility,
    required this.publishedCount,
    this.removedCount = 0,
    this.upToDate = false,
    required this.discordSynced,
    this.discordError,
  });

  final String categoryId;
  final String visibility;
  final int publishedCount;
  final int removedCount;
  final bool upToDate;
  final bool discordSynced;
  final String? discordError;
}

Uri resolveStratdeckPublishUri({String? overrideUrl}) {
  final configured = (overrideUrl ?? _compiledStratdeckPublishUrl).trim();
  if (configured.isNotEmpty) {
    final parsed = Uri.tryParse(configured);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      throw const StratdeckPublishException(
        'Invalid ICARUS_STRATDECK_PUBLISH_URL configuration.',
      );
    }
    return parsed;
  }
  if (kIsWeb) {
    return Uri.base.resolve('/stratdeck-publish');
  }
  return Uri.parse('https://icarus.xenohass.work/stratdeck-publish');
}

Uri resolveStratdeckSyncStatusUri({String? overridePublishUrl}) {
  final publishUri = resolveStratdeckPublishUri(overrideUrl: overridePublishUrl);
  if (publishUri.path.endsWith('/stratdeck-publish')) {
    return publishUri.replace(
      path: publishUri.path.replaceFirst(
        RegExp(r'/stratdeck-publish$'),
        '/stratdeck-sync-status',
      ),
    );
  }
  return publishUri.resolve('/stratdeck-sync-status');
}

Future<StratdeckPublishResult> publishFolderToStratdeck(
  WidgetRef ref, {
  required Folder folder,
  required LibraryWorkspace store,
  required void Function(String status) onProgress,
  StratdeckSyncedFolder? existingSync,
  bool Function()? isCancelled,
  String? publishUrlOverride,
  String? publishTokenOverride,
}) async {
  bool cancelled() => isCancelled?.call() ?? false;

  final token = (publishTokenOverride ?? _compiledStratdeckPublishToken).trim();
  if (token.isEmpty) {
    throw const StratdeckPublishException(
      'Stratdeck publish token is not configured in this build '
      '(ICARUS_STRATDECK_PUBLISH_TOKEN).',
    );
  }
  final endpoint = resolveStratdeckPublishUri(overrideUrl: publishUrlOverride);

  onProgress('Scanning "${folder.name}" for Attack and Defense folders…');

  final targets = <({
    String strategyId,
    String name,
    String side,
    int position,
    int? revision,
    bool isCloud,
  })>[];

  String? parentFolderName;

  if (store == LibraryWorkspace.cloud) {
    final repo = ref.read(convexStrategyRepositoryProvider);
    final allFolders = await repo.fetchFolders();
    if (folder.parentID != null) {
      for (final f in allFolders) {
        if (f.folder.id == folder.parentID) {
          parentFolderName = f.folder.name;
          break;
        }
      }
    }
    final sideSubfolders = [
      for (final f in allFolders)
        if (f.folder.parentID == folder.id)
          if (classifySideSubfolderName(f.folder.name) case final side?)
            (folder: f.folder, side: side),
    ];
    if (sideSubfolders.isEmpty) {
      throw const StratdeckPublishException(
        'No "Attack" or "Defense" subfolders found inside this folder.',
      );
    }

    // Recursively collect all descendant folder IDs under a side subfolder
    // so strategies placed inside nested subfolders under Attack/Defense are included.
    List<String> collectSubtreeIds(String rootId) {
      final result = <String>[rootId];
      final queue = <String>[rootId];
      while (queue.isNotEmpty) {
        final current = queue.removeAt(0);
        for (final f in allFolders) {
          if (f.folder.parentID == current) {
            result.add(f.folder.id);
            queue.add(f.folder.id);
          }
        }
      }
      return result;
    }

    for (final sub in sideSubfolders) {
      if (cancelled()) {
        throw const StratdeckPublishException('Publish cancelled.');
      }
      final subtreeIds = collectSubtreeIds(sub.folder.id);
      final strategies = <CloudStrategyEntry>[];
      for (final subFolderId in subtreeIds) {
        if (cancelled()) {
          throw const StratdeckPublishException('Publish cancelled.');
        }
        strategies.addAll(await repo.fetchStrategiesForFolder(subFolderId));
      }
      strategies.sort(
        (a, b) => a.strategy.name
            .toLowerCase()
            .compareTo(b.strategy.name.toLowerCase()),
      );
      for (var i = 0; i < strategies.length; i++) {
        final s = strategies[i];
        targets.add((
          strategyId: s.strategy.id,
          name: s.strategy.name,
          side: sub.side,
          position: i,
          revision: s.revision,
          isCloud: true,
        ));
      }
    }
  } else {
    final local = ref.read(localLibraryViewProvider);
    if (folder.parentID != null) {
      parentFolderName = local.folder(folder.parentID!)?.name;
    }
    final children = local.folderChildren(folder.id);
    final sideSubfolders = [
      for (final child in children)
        if (classifySideSubfolderName(child.name) case final side?)
          (folder: child, side: side),
    ];
    if (sideSubfolders.isEmpty) {
      throw const StratdeckPublishException(
        'No "Attack" or "Defense" subfolders found inside this folder.',
      );
    }

    Set<String> collectLocalSubtreeIds(String rootId) {
      final result = <String>{rootId};
      final queue = <String>[rootId];
      while (queue.isNotEmpty) {
        final current = queue.removeAt(0);
        for (final child in local.folderChildren(current)) {
          if (result.add(child.id)) queue.add(child.id);
        }
      }
      return result;
    }

    final allStrategies = local.strategies.value.toList(growable: false);
    for (final sub in sideSubfolders) {
      final subtreeIds = collectLocalSubtreeIds(sub.folder.id);
      final strategies = allStrategies
          .where((s) => s.folderId != null && subtreeIds.contains(s.folderId))
          .toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      for (var i = 0; i < strategies.length; i++) {
        final s = strategies[i];
        targets.add((
          strategyId: s.id,
          name: s.name,
          side: sub.side,
          position: i,
          revision: s.lastEdited.millisecondsSinceEpoch,
          isCloud: false,
        ));
      }
    }
  }

  if (targets.isEmpty) {
    throw const StratdeckPublishException(
      'No strategies found inside the Attack or Defense subfolders.',
    );
  }

  final publishedFolderName = resolvePublishedFolderName(
    folderName: folder.name,
    parentFolderName: parentFolderName,
  );
  final allStrategyIds = [for (final t in targets) t.strategyId];

  // Incremental delta check: only render & upload strategies whose revision, name, or side changed!
  final changedTargets = existingSync == null
      ? targets
      : [
          for (final t in targets)
            if (existingSync.strategies[t.strategyId] case final prev?)
              if (prev.revision == null ||
                  prev.revision != t.revision ||
                  prev.name != t.name ||
                  prev.side != t.side)
                t
              else
                ...const []
            else
              t,
        ];

  final hasRemovedStrategies = existingSync != null &&
      existingSync.strategies.keys.any((id) => !allStrategyIds.contains(id));
  final folderRenamed =
      existingSync != null && existingSync.folderName != publishedFolderName;

  if (existingSync != null &&
      changedTargets.isEmpty &&
      !hasRemovedStrategies &&
      !folderRenamed) {
    return StratdeckPublishResult(
      categoryId: existingSync.categoryId,
      visibility: existingSync.visibility,
      publishedCount: 0,
      removedCount: 0,
      upToDate: true,
      discordSynced: true,
    );
  }

  final payloadStrategies = <Map<String, dynamic>>[];

  for (var idx = 0; idx < changedTargets.length; idx++) {
    if (cancelled()) {
      throw const StratdeckPublishException('Publish cancelled.');
    }
    final target = changedTargets[idx];
    onProgress(
      'Rendering "${target.name}" (${idx + 1}/${changedTargets.length})…',
    );

    final StrategyData strategyData;
    final Map<String, RemoteImageAsset> assetsById;
    if (target.isCloud) {
      final snapshot = await ref
          .read(convexStrategyRepositoryProvider)
          .fetchFullSnapshot(target.strategyId);
      strategyData =
          StrategyImportExportService.strategyDataFromRemoteSnapshot(snapshot);
      assetsById = snapshot.assetsById;
    } else {
      final saved = await ref
          .read(localLibraryViewProvider)
          .readStrategy(target.strategyId);
      if (saved == null) continue;
      strategyData = saved;
      assetsById = const <String, RemoteImageAsset>{};
    }

    if (strategyData.pages.isEmpty) continue;

    final storageDir = target.isCloud || kIsWeb
        ? null
        : (await ref
                .read(strategyProvider.notifier)
                .setStorageDirectory(strategyData.id))
            .path;
    final images = await resolveCaptureImages(
      {
        for (final page in strategyData.pages)
          for (final image in page.imageData)
            image.pictureId: (
              source: resolveStrategyImageSource(
                localFilePath: findLocalImageFile(
                  storageDirectory: storageDir,
                  imageId: image.pictureId,
                  fileExtension: image.fileExtension,
                ),
                isCloudStrategy: target.isCloud,
                assetsLoaded: true,
                remoteAsset: assetsById[image.pictureId],
                uploadMayBeQueuedHere: false,
              ),
              drawnAtMost: PlacedImageDimensions.capturedPictureBox(
                pixelRatio: 1,
                aspectRatio: image.aspectRatio,
              ),
            ),
      },
      fetch: (imageId, url, client) => downloadCloudImageBytes(
        url,
        client: client,
        freshUrl: () =>
            ref.read(convexStrategyRepositoryProvider).getImageAssetUrl(
                  strategyPublicId: target.strategyId,
                  assetPublicId: imageId,
                ),
      ),
    );

    try {
      final shots = await captureStandaloneStrategyPages(
        ref,
        strategy: strategyData,
        images: images.sources,
        transparentBackground: false,
        onPage: (pageNum, total) {
          onProgress(
            'Rendering "${target.name}" (${idx + 1}/${changedTargets.length}) — '
            'page $pageNum/$total…',
          );
        },
        isCancelled: cancelled,
      );

      payloadStrategies.add({
        'strategyId': target.strategyId,
        'name': target.name,
        'side': target.side,
        'position': target.position,
        if (target.revision != null) 'revision': target.revision,
        'pages': [
          for (final shot in shots)
            {
              'pageId': shot.pageId,
              'name': shot.name,
              'sortIndex': shot.sortIndex,
              'imageBase64': base64Encode(shot.png),
              'mimeType': 'image/png',
            },
        ],
      });
    } finally {
      images.release();
    }
  }

  onProgress(
    'Uploading ${payloadStrategies.length} updated '
    '${payloadStrategies.length == 1 ? 'strategy' : 'strategies'} to Stratdeck…',
  );

  final response = await http.post(
    endpoint,
    headers: _publishHeaders(token, json: true),
    body: jsonEncode({
      'folderId': folder.id,
      'folderName': publishedFolderName,
      'allStrategyIds': allStrategyIds,
      'strategies': payloadStrategies,
    }),
  );

  Map<String, dynamic>? decoded;
  try {
    final parsed = jsonDecode(response.body);
    if (parsed is Map<String, dynamic>) decoded = parsed;
  } catch (_) {}

  if (response.statusCode < 200 || response.statusCode >= 300) {
    final msg = decoded?['error'] as String? ??
        'Stratdeck returned HTTP ${response.statusCode}.';
    throw StratdeckPublishException(msg);
  }

  return StratdeckPublishResult(
    categoryId: (decoded?['categoryId'] as String?) ?? folder.id,
    visibility: (decoded?['visibility'] as String?) ?? 'private',
    publishedCount:
        (decoded?['publishedCount'] as int?) ?? payloadStrategies.length,
    removedCount: (decoded?['removedCount'] as int?) ?? 0,
    discordSynced: (decoded?['discordSynced'] as bool?) ?? false,
    discordError: decoded?['discordError'] as String?,
  );
}

final Set<String> _activeStratdeckPublishes = <String>{};

/// Runs an incremental [publishFolderToStratdeck] in the background without
/// blocking the UI, reporting status via non-blocking toasts.
void startBackgroundStratdeckPublish(
  WidgetRef ref, {
  required Folder folder,
  required LibraryWorkspace store,
  bool silentIfUpToDate = false,
}) {
  final targetLabel = ref.read(stratdeckSyncProvider).targetLabel;
  if (_activeStratdeckPublishes.contains(folder.id)) {
    if (!silentIfUpToDate) {
      Settings.showToast(
        message: 'Already syncing "${folder.name}" to $targetLabel…',
        backgroundColor: Settings.tacticalVioletTheme.secondary,
      );
    }
    return;
  }

  _activeStratdeckPublishes.add(folder.id);
  final syncNotifier = ref.read(stratdeckSyncProvider.notifier);
  syncNotifier.markSyncing(folder.id, true);

  final progressToast = silentIfUpToDate
      ? null
      : Settings.showToast(
          message: 'Syncing "${folder.name}" to $targetLabel…',
          backgroundColor: Settings.tacticalVioletTheme.primary,
          autoCloseDuration: null,
        );

  unawaited(() async {
    try {
      final syncedFolders = await syncNotifier.refreshStatus();
      final currentLabel = ref.read(stratdeckSyncProvider).targetLabel;
      final existingSync = syncedFolders[folder.id];
      final result = await publishFolderToStratdeck(
        ref,
        folder: folder,
        store: store,
        existingSync: existingSync,
        onProgress: (_) {},
      );
      if (progressToast != null) Settings.dismissToast(progressToast);
      if (result.upToDate) {
        if (!silentIfUpToDate) {
          Settings.showToast(
            message: '"${folder.name}" is already up to date on $currentLabel.',
            backgroundColor: Settings.tacticalVioletTheme.secondary,
            autoCloseDuration: const Duration(seconds: 3),
          );
        }
        return;
      }
      await syncNotifier.refreshStatus();
      final parts = <String>[];
      if (result.publishedCount > 0) {
        parts.add(
          'updated ${result.publishedCount} '
          '${result.publishedCount == 1 ? 'strategy' : 'strategies'}',
        );
      }
      if (result.removedCount > 0) {
        parts.add('removed ${result.removedCount}');
      }
      final summary = parts.isEmpty ? 'synced' : parts.join(', ');
      if (result.discordError != null) {
        Settings.showToast(
          message:
              '$currentLabel $summary, but Discord sync failed: ${result.discordError}',
          backgroundColor: Settings.tacticalVioletTheme.destructive,
          autoCloseDuration: const Duration(seconds: 6),
        );
      } else {
        Settings.showToast(
          message:
              '$currentLabel: $summary in "${folder.name}" (${result.visibility}).',
          backgroundColor: Settings.allyBGColor,
          autoCloseDuration: const Duration(seconds: 4),
        );
      }
    } catch (err) {
      if (progressToast != null) Settings.dismissToast(progressToast);
      if (!silentIfUpToDate) {
        Settings.showToast(
          message: '$targetLabel sync failed: $err',
          backgroundColor: Settings.tacticalVioletTheme.destructive,
          autoCloseDuration: const Duration(seconds: 6),
        );
      }
    } finally {
      _activeStratdeckPublishes.remove(folder.id);
      syncNotifier.markSyncing(folder.id, false);
    }
  }());
}

/// Checks all linked cloud folders for changes and syncs only modified
/// strategies silently in the background.
Future<void> runStratdeckAutoSyncCheck(WidgetRef ref) async {
  final auth = ref.read(authProvider);
  if (!auth.isAuthenticated) return;
  if (_compiledStratdeckPublishToken.trim().isEmpty) return;

  final syncNotifier = ref.read(stratdeckSyncProvider.notifier);
  final syncedFolders = await syncNotifier.refreshStatus();
  if (!canPublishToExternalTarget(auth, ref.read(stratdeckSyncProvider))) return;
  if (syncedFolders.isEmpty) return;

  final cloudFolders = ref.read(cloudAllFoldersProvider).valueOrNull;
  if (cloudFolders == null || cloudFolders.isEmpty) return;

  for (final entry in cloudFolders) {
    if (!syncedFolders.containsKey(entry.folder.id)) continue;
    if (_activeStratdeckPublishes.contains(entry.folder.id)) continue;
    startBackgroundStratdeckPublish(
      ref,
      folder: entry.folder,
      store: LibraryWorkspace.cloud,
      silentIfUpToDate: true,
    );
  }
}
