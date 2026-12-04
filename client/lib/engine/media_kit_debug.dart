import 'dart:ffi';

import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/generated/libmpv/bindings.dart' as generated;
// Debug-only hot-restart cleanup needs the existing native library path and
// reference-buffer layout. media_kit exposes neither through its public API.
// Keep these imports isolated here; revalidate them when upgrading media_kit.
// ignore: implementation_imports
import 'package:media_kit/src/player/native/core/native_library.dart';
// ignore: implementation_imports
import 'package:media_kit/src/player/native/utils/native_reference_holder.dart';
import 'package:path/path.dart' as p;

/// Same filename layout as [NativeReferenceHolder].
File mediaKitNativeReferenceHolderFile() {
  return File(
    p.join(
      Directory.systemTemp.path,
      'com.alexmercerind.media_kit.NativeReferenceHolder.$pid',
    ),
  );
}

void _mpvCommand(generated.MPV mpv, Pointer<Void> handle, String command) {
  final cmd = command.toNativeUtf8();
  try {
    mpv.mpv_command_string(handle.cast(), cmd.cast());
  } on Object {
    // The native player may already be quitting; always free the command buffer.
  } finally {
    malloc.free(cmd);
  }
}

/// Called from the *current* isolate during hot-restart teardown, before it is
/// destroyed. Sends synchronous `stop` / `quit` while handles are still valid.
void synchronizeMpvQuitForHotRestart() {
  if (!kDebugMode) {
    return;
  }
  if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return;
  }
  final marker = mediaKitNativeReferenceHolderFile();
  if (!marker.existsSync()) {
    return;
  }
  final raw = marker.readAsStringSync().trim();
  final address = int.tryParse(raw);
  if (address == null || address == 0) {
    return;
  }
  try {
    NativeLibrary.ensureInitialized();
    final referenceBuffer = Pointer<IntPtr>.fromAddress(address);
    final lib = DynamicLibrary.open(NativeLibrary.path);
    final mpv = generated.MPV(lib);
    for (var i = 0; i < NativeReferenceHolder.kReferenceBufferSize; i++) {
      final slot = referenceBuffer + i;
      final handleAddress = slot.value;
      if (handleAddress == 0) {
        continue;
      }
      final handle = Pointer<Void>.fromAddress(handleAddress);
      _mpvCommand(mpv, handle, 'quit');
      slot.value = 0;
    }
  } on Object {
    // Debug teardown is best-effort; do not block hot restart on native errors.
  }
}

/// Clears any leftover slots on a *new* hot-restart [main] before
/// [MediaKit.ensureInitialized]. Does not send native commands.
Future<void> releaseStaleMediaKitPlayersForHotRestart() async {
  if (!kDebugMode) {
    return;
  }
  if (!(Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
    return;
  }
  final marker = mediaKitNativeReferenceHolderFile();
  if (!marker.existsSync()) {
    return;
  }
  final raw = marker.readAsStringSync().trim();
  if (raw.isEmpty) {
    try {
      marker.deleteSync();
    } on Object {
      // Another isolate may already have removed the stale marker.
    }
    return;
  }
  final address = int.tryParse(raw);
  if (address == null || address == 0) {
    try {
      marker.deleteSync();
    } on Object {
      // An invalid marker must not prevent a new debug player from starting.
    }
    return;
  }
  try {
    final referenceBuffer = Pointer<IntPtr>.fromAddress(address);
    for (var i = 0; i < NativeReferenceHolder.kReferenceBufferSize; i++) {
      (referenceBuffer + i).value = 0;
    }
  } on Object {
    try {
      marker.deleteSync();
    } on Object {
      // Cleanup failure is non-fatal for this debug-only recovery path.
    }
  }
}