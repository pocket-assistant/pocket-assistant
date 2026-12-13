import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/agent/attachment_intake.dart';

void main() {
  testWidgets('a noisy photo is shrunk before the guest sees it', (tester) async {
    // Image decode/encode returns through the platform, so it needs a real
    // event loop; testWidgets otherwise fakes time and the futures never land.
    final png = await tester.runAsync(() async {
      const width = 1200;
      const height = 900;
      final pixels = Uint8List(width * height * 4);
      var seed = 12345;
      for (var i = 0; i < pixels.length; i += 4) {
        seed = (seed * 1103515245 + 12345) & 0x7fffffff;
        pixels[i] = seed & 0xff;
        pixels[i + 1] = (seed >> 8) & 0xff;
        pixels[i + 2] = (seed >> 16) & 0xff;
        pixels[i + 3] = 0xff;
      }
      final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
      final descriptor = ui.ImageDescriptor.raw(
        buffer,
        width: width,
        height: height,
        pixelFormat: ui.PixelFormat.rgba8888,
      );
      final codec = await descriptor.instantiateCodec();
      final image = (await codec.getNextFrame()).image;
      return image.toByteData(format: ui.ImageByteFormat.png);
    });
    expect(png, isNotNull);
    expect(png!.lengthInBytes, greaterThan(200 * 1024));

    final shrunk = await tester.runAsync(
      () => AttachmentIntake.shrinkImage(png.buffer.asUint8List()),
    );

    expect(shrunk, isNotNull);
    expect(shrunk!.length, lessThanOrEqualTo(200 * 1024));
  });
}