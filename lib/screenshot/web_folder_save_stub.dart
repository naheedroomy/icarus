import 'dart:typed_data';

import 'package:icarus/screenshot/page_screenshot.dart';

bool get supportsWebDirectoryPicker => false;

class WebDirectoryHandle {
  const WebDirectoryHandle._();

  String get name => '';

  Future<void> writeFile(String fileName, Uint8List bytes) {
    throw UnsupportedError('Web directory saving is only supported on web.');
  }
}

Future<WebDirectoryHandle?> pickWebDirectory() async => null;

Future<void> writeScreenshotsToWebFolder(
  WebDirectoryHandle folder,
  String strategyName,
  List<PageScreenshot> shots,
) {
  throw UnsupportedError('Web directory saving is only supported on web.');
}
