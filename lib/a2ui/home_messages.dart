/// Canned A2UI envelopes for the Home surface.
///
/// These exist so the renderer can be built and tested before the harness can
/// produce them. When the Pi extension lands, this file goes away and the
/// envelopes arrive as tool results.
const homeSurfaceMessages = <Map<String, Object?>>[
  {
    'version': '1.0',
    'createSurface': {
      'surfaceId': 'home',
      'catalogId': 'https://a2ui.org/specification/v1_0/catalogs/basic/catalog.json',
    },
  },
  {
    'version': '1.0',
    'updateComponents': {
      'surfaceId': 'home',
      'components': [
        {'id': 'root', 'component': 'Column', 'children': ['greeting', 'quiet']},
        {'id': 'greeting', 'component': 'Text', 'text': 'Good morning, Riley'},
        {'id': 'quiet', 'component': 'Text', 'text': 'Nothing needs you right now.'},
      ],
    },
  },
];
