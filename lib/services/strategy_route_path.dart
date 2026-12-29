import 'package:icarus/const/routes.dart';

final RegExp _trailingUuid = RegExp(
  r'(?:^|-)([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})$',
  caseSensitive: false,
);

bool isStrategyViewRoute(String? name) {
  if (name == null) return false;
  return name == Routes.strategyView ||
      name.startsWith('${Routes.strategyView}/');
}

String toRouteSlug(String text) {
  return text
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
}

/// Builds a readable, bookmarkable route path like
/// `/strategy-view/haven/viper-kj/defense/a-default-<uuid>` (modeled after
/// stratdeck's slug+id URLs).
String buildStrategyViewPath({
  required List<String> folderNames,
  required String? strategyName,
  required String strategyId,
}) {
  final segments = <String>[
    for (final folder in folderNames)
      if (toRouteSlug(folder).isNotEmpty) toRouteSlug(folder),
  ];
  final stratSlug = strategyName == null ? '' : toRouteSlug(strategyName);
  final lastSegment = stratSlug.isEmpty ? strategyId : '$stratSlug-$strategyId';
  segments.add(lastSegment);
  return '${Routes.strategyView}/${segments.join('/')}';
}

/// Extracts the strategy UUID from the trailing segment of a
/// `/strategy-view/.../<slug>-<uuid>` route, or `null` if absent.
String? extractStrategyIdFromRoute(String? routeName) {
  if (!isStrategyViewRoute(routeName) || routeName == Routes.strategyView) {
    return null;
  }
  final uri = Uri.tryParse(routeName!);
  if (uri == null || uri.pathSegments.length < 2) return null;
  final last = Uri.decodeComponent(uri.pathSegments.last);
  final match = _trailingUuid.firstMatch(last);
  return match?.group(1);
}
