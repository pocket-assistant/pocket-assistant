import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/a2ui/home_preview.dart';

void main() {
  testWidgets('captures the painted board as a PNG', (tester) async {
    final preview = HomePreviewController();
    await tester.pumpWidget(MaterialApp(
      home: RepaintBoundary(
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
    ));
    await tester.pumpAndSettle();

    final bytes = await tester.runAsync(() => preview.capture());

    expect(bytes, isNotNull);
    expect(bytes!.take(8).toList(), [137, 80, 78, 71, 13, 10, 26, 10]);
  });
}