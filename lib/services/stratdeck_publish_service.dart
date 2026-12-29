import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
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

const String _compiledStratdeckPublishUrl = String.fromEnvironment(
  'ICARUS_STRATDECK_PUBLISH_URL',
);
const String _compiledStratdeckPublishToken = String.fromEnvironment(
  'ICARUS_STRATDECK_PUBLISH_TOKEN',
);

/// Only user "xeno" may see or trigger Publish to Stratdeck.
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

class StratdeckPublishException implements Exception {
  const StratdeckPublishException(this.message);
  final String message;

  @override
  String toString() => message;
}

class StratdeckPublishResult {
  const StratdeckPublishResult({
    required this.categoryId,
    required this.visibility,
    required this.publishedCount,
    required this.discordSynced,
    this.discordError,
  });

  final String categoryId;
  final String visibility;
  final int publishedCount;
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

Future<StratdeckPublishResult> publishFolderToStratdeck(
  WidgetRef ref, {
  required Folder folder,
  required LibraryWorkspace store,
  required void Function(String status) onProgress,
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
    bool isCloud,
  })>[];

  if (store == LibraryWorkspace.cloud) {
    final repo = ref.read(convexStrategyRepositoryProvider);
    final allFolders = ref.read(cloudAllFoldersProvider).valueOrNull ??
        await repo.fetchFolders();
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
    for (final sub in sideSubfolders) {
      if (cancelled()) {
        throw const StratdeckPublishException('Publish cancelled.');
      }
      final strategies = await repo.fetchStrategiesForFolder(
        sub.folder.id,
      );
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
          isCloud: true,
        ));
      }
    }
  } else {
    final local = ref.read(localLibraryViewProvider);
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
    final allStrategies = local.strategies.value.toList(growable: false);
    for (final sub in sideSubfolders) {
      final strategies = allStrategies
          .where((s) => s.folderId == sub.folder.id)
          .toList()
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      for (var i = 0; i < strategies.length; i++) {
        final s = strategies[i];
        targets.add((
          strategyId: s.id,
          name: s.name,
          side: sub.side,
          position: i,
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

  final payloadStrategies = <Map<String, dynamic>>[];

  for (var idx = 0; idx < targets.length; idx++) {
    if (cancelled()) {
      throw const StratdeckPublishException('Publish cancelled.');
    }
    final target = targets[idx];
    onProgress(
      'Rendering "${target.name}" (${idx + 1}/${targets.length})…',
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
      final saved =
          await ref.read(localLibraryViewProvider).readStrategy(target.strategyId);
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
            'Rendering "${target.name}" (${idx + 1}/${targets.length}) — '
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

  if (payloadStrategies.isEmpty) {
    throw const StratdeckPublishException(
      'No renderable pages were found in the Attack or Defense subfolders.',
    );
  }

  onProgress('Uploading ${payloadStrategies.length} strategies to Stratdeck…');

  final response = await http.post(
    endpoint,
    headers: {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    },
    body: jsonEncode({
      'folderId': folder.id,
      'folderName': folder.name,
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
    discordSynced: (decoded?['discordSynced'] as bool?) ?? false,
    discordError: decoded?['discordError'] as String?,
  );
}

final Set<String> _activeStratdeckPublishes = <String>{};

/// Runs [publishFolderToStratdeck] in the background without blocking the UI,
/// reporting status via non-blocking toasts.
void startBackgroundStratdeckPublish(
  WidgetRef ref, {
  required Folder folder,
  required LibraryWorkspace store,
}) {
  if (_activeStratdeckPublishes.contains(folder.id)) {
    Settings.showToast(
      message: 'Already publishing "${folder.name}" to Stratdeck…',
      backgroundColor: Settings.tacticalVioletTheme.secondary,
    );
    return;
  }

  _activeStratdeckPublishes.add(folder.id);
  final progressToast = Settings.showToast(
    message: 'Publishing "${folder.name}" to Stratdeck…',
    backgroundColor: Settings.tacticalVioletTheme.primary,
    autoCloseDuration: null,
  );

  unawaited(() async {
    try {
      final result = await publishFolderToStratdeck(
        ref,
        folder: folder,
        store: store,
        onProgress: (_) {},
      );
      Settings.dismissToast(progressToast);
      final countLabel =
          '${result.publishedCount} ${result.publishedCount == 1 ? 'strategy' : 'strategies'}';
      if (result.discordError != null) {
        Settings.showToast(
          message:
              'Published $countLabel to Stratdeck, but Discord sync failed: ${result.discordError}',
          backgroundColor: Settings.tacticalVioletTheme.destructive,
          autoCloseDuration: const Duration(seconds: 6),
        );
      } else {
        Settings.showToast(
          message:
              'Published $countLabel from "${folder.name}" to Stratdeck (${result.visibility}).',
          backgroundColor: Settings.allyBGColor,
          autoCloseDuration: const Duration(seconds: 4),
        );
      }
    } catch (err) {
      Settings.dismissToast(progressToast);
      Settings.showToast(
        message: 'Stratdeck publish failed: $err',
        backgroundColor: Settings.tacticalVioletTheme.destructive,
        autoCloseDuration: const Duration(seconds: 6),
      );
    } finally {
      _activeStratdeckPublishes.remove(folder.id);
    }
  }());
}
