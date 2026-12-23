import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:extended_image/extended_image.dart';

/// Native implementation - loads image from local file system.
/// [onCompleted] allows callers to provide a custom widget for completed state
/// (e.g., for JMC unscrambling). If null, uses default state.completedWidget.
Widget buildFileImage({
  required String path,
  required BoxFit fit,
  required VoidCallback onFailed,
  double? width,
  Alignment alignment = Alignment.center,
  ValueChanged<ui.Image>? onImageLoaded,
  Widget Function(ExtendedImageState state)? onCompleted,
}) {
  return ExtendedImage.file(
    File(path),
    width: width,
    fit: fit,
    alignment: alignment,
    loadStateChanged: (state) {
      switch (state.extendedImageLoadState) {
        case LoadState.loading:
          return const Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          );
        case LoadState.completed:
          final resolved = state.extendedImageInfo?.image;
          if (resolved != null) {
            onImageLoaded?.call(resolved);
          }
          if (onCompleted != null) {
            return onCompleted(state);
          }
          return state.completedWidget;
        case LoadState.failed:
          onFailed();
          return const Center(
            child: CircularProgressIndicator(strokeWidth: 2),
          );
      }
    },
  );
}
