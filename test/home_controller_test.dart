import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/a2ui/home_controller.dart';
import 'package:pocketassistant/a2ui/pocket_catalog.dart';

void main() {
  late Directory data;
  late File file;

  setUp(() {
    data = Directory.systemTemp.createTempSync('home-controller-');
    file = File('${data.path}/workspace/.pocket/home.json');
    file.parent.createSync(recursive: true);
  });
  tearDown(() => data.deleteSync(recursive: true));

  test('pins the surface and catalog the app can render', () async {
    file.writeAsStringSync(jsonEncode([
      {
        'version': '1.0',
        'createSurface': {'surfaceId': 'other', 'catalogId': 'basic'},
      },
      {
        'version': '1.0',
        'updateComponents': {
          'surfaceId': 'other',
          'components': [
            {'id': 'root', 'component': 'Text', 'text': 'Hi'},
          ],
        },
      },
    ]));
    final home = HomeController(dataDir: data);

    await home.load();

    final create = home.messages.first['createSurface'] as Map;
    expect(create['surfaceId'], 'home');
    expect(create['catalogId'], pocketCatalogId);
    expect((home.messages.last['updateComponents'] as Map)['surfaceId'], 'home');
    expect(home.isEmpty, isFalse);
  });

  test('a corrupt file is reported and leaves Home empty', () async {
    file.writeAsStringSync('not json');
    final home = HomeController(dataDir: data);

    await home.load();

    expect(home.isEmpty, isTrue);
    expect(home.error, isNotNull);
  });
}