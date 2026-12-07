import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/main.dart';

void main() {
  testWidgets('the scaffold renders', (tester) async {
    await tester.pumpWidget(const PocketAssistantApp());
    expect(find.text('Pocket Assistant'), findsOneWidget);
  });
}
