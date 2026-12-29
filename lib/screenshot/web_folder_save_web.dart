import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:icarus/screenshot/page_screenshot.dart';
import 'package:icarus/screenshot/save_screenshots.dart';

extension type _JsDirectoryHandle(JSObject _) implements JSObject {
  external String get name;
  external JSPromise<_JsFileHandle> getFileHandle(
    String name, [
    JSObject? options,
  ]);
}

extension type _JsFileHandle(JSObject _) implements JSObject {
  external JSPromise<_JsWritableFileStream> createWritable();
}

extension type _JsWritableFileStream(JSObject _) implements JSObject {
  external JSPromise<JSAny?> write(JSAny data);
  external JSPromise<JSAny?> close();
}

bool get supportsWebDirectoryPicker =>
    globalContext.hasProperty('showDirectoryPicker'.toJS).toDart;

class WebDirectoryHandle {
  const WebDirectoryHandle._(this._handle);

  final _JsDirectoryHandle _handle;

  String get name => _handle.name;

  Future<void> writeFile(String fileName, Uint8List bytes) async {
    final opts = JSObject()..setProperty('create'.toJS, true.toJS);
    final fileHandle = await _handle.getFileHandle(fileName, opts).toDart;
    final writable = await fileHandle.createWritable().toDart;
    try {
      await writable.write(bytes.toJS).toDart;
    } finally {
      await writable.close().toDart;
    }
  }
}

/// Opens the browser's File System Access directory picker. Returns `null` if
/// the user cancels the dialog.
Future<WebDirectoryHandle?> pickWebDirectory() async {
  if (!supportsWebDirectoryPicker) return null;
  final opts = JSObject()..setProperty('mode'.toJS, 'readwrite'.toJS);
  try {
    final promise = globalContext.callMethod<JSPromise<_JsDirectoryHandle>>(
      'showDirectoryPicker'.toJS,
      opts,
    );
    final handle = await promise.toDart;
    return WebDirectoryHandle._(handle);
  } catch (error) {
    // User dismissed the folder picker.
    final text = error.toString();
    if (text.contains('AbortError')) return null;
    rethrow;
  }
}

Future<void> writeScreenshotsToWebFolder(
  WebDirectoryHandle folder,
  String strategyName,
  List<PageScreenshot> shots,
) async {
  final usedNames = <String>{};
  for (final shot in shots) {
    final baseName = pageScreenshotFileName(strategyName, shot);
    final stem = baseName.endsWith('.png')
        ? baseName.substring(0, baseName.length - 4)
        : baseName;
    var candidate = baseName;
    for (var copy = 2; !usedNames.add(candidate.toLowerCase()); copy++) {
      candidate = '$stem ($copy).png';
    }
    await folder.writeFile(candidate, shot.png);
  }
}
