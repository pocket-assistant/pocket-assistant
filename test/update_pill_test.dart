import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/updater.dart';
import 'package:pocketassistant/widgets/update_banner.dart';

void main() {
  Widget pill(UpdatePill pill) => MaterialApp(
        home: Scaffold(body: Column(children: [pill])),
      );

  testWidgets('the pill names the available version and offers Update',
      (tester) async {
    await tester.pumpWidget(pill(const UpdatePill(
      versionName: '0.11.3',
      stage: UpdateStage.available,
    )));

    expect(find.text('Version 0.11.3 available'), findsOneWidget);
    expect(find.text('Update'), findsOneWidget);
  });

  testWidgets('the pill follows the download and install stages',
      (tester) async {
    await tester.pumpWidget(pill(const UpdatePill(
      versionName: '0.11.3',
      stage: UpdateStage.downloading,
      progress: 0.42,
    )));
    expect(find.text('42%'), findsOneWidget);

    await tester.pumpWidget(pill(const UpdatePill(
      versionName: '0.11.3',
      stage: UpdateStage.downloaded,
    )));
    expect(find.text('Install'), findsOneWidget);

    await tester.pumpWidget(pill(const UpdatePill(
      versionName: '0.11.3',
      stage: UpdateStage.available,
      error: 'Could not reach GitHub.',
    )));
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('no pill without a scoped updater', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(body: Column(children: [ComposerUpdatePill()])),
    ));

    expect(find.textContaining('available'), findsNothing);
  });
}
