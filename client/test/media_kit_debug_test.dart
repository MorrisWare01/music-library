import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/engine/media_kit_debug.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('releaseStaleMediaKitPlayersForHotRestart removes an empty holder file', () async {
    final marker = mediaKitNativeReferenceHolderFile();
    marker.writeAsStringSync('');
    await releaseStaleMediaKitPlayersForHotRestart();
    expect(marker.existsSync(), isFalse);
  });

  test('releaseStaleMediaKitPlayersForHotRestart removes a zero address marker', () async {
    final marker = mediaKitNativeReferenceHolderFile();
    marker.writeAsStringSync('0');
    await releaseStaleMediaKitPlayersForHotRestart();
    expect(marker.existsSync(), isFalse);
  });

  test('mediaKitNativeReferenceHolderFile uses the media_kit name', () {
    expect(
      mediaKitNativeReferenceHolderFile().path,
      contains('com.alexmercerind.media_kit.NativeReferenceHolder.$pid'),
    );
  });
}