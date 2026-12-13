import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/a2ui/home_controller.dart';
import 'package:pocketassistant/a2ui/home_preview.dart';

Widget board(HomePreviewController preview) => MaterialApp(
  home: Center(
    child: RepaintBoundary(
      key: preview.boundaryKey,
      child: const SizedBox(
        width: 200,
        height: 120,
        child: ColoredBox(
          color: Colors.white,
          child: Center(child: Text('Home')),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('captures the painted board as a PNG', (tester) async {
    final preview = HomePreviewController();
    await tester.pumpWidget(board(preview));
    await tester.pumpAndSettle();

    final bytes = await tester.runAsync(() => preview.capture());

    expect(bytes, isNotNull);
    expect(bytes!.take(8).toList(), [137, 80, 78, 71, 13, 10, 26, 10]);
  });

  testWidgets('returns null instead of old bytes when nothing is painted', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox.shrink());
    final preview = HomePreviewController();

    final bytes = await tester.runAsync(() => preview.capture());

    expect(bytes, isNull);
  });

  testWidgets('a request answers with the PNG and matching meta', (
    tester,
  ) async {
    final data = Directory.systemTemp.createTempSync('home-preview-');
    addTearDown(() => data.deleteSync(recursive: true));
    final pocket = Directory('${data.path}/workspace/.pocket')
      ..createSync(recursive: true);
    File('${pocket.path}/home.json').writeAsStringSync(
      jsonEncode([
        {
          'version': '1.0',
          'createSurface': {'surfaceId': 'home', 'catalogId': 'pocket'},
        },
        {
          'version': '1.0',
          'updateComponents': {
            'surfaceId': 'home',
            'components': [
              {'id': 'root', 'component': 'Text', 'text': 'Hi'},
            ],
          },
        },
      ]),
    );
    final preview = HomePreviewController();
    final home = HomeController(dataDir: data);
    final request = HomePreviewRequest(
      preview: preview,
      home: home,
      dataDir: data,
    );
    addTearDown(request.dispose);
    await tester.pumpWidget(board(preview));
    await tester.pumpAndSettle();

    File('${pocket.path}/preview-request.json').writeAsStringSync(
      jsonEncode({'id': 'r1', 'requestedAt': 'now'}),
    );
    await tester.runAsync(request.check);

    final png = File('${pocket.path}/home.png');
    final metaFile = File('${pocket.path}/home.png.meta.json');
    final meta = jsonDecode(metaFile.readAsStringSync()) as Map;
    expect(png.existsSync(), isTrue);
    expect(meta['id'], 'r1');
    expect(meta['revision'], home.revision);
    expect(meta['width'], 400);
    expect(meta['height'], 240);
    expect(meta['capturedAt'], isA<String>());

    // The same id is answered once; a later ordinary capture may not steal it.
    final before = metaFile.lastModifiedSync();
    await tester.runAsync(request.check);
    expect(metaFile.lastModifiedSync(), before);
  });

  testWidgets('an ordinary capture of identical bytes leaves the PNG alone', (
    tester,
  ) async {
    final data = Directory.systemTemp.createTempSync('home-preview-');
    addTearDown(() => data.deleteSync(recursive: true));
    final preview = HomePreviewController();
    await tester.pumpWidget(board(preview));
    await tester.pumpAndSettle();

    expect(
      await tester.runAsync(() => preview.write(data, revision: 1)),
      isTrue,
    );
    final png = File('${data.path}/workspace/.pocket/home.png');
    final before = png.lastModifiedSync();

    expect(
      await tester.runAsync(() => preview.write(data, revision: 2)),
      isFalse,
    );
    expect(png.lastModifiedSync(), before);

    // A request always writes, so the guest's handshake can complete.
    expect(
      await tester.runAsync(
        () => preview.write(data, revision: 2, requestId: 'r2'),
      ),
      isTrue,
    );
    final meta =
        jsonDecode(
              File(
                '${data.path}/workspace/.pocket/home.png.meta.json',
              ).readAsStringSync(),
            )
            as Map;
    expect(meta['id'], 'r2');
  });
}
