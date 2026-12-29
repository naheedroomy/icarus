import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:icarus/config/drive_build.dart';
import 'package:icarus/const/settings.dart';
import 'package:icarus/library_store/library_store_open.dart';
import 'package:icarus/library_store/slowed_engine.dart';
import 'package:icarus_library/icarus_library.dart';
import 'package:icarus_library/indexed_db_storage.dart';

const String _tabSlotKey = 'icarus.tab_store_slot';
const int _maxTabSlots = 16;

int? _readSavedTabSlot() {
  try {
    final storage = globalContext.getProperty<JSObject?>('sessionStorage'.toJS);
    final raw = storage
        ?.callMethod<JSString?>('getItem'.toJS, _tabSlotKey.toJS)
        ?.toDart;
    if (raw == null) return null;
    final parsed = int.tryParse(raw);
    return (parsed != null && parsed >= 0 && parsed < _maxTabSlots)
        ? parsed
        : null;
  } catch (_) {
    return null;
  }
}

void _writeSavedTabSlot(int slot) {
  try {
    final storage = globalContext.getProperty<JSObject?>('sessionStorage'.toJS);
    storage?.callMethod<JSAny?>(
      'setItem'.toJS,
      _tabSlotKey.toJS,
      '$slot'.toJS,
    );
  } catch (_) {
    // Ignore storage failures.
  }
}

String _databaseNameForSlot(String baseName, int slot) =>
    slot == 0 ? baseName : '${baseName}__tab_$slot';

Future<LibraryStoreOpened> openLibraryStore(
  StorePlace place, {
  String build = '',
  StorageEngine Function(StorageEngine engine)? wrapEngine,
}) async {
  final String baseName;
  switch (place) {
    case StoreDatabase(name: final database):
      baseName = database;
    case StoreFile():
      return LibraryStoreRefused(
        place,
        const DeviceFailure('a file on disk opens only in the desktop build'),
      );
  }

  // Try this tab's remembered slot first, then fall through to the first free
  // slot so multiple tabs (including duplicated tabs) run side-by-side and
  // sync in real time through Convex without colliding on IndexedDB.
  final preferred = _readSavedTabSlot();
  final candidates = <int>[
    if (preferred != null) preferred,
    for (var slot = 0; slot < _maxTabSlots; slot++)
      if (slot != preferred) slot,
  ];

  for (final slot in candidates) {
    final engine = IndexedDbEngine(_databaseNameForSlot(baseName, slot));
    final StorageEngine slowed = driveBuild ? SlowedEngine(engine) : engine;
    final opened = wrapEngine?.call(slowed) ?? slowed;
    switch (await LibraryStore.open(
      opened,
      canRead: appCanRead,
      build: build,
      writesAt: Settings.versionNumber,
    )) {
      case StoreOpened(:final store, :final origin, :final foreignNames):
        _writeSavedTabSlot(slot);
        return LibraryStoreReady(
          place,
          store,
          origin,
          foreignNames,
          engine.close,
        );
      case StoreNotOpened(:final problem):
        await engine.close();
        switch (problem) {
          case StoreAlreadyOpen():
            continue;
          case OpenStorageFailed(:final failure):
            return LibraryStoreRefused(place, failure);
          case EngineTooSmall(:final limit):
            return LibraryStoreTooSmall(place, limit);
        }
    }
  }

  return LibraryStoreHeldElsewhere(place);
}
