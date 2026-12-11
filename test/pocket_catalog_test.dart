import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/a2ui/pocket_catalog.dart';
import 'package:pocketassistant/a2ui/surface_host.dart';
import 'package:pocketassistant/theme/tokens.dart';

void main() {
  testWidgets('the pocket catalog renders a Home card in the design system', (tester) async {
    final processor = MessageProcessor<ComponentImplementation>(
      catalogs: [pocketCatalog()],
      defaultVersion: A2uiProtocolVersion.v1_0,
    );
    addTearDown(processor.dispose);
    processor.processMessages([
      {
        'version': '1.0',
        'createSurface': {'surfaceId': 'home', 'catalogId': pocketCatalogId},
      },
      {
        'version': '1.0',
        'updateComponents': {
          'surfaceId': 'home',
          'components': [
            {'id': 'root', 'component': 'Column', 'gap': '16', 'children': ['date', 'ask']},
            {'id': 'date', 'component': 'Text', 'variant': 'caption', 'tone': 'muted', 'text': 'Wednesday, 16 December'},
            {'id': 'ask', 'component': 'Card', 'tone': 'surface', 'child': 'askCol'},
            {'id': 'askCol', 'component': 'Column', 'gap': '12', 'children': ['label', 'q', 'a']},
            {'id': 'label', 'component': 'Text', 'variant': 'label', 'tone': 'muted', 'text': 'Chief is asking'},
            {'id': 'q', 'component': 'Text', 'variant': 'title', 'text': 'Which flight to Seattle?'},
            {'id': 'a', 'component': 'Choice', 'title': '6:40 PM · nonstop', 'subtitle': 'arrives 9:05 PM · \$312 · Alaska', 'value': 'a', 'selected': true},
          ],
        },
      },
    ]);

    final surface = processor.model.getSurface('home');
    expect(surface, isNotNull);
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(body: A2uiSurface(surface: surface!)),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Wednesday, 16 December'), findsOneWidget);
    expect(find.text('Which flight to Seattle?'), findsOneWidget);
    expect(find.text('CHIEF IS ASKING'), findsOneWidget);
    expect(find.text('6:40 PM · nonstop'), findsOneWidget);
  });

  testWidgets('QuestionCard supplies the card, kicker, pill and actions', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: SurfaceHost(
          surfaceId: 'home',
          messages: [
            {
              'version': '1.0',
              'createSurface': {'surfaceId': 'home', 'catalogId': pocketCatalogId},
            },
            {
              'version': '1.0',
              'updateComponents': {
                'surfaceId': 'home',
                'components': [
                  {'id': 'root', 'component': 'Column', 'children': ['ask']},
                  {
                    'id': 'ask',
                    'component': 'QuestionCard',
                    'question': 'Move the 9:30 AM with Dana?',
                    'choices': ['a'],
                    'primary': 'go',
                    'dismiss': 'later',
                  },
                  {
                    'id': 'a',
                    'component': 'Choice',
                    'title': 'Move it to 10:30 AM',
                    'value': 'move',
                  },
                  {
                    'id': 'go',
                    'component': 'Button',
                    'variant': 'primary',
                    'action': {'event': {'name': 'choose'}},
                    'child': 'goText',
                  },
                  {'id': 'goText', 'component': 'Text', 'text': 'Ask Dana'},
                  {
                    'id': 'later',
                    'component': 'Button',
                    'variant': 'borderless',
                    'action': {'event': {'name': 'dismiss_home'}},
                    'child': 'laterText',
                  },
                  {'id': 'laterText', 'component': 'Text', 'text': 'Not now'},
                ],
              },
            },
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('CHIEF IS ASKING'), findsOneWidget);
    expect(find.text('NEEDS YOU'), findsOneWidget);
    expect(find.text('Move the 9:30 AM with Dana?'), findsOneWidget);
    expect(find.text('Move it to 10:30 AM'), findsOneWidget);
    expect(find.text('Ask Dana'), findsOneWidget);
    expect(find.text('Not now'), findsOneWidget);
  });

  testWidgets('a Home button reaches the action bridge with its prompt', (tester) async {
    A2uiRendererAction? seen;
    await tester.pumpWidget(MaterialApp(
      theme: buildTheme(),
      home: Scaffold(
        body: SurfaceHost(
          surfaceId: 'home',
          onAction: (action) => seen = action,
          messages: [
            {
              'version': '1.0',
              'createSurface': {'surfaceId': 'home', 'catalogId': pocketCatalogId},
            },
            {
              'version': '1.0',
              'updateComponents': {
                'surfaceId': 'home',
                'components': [
                  {'id': 'root', 'component': 'Column', 'children': ['go']},
                  {
                    'id': 'go',
                    'component': 'Button',
                    'variant': 'primary',
                    'action': {
                      'event': {
                        'name': 'choose',
                        'context': {'prompt': 'Ask Dana if 10:30 works.'},
                      },
                    },
                    'child': 'goText',
                  },
                  {'id': 'goText', 'component': 'Text', 'text': 'Ask Dana'},
                ],
              },
            },
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Ask Dana'));
    await tester.pumpAndSettle();

    expect(seen?.name, 'choose');
    expect(seen?.context['prompt'], 'Ask Dana if 10:30 works.');
  });
}
