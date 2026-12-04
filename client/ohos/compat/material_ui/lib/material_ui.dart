// The pinned OHOS Flutter SDK still provides Material with TargetPlatform.ohos
// support. Share those types across the app and transitive users (e.g. Riverpod).
// This bridge is enabled only in the isolated HarmonyOS project.
// ignore: deprecated_member_use
export 'package:flutter/material.dart' hide TranslateAnimationSource;
