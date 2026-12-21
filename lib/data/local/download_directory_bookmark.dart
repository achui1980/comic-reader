import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:logging/logging.dart';

final _log = Logger('DownloadDirectoryBookmark');

/// MethodChannel bridging to `macos/Runner/DownloadDirectoryBookmark.swift`.
///
/// Persists/resolves a macOS App Sandbox security-scoped bookmark for a
/// user-chosen custom download directory so access survives app relaunches.
const MethodChannel _downloadBookmarkChannel = MethodChannel(
  'com.comicreader.comicReader/download_bookmark',
);

/// Test-only override for the platform check used by
/// [saveDownloadDirectoryBookmark] and [resolveDownloadDirectoryBookmark].
/// Must be reset to `null` by tests in `tearDown`.
@visibleForTesting
bool? debugIsMacOSOverrideForTest;

bool get _isMacOSForBookmark =>
    debugIsMacOSOverrideForTest ?? Platform.isMacOS;

/// Persists a security-scoped bookmark for [path] on macOS.
///
/// Returns `true` if saved (or no-op on non-macOS), `false` if the native
/// channel threw an exception.
Future<bool> saveDownloadDirectoryBookmark(String path) async {
  if (!_isMacOSForBookmark) return true;
  try {
    await _downloadBookmarkChannel.invokeMethod('saveBookmark', {
      'path': path,
    });
    return true;
  } catch (e, stack) {
    _log.warning('Failed to save download directory bookmark: $e', e, stack);
    return false;
  }
}

/// Resolves a previously-saved security-scoped bookmark on macOS and starts
/// accessing it, returning the resolved directory path or `null`.
Future<String?> resolveDownloadDirectoryBookmark() async {
  if (!_isMacOSForBookmark) return null;
  return _downloadBookmarkChannel.invokeMethod<String>('resolveBookmark');
}
