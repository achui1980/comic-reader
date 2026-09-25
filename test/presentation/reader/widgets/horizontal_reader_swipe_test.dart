import 'dart:typed_data';

import 'package:comic_reader/presentation/reader/widgets/manga_image_network_view.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

/// Regression: in the horizontal reader, gesture-mode pages that open with
/// `initialScale > 1` swallow the swipe (ExtendedImageGesturePageView only
/// accepts a page drag while totalScale <= 1), so pages could not be turned
/// on portrait phones.
Uint8List _png(int w, int h) =>
    Uint8List.fromList(img.encodePng(img.Image(width: w, height: h)));

Future<int> _swipeLeftAndGetPage(
  WidgetTester tester,
  GestureConfig Function() config,
) async {
  final bytes = _png(700, 1000); // aspect 0.7, typical manga page
  final controller = ExtendedPageController();
  int page = 0;
  await tester.binding.setSurfaceSize(const Size(412, 915)); // Pixel 7-ish
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: ExtendedImageGesturePageView.builder(
      controller: controller,
      itemCount: 3,
      onPageChanged: (i) => page = i,
      itemBuilder: (_, i) => ExtendedImage.memory(
        bytes,
        fit: BoxFit.contain,
        mode: ExtendedImageMode.gesture,
        initGestureConfigHandler: (_) => config(),
      ),
    ),
  ));
  await tester.runAsync(() => Future.delayed(const Duration(milliseconds: 300)));
  await tester.pumpAndSettle();
  // A normal "next page" swipe: ~40% screen width, right -> left.
  await tester.fling(
      find.byType(ExtendedImageGesturePageView), const Offset(-170, 0), 1500);
  await tester.pumpAndSettle();
  return page;
}

void main() {
  test('readerPageGestureConfig does not pre-zoom pages', () {
    final config = readerPageGestureConfig();
    expect(config.initialScale, 1.0);
    expect(config.inPageView, isTrue);
  });

  testWidgets('left swipe turns page with readerPageGestureConfig',
      (tester) async {
    expect(await _swipeLeftAndGetPage(tester, readerPageGestureConfig), 1);
  });
}
