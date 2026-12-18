import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Both photo screens share a single CameraX provider. Flutter cannot await a
/// State.dispose(), so the next route must wait for pending camera operations.
class PhotoCameraController extends CameraController {
  PhotoCameraController(CameraDescription camera)
      : super(camera, ResolutionPreset.max, enableAudio: false);

  static const _channel = MethodChannel('gnsklad/camera');
  static Future<void>? _pending;

  static Future<void> _serialize(Future<void> Function() action) async {
    final previous = _pending;
    final done = Completer<void>();
    _pending = done.future;
    try {
      if (previous != null) await previous;
      await action();
    } finally {
      // Complete the handoff even if this caller receives an error.
      if (identical(_pending, done.future)) _pending = null;
      done.complete();
    }
  }

  static Future<void> _releasePhotos() async {
    if (defaultTargetPlatform == TargetPlatform.android) {
      await _channel.invokeMethod<void>('releasePhotos');
    }
  }

  static Future<void> prepareScanner() =>
      _serialize(_releasePhotos).timeout(const Duration(seconds: 6));

  @override
  Future<void> initialize() => _serialize(super.initialize);

  @override
  Future<void> dispose() async {
    try {
      await _serialize(() async {
        try {
          await _releasePhotos();
        } finally {
          await super.dispose();
        }
      });
    } catch (error) {
      // State.dispose can't report this. The scanner rechecks before opening.
      debugPrint('Could not close photo camera: $error');
    }
  }
}
