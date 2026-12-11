import 'package:a2ui_core/a2ui_core.dart';
import 'package:a2ui_flutter/a2ui_flutter.dart';
import 'package:a2ui_flutter/basic_catalog.dart';
import 'package:flutter/material.dart';
import 'package:json_schema_builder/json_schema_builder.dart';

import '../theme/tokens.dart';

/// The Home surface's catalog. The A2UI protocol is unchanged; the component
/// vocabulary is the design system's, so the agent cannot set a colour, font,
/// radius or arbitrary size.
const pocketCatalogId = 'https://pocketassistant.app/a2ui/home.json';

Schema _ref(String name) => Schema.fromMap({
  r'$ref': 'common_types.json#/\$defs/$name',
});

Schema _weight() => Schema.fromMap({r'$ref': '#/\$defs/Weight'});

Schema _component(String name) => Schema.fromMap({'const': name});

Schema _object({
  required String name,
  required Map<String, Schema> properties,
  required List<String> required,
}) => Schema.fromMap({
  'type': 'object',
  'properties': {'component': _component(name), ...properties},
  'required': ['component', ...required],
});

CatalogImplementation pocketCatalog() {
  final basic = BasicCatalog.v1_0();
  return CatalogImplementation(
    id: pocketCatalogId,
    schemaId: pocketCatalogId,
    title: 'Pocket Assistant Home',
    description: 'The Home surface for Pocket Assistant, in the app design system.',
    protocolVersion: A2uiProtocolVersion.v1_0,
    instructions: _instructions,
    components: [
      _column,
      _row,
      _list,
      _card,
      _questionCard,
      _text,
      _pill,
      _choice,
      _button,
      _divider,
      _icon,
      _weatherIcon,
      _image,
    ],
    functions: basic.functions.values.toList(),
    definitions: basic.definitions,
  );
}

const _instructions = '''
# Pocket Home catalog

The Home board is a vertical Column inside the app's page padding. Put one card
per subject, separated by the Column's gap. Do not nest cards.

- Column / Row / List: children, gap (8, 12, 16, 24), justify, align.
- Card: tone surface (white) or sand (weather/highlight), child.
- Text: display (large number), title (question), heading, body, label
  (uppercase small), caption; tone ink, muted or faint.
- Pill: text, tone accent, neutral or green. Use for status, not for headings.
- QuestionCard: question, choices, primary, dismiss, optional label and pill.
  It supplies the white card, "Chief is asking" kicker, pill and action row. Use
  it instead of hand-building the question from a Card and Column.
- Choice: title, subtitle, value, selected, action. One choice row per option.
- Button: primary or borderless, child, action.
- Icon: a fixed name. Image: an https URL, otherwise omit it.
- WeatherIcon: condition clear/partly/cloudy/rain/snow/storm/fog, size medium/large.
  Use one large icon in the weather card.

The first card is usually the date/weather or the question. Use at most one
question card per screen. Never invent a component or a colour. If nothing is
worth showing, do not render Home.

Example:

```json
[
  {"version":"1.0","createSurface":{"surfaceId":"home","catalogId":"https://pocketassistant.app/a2ui/home.json"}},
  {"version":"1.0","updateComponents":{"surfaceId":"home","components":[
    {"id":"root","component":"Column","gap":"16","children":["date","ask"]},
    {"id":"date","component":"Text","variant":"caption","tone":"muted","text":"Wednesday, 16 December"},
    {"id":"ask","component":"Card","tone":"surface","child":"askCol"},
    {"id":"askCol","component":"Column","gap":"12","children":["label","q","choices","actions"]},
    {"id":"label","component":"Text","variant":"label","tone":"muted","text":"CHIEF IS ASKING"},
    {"id":"q","component":"Text","variant":"title","text":"Which flight to Seattle?"},
    {"id":"choices","component":"Column","gap":"8","children":["a","b"]},
    {"id":"a","component":"Choice","title":"6:40 PM · nonstop","subtitle":"arrives 9:05 PM · \$312 · Alaska","value":"a","selected":true,"action":{"event":{"name":"choose_flight","context":{"value":"a"}}}},
    {"id":"b","component":"Choice","title":"9:15 PM · 1 stop","subtitle":"arrives 12:40 AM · \$248 · Delta","value":"b","action":{"event":{"name":"choose_flight","context":{"value":"b"}}}},
    {"id":"actions","component":"Row","gap":"8","children":["hold","other"]},
    {"id":"hold","component":"Button","variant":"primary","action":{"event":{"name":"hold_fare"}},"child":"holdText"},
    {"id":"holdText","component":"Text","variant":"body","tone":"ink","text":"Hold this fare"},
    {"id":"other","component":"Button","variant":"borderless","action":{"event":{"name":"other_times"}},"child":"otherText"},
    {"id":"otherText","component":"Text","variant":"body","tone":"ink","text":"Other times"}
  ]}}
]
```
''';

final _column = ComponentImplementation(
  name: 'Column',
  schema: _object(
    name: 'Column',
    properties: {
      'children': _ref('ChildList'),
      'gap': _gapSchema(),
      'justify': _justifySchema(),
      'align': _alignSchema(),
      'weight': _weight(),
    },
    required: ['children'],
  ),
  builder: (context, node, props, buildChild) => _flex(Axis.vertical, props, buildChild),
);

final _row = ComponentImplementation(
  name: 'Row',
  schema: _object(
    name: 'Row',
    properties: {
      'children': _ref('ChildList'),
      'gap': _gapSchema(),
      'justify': _justifySchema(),
      'align': _alignSchema(),
      'weight': _weight(),
    },
    required: ['children'],
  ),
  builder: (context, node, props, buildChild) => _flex(Axis.horizontal, props, buildChild),
);

final _list = ComponentImplementation(
  name: 'List',
  schema: _object(
    name: 'List',
    properties: {
      'children': _ref('ChildList'),
      'direction': Schema.string(enumValues: ['vertical', 'horizontal']),
      'gap': _gapSchema(),
      'align': _alignSchema(),
      'weight': _weight(),
    },
    required: ['children'],
  ),
  builder: (context, node, props, buildChild) =>
      _flex(props.string('direction') == 'horizontal' ? Axis.horizontal : Axis.vertical, props, buildChild),
);

final _card = ComponentImplementation(
  name: 'Card',
  schema: _object(
    name: 'Card',
    properties: {
      'child': _ref('Child'),
      'tone': Schema.string(enumValues: ['surface', 'sand']),
      'weight': _weight(),
    },
    required: ['child'],
  ),
  builder: (context, node, props, buildChild) {
    final child = props.child('child');
    final sand = props.string('tone') == 'sand';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: sand ? Pd.sand : Pd.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Pd.hairline),
      ),
      child: child == null ? const SizedBox.shrink() : buildChild(child),
    );
  },
);

final _text = ComponentImplementation(
  name: 'Text',
  schema: _object(
    name: 'Text',
    properties: {
      'text': _ref('DynamicString'),
      'variant': Schema.string(
        enumValues: ['display', 'title', 'heading', 'body', 'label', 'caption'],
      ),
      'tone': Schema.string(enumValues: ['ink', 'muted', 'faint']),
      'weight': _weight(),
    },
    required: ['text'],
  ),
  builder: (context, node, props, buildChild) {
    final variant = props.string('variant') ?? 'body';
    final text = props.string('text') ?? '';
    final style = _textStyle(variant).copyWith(color: _toneColor(props.string('tone')));
    return Text(
      variant == 'label' ? text.toUpperCase() : text,
      style: style,
    );
  },
);

final _pill = ComponentImplementation(
  name: 'Pill',
  schema: _object(
    name: 'Pill',
    properties: {
      'text': _ref('DynamicString'),
      'tone': Schema.string(enumValues: ['accent', 'neutral', 'green']),
    },
    required: ['text'],
  ),
  builder: (context, node, props, buildChild) =>
      _pillBox(props.string('text') ?? '', props.string('tone') ?? 'neutral'),
);

Widget _pillBox(String text, String tone) {
  final (background, foreground) = switch (tone) {
    'accent' => (Pd.accentSoft, Pd.accentInk),
    'green' => (Pd.liveSoft, Pd.liveGreen),
    _ => (Pd.sand, Pd.muted),
  };
  return Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(999)),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(fontSize: 9, letterSpacing: .7, fontWeight: FontWeight.w500, color: foreground),
    ),
  );
}

final _questionCard = ComponentImplementation(
  name: 'QuestionCard',
  schema: _object(
    name: 'QuestionCard',
    properties: {
      'question': _ref('DynamicString'),
      'choices': _ref('ChildList'),
      'primary': _ref('Child'),
      'dismiss': _ref('Child'),
      'label': _ref('DynamicString'),
      'pill': _ref('DynamicString'),
      'weight': _weight(),
    },
    required: ['question', 'choices', 'primary', 'dismiss'],
  ),
  builder: (context, node, props, buildChild) {
    final question = props.string('question') ?? '';
    final label = (props.string('label') ?? 'Chief is asking').toUpperCase();
    final pill = props.string('pill') ?? 'needs you';
    final choices = props.children('choices');
    final primary = props.child('primary');
    final dismiss = props.child('dismiss');
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Pd.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Pd.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            children: [
              Text(
                label,
                style: const TextStyle(
                  fontSize: 9.5,
                  letterSpacing: .9,
                  fontWeight: FontWeight.w500,
                  color: Pd.faint,
                ),
              ),
              const Spacer(),
              if (pill.isNotEmpty) _pillBox(pill, 'accent'),
            ],
          ),
          Text(question, style: _textStyle('title').copyWith(color: Pd.ink)),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 8,
            children: [for (final child in choices) buildChild(child)],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (primary != null) buildChild(primary),
              if (primary != null && dismiss != null) const SizedBox(width: 8),
              if (dismiss != null) buildChild(dismiss),
            ],
          ),
        ],
      ),
    );
  },
);

final _choice = ComponentImplementation(
  name: 'Choice',
  schema: _object(
    name: 'Choice',
    properties: {
      'title': _ref('DynamicString'),
      'subtitle': _ref('DynamicString'),
      'value': Schema.string(),
      'selected': Schema.boolean(),
      'action': _ref('Action'),
      'weight': _weight(),
    },
    required: ['title', 'value'],
  ),
  builder: (context, node, props, buildChild) {
    final selected = props.boolean('selected') ?? false;
    final action = props.action('action');
    return InkWell(
      onTap: action,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
        decoration: BoxDecoration(
          color: Pd.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: selected ? Pd.accent : Pd.hairline, width: selected ? 1.5 : 1),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(props.string('title') ?? '', style: const TextStyle(fontSize: 13.5)),
                  if ((props.string('subtitle') ?? '').isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(props.string('subtitle') ?? '', style: const TextStyle(fontSize: 11, color: Pd.muted)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: selected ? Pd.accent : Colors.transparent,
                border: Border.all(color: selected ? Pd.accent : Pd.hairline, width: 1.5),
              ),
              child: selected
                  ? const Icon(Icons.circle, size: 7, color: Colors.white)
                  : null,
            ),
          ],
        ),
      ),
    );
  },
);

final _button = ComponentImplementation(
  name: 'Button',
  schema: _object(
    name: 'Button',
    properties: {
      'child': _ref('Child'),
      'variant': Schema.string(enumValues: ['primary', 'borderless']),
      'action': _ref('Action'),
      'weight': _weight(),
    },
    required: ['child', 'action'],
  ),
  builder: (context, node, props, buildChild) {
    final child = props.child('child');
    final label = child == null ? const SizedBox.shrink() : buildChild(child);
    final onPressed = props.action('action');
    if (props.string('variant') == 'borderless') {
      return TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(foregroundColor: Pd.accentInk),
        child: label,
      );
    }
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(backgroundColor: Pd.accent, foregroundColor: Colors.white),
      child: label,
    );
  },
);

final _divider = ComponentImplementation(
  name: 'Divider',
  schema: BasicComponents.api.components['Divider']!.schema,
  builder: (context, node, props, buildChild) => const Divider(height: 1, color: Pd.hairline),
);

final _icon = ComponentImplementation(
  name: 'Icon',
  schema: BasicComponents.api.components['Icon']!.schema,
  builder: (context, node, props, buildChild) {
    final name = props.string('name') ?? 'info';
    return Icon(_icons[name] ?? Icons.circle_outlined, size: 20, color: Pd.muted);
  },
);

final _weatherIcon = ComponentImplementation(
  name: 'WeatherIcon',
  schema: _object(
    name: 'WeatherIcon',
    properties: {
      'condition': Schema.string(
        enumValues: ['clear', 'partly', 'cloudy', 'rain', 'snow', 'storm', 'fog'],
      ),
      'size': Schema.string(enumValues: ['medium', 'large']),
      'weight': _weight(),
    },
    required: ['condition'],
  ),
  builder: (context, node, props, buildChild) {
    final condition = props.string('condition') ?? 'cloudy';
    final large = props.string('size') == 'large';
    return Icon(
      _weatherIcons[condition] ?? Icons.cloud_outlined,
      size: large ? 64 : 28,
      color: Pd.accentInk,
    );
  },
);

const _weatherIcons = <String, IconData>{
  'clear': Icons.wb_sunny_outlined,
  'partly': Icons.wb_cloudy_outlined,
  'cloudy': Icons.cloud_outlined,
  'rain': Icons.water_drop_outlined,
  'snow': Icons.ac_unit,
  'storm': Icons.thunderstorm_outlined,
  'fog': Icons.blur_on,
};

final _image = ComponentImplementation(
  name: 'Image',
  schema: BasicComponents.api.components['Image']!.schema,
  builder: (context, node, props, buildChild) {
    final url = props.string('url') ?? '';
    if (!url.startsWith('https://')) return const SizedBox.shrink();
    final height = switch (props.string('variant')) {
      'smallFeature' => 96.0,
      'largeFeature' => 220.0,
      'header' => 180.0,
      'icon' => 32.0,
      'avatar' => 44.0,
      _ => 160.0,
    };
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Image.network(
        url,
        height: height,
        width: double.infinity,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    );
  },
);

Schema _gapSchema() => Schema.string(enumValues: ['8', '12', '16', '24']);
Schema _justifySchema() => Schema.string(
  enumValues: ['start', 'center', 'end', 'spaceBetween', 'spaceAround', 'spaceEvenly'],
);
Schema _alignSchema() => Schema.string(
  enumValues: ['start', 'center', 'end', 'stretch'],
);

TextStyle _textStyle(String variant) => switch (variant) {
  'display' => const TextStyle(fontSize: 48, height: 1.05, fontWeight: FontWeight.w400),
  'title' => const TextStyle(fontSize: 22, height: 1.2, fontWeight: FontWeight.w500),
  'heading' => const TextStyle(fontSize: 17, height: 1.25, fontWeight: FontWeight.w500),
  'label' => const TextStyle(fontSize: 9.5, letterSpacing: .9, fontWeight: FontWeight.w500),
  'caption' => const TextStyle(fontSize: 11, height: 1.35),
  _ => const TextStyle(fontSize: 13.5, height: 1.4),
};

Color _toneColor(String? tone) => switch (tone) {
  'muted' => Pd.muted,
  'faint' => Pd.faint,
  _ => Pd.ink,
};

Widget _flex(Axis axis, ComponentProps props, ChildWidgetBuilder buildChild) {
  final children = props.children('children');
  final gap = double.tryParse(props.string('gap') ?? '') ?? 16;
  final justify = switch (props.string('justify')) {
    'center' => MainAxisAlignment.center,
    'end' => MainAxisAlignment.end,
    'spaceBetween' => MainAxisAlignment.spaceBetween,
    'spaceAround' => MainAxisAlignment.spaceAround,
    'spaceEvenly' => MainAxisAlignment.spaceEvenly,
    _ => MainAxisAlignment.start,
  };
  final align = switch (props.string('align')) {
    'start' => CrossAxisAlignment.start,
    'center' => CrossAxisAlignment.center,
    'end' => CrossAxisAlignment.end,
    _ => CrossAxisAlignment.stretch,
  };
  final widgets = <Widget>[];
  for (final child in children) {
    final weight = ComponentProps(child.props.peek()).number('weight') ?? 0;
    final built = buildChild(child);
    widgets.add(weight > 0
        ? Expanded(flex: (weight * 100).round().clamp(1, 1000000), child: built)
        : built);
  }
  return Flex(
    direction: axis,
    mainAxisAlignment: justify,
    crossAxisAlignment: align,
    mainAxisSize: axis == Axis.vertical ? MainAxisSize.min : MainAxisSize.max,
    spacing: gap,
    children: widgets,
  );
}

const _icons = <String, IconData>{
  'calendarToday': Icons.calendar_today_outlined,
  'event': Icons.event_outlined,
  'locationOn': Icons.location_on_outlined,
  'mail': Icons.mail_outline,
  'notifications': Icons.notifications_none,
  'search': Icons.search,
  'star': Icons.star_outline,
  'warning': Icons.warning_amber_outlined,
  'check': Icons.check,
  'arrowForward': Icons.arrow_forward,
  'person': Icons.person_outline,
  'home': Icons.home_outlined,
  'info': Icons.info_outline,
  'settings': Icons.settings_outlined,
};
