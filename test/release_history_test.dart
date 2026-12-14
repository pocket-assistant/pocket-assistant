import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/update/release_history.dart';

ReleaseEntry entry(
  String version, {
  String published = '2026-12-01T10:00:00Z',
  String body = '',
}) =>
    ReleaseEntry(
      version: version,
      title: 'v$version',
      body: body.isEmpty ? 'Changes in $version.' : body,
      isPrerelease: version.contains('-pre+'),
      publishedAt: DateTime.parse(published),
    );

void main() {
  group('buildChangelogMarkdown', () {
    test('a stable build sees stable notes only, down to its version', () {
      final markdown = buildChangelogMarkdown(
        [
          entry('0.11.4', published: '2026-12-20T10:00:00Z'),
          entry('0.11.3-pre+24', published: '2026-12-12T10:00:00Z'),
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
          entry('0.11.2', published: '2026-12-01T10:00:00Z'),
        ],
        installedVersion: '0.11.3',
      );

      expect(markdown, contains('## 0.11.3 — 2026-12-10 — stable'));
      expect(markdown, contains('## 0.11.2 — 2026-12-01 — stable'));
      expect(markdown, isNot(contains('0.11.4')));
      expect(markdown, isNot(contains('-pre+')));
      expect(
        markdown.indexOf('## 0.11.3'),
        lessThan(markdown.indexOf('## 0.11.2')),
      );
    });

    test('a pre-release build gets the stable notes and its own chain', () {
      final markdown = buildChangelogMarkdown(
        [
          entry('0.11.3-pre+25', published: '2026-12-12T10:00:00Z'),
          entry('0.11.3-pre+24', published: '2026-12-11T10:00:00Z'),
          entry(
            '0.11.3',
            published: '2026-12-13T10:00:00Z',
            body: 'The full 0.11.3 release.',
          ),
          entry('0.11.3-pre+23', published: '2026-12-10T10:00:00Z'),
          entry('0.11.2', published: '2026-12-01T10:00:00Z'),
        ],
        installedVersion: '0.11.3-pre+24',
      );

      // The stable body is the full release, even though it is newer.
      expect(markdown, contains('## 0.11.3 — 2026-12-13 — stable'));
      expect(markdown, contains('The full 0.11.3 release.'));
      expect(markdown, contains('## 0.11.2 — 2026-12-01 — stable'));
      expect(
        markdown,
        contains('## 0.11.3-pre+24 — 2026-12-11 — pre-release'),
      );
      expect(
        markdown,
        contains('## 0.11.3-pre+23 — 2026-12-10 — pre-release'),
      );
      expect(markdown, isNot(contains('0.11.3-pre+25')));
      // Stable context first, then the pre chain newest first.
      expect(
        markdown.indexOf('## 0.11.3 —'),
        lessThan(markdown.indexOf('## 0.11.3-pre+24')),
      );
      expect(
        markdown.indexOf('## 0.11.3-pre+24'),
        lessThan(markdown.indexOf('## 0.11.3-pre+23')),
      );
    });

    test('an installed tag missing from the fetch keeps every entry', () {
      final markdown = buildChangelogMarkdown(
        [
          entry('0.11.3-pre+26', published: '2026-12-14T10:00:00Z'),
          entry('0.11.3-pre+25', published: '2026-12-13T10:00:00Z'),
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
        ],
        installedVersion: '0.11.3-pre+24',
      );

      expect(markdown, contains('0.11.3-pre+26'));
      expect(markdown, contains('0.11.3-pre+25'));
      expect(markdown, contains('not in the fetched releases'));
    });

    test('no entries is a clear stub', () {
      expect(
        buildChangelogMarkdown(const [], installedVersion: '0.11.3'),
        contains('No release notes cached yet.'),
      );
    });

    test('a long body and a long file are truncated', () {
      final longBody = 'x' * 30000;
      final one = buildChangelogMarkdown(
        [entry('0.11.3', body: longBody)],
        installedVersion: '0.11.3',
      );
      expect(one, contains('[Entry truncated at 20 KB.]'));
      expect(one.length, lessThan(30000));

      final many = buildChangelogMarkdown(
        [
          for (var i = 9; i >= 0; i--)
            entry(
              '0.11.$i',
              body: 'y' * 15000,
              published: '2026-12-${'${i + 1}'.padLeft(2, '0')}',
            ),
        ],
        installedVersion: '0.11.9',
      );
      expect(many.length, lessThanOrEqualTo(120000 + 40));
      expect(many, endsWith('_[Changelog truncated.]_'));
    });
  });

  group('parseReleaseHistory', () {
    test('keeps real app tags, drops drafts and other releases', () {
      final parsed = parseReleaseHistory([
        {
          'tag_name': 'runtime-deadbeef',
          'prerelease': true,
          'published_at': '2026-12-15T10:00:00Z',
        },
        {
          'tag_name': 'evidence-1',
          'published_at': '2026-12-15T10:00:00Z',
        },
        {
          'tag_name': 'v0.11.3',
          'draft': true,
          'published_at': '2026-12-14T10:00:00Z',
        },
        {
          'tag_name': 'v0.11.3-pre+2',
          'prerelease': true,
          'name': 'v0.11.3-pre+2',
          'body': ' pre notes ',
          'published_at': '2026-12-11T10:00:00Z',
        },
        {
          'tag_name': 'v0.11.3',
          'name': 'v0.11.3',
          'body': 'full notes',
          'published_at': '2026-12-10T10:00:00Z',
        },
        {
          'tag_name': 'v0.11.3-pre+10',
          'prerelease': true,
          'published_at': '2026-12-09T10:00:00Z',
        },
        'nonsense',
      ]);

      expect(
        parsed.map((item) => item.version).toList(),
        ['0.11.3-pre+2', '0.11.3', '0.11.3-pre+10'],
      );
      expect(parsed.first.isPrerelease, isTrue);
      expect(parsed.first.body, 'pre notes');
      expect(parsed[1].body, 'full notes');
      expect(parsed[1].isPrerelease, isFalse);
      expect(parsed.first.title, 'v0.11.3-pre+2');
    });

    test('newest is by publish date, not by tag order', () {
      final parsed = parseReleaseHistory([
        {
          'tag_name': 'v0.11.3-pre+9',
          'prerelease': true,
          'published_at': '2026-12-09T10:00:00Z',
        },
        {
          'tag_name': 'v0.11.3-pre+10',
          'prerelease': true,
          'published_at': '2026-12-10T10:00:00Z',
        },
      ]);

      expect(parsed.first.version, '0.11.3-pre+10');
    });

    test('a response that is not a list is a format error', () {
      expect(() => parseReleaseHistory({'message': 'rate limited'}),
          throwsFormatException);
    });
  });

  group('ReleaseHistoryStore', () {
    late Directory data;
    late DateTime now;

    setUp(() {
      data = Directory.systemTemp.createTempSync('release-history-');
      now = DateTime.parse('2026-12-13T12:00:00Z');
    });
    tearDown(() => data.deleteSync(recursive: true));

    File markdownFile() => File('${data.path}/workspace/.pocket/changelog.md');

    test('writes the changelog atomically and keeps it for six hours', () async {
      var fetches = 0;
      Future<List<ReleaseEntry>> fetch() async {
        fetches++;
        return [
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
          entry('0.11.2', published: '2026-12-01T10:00:00Z'),
        ];
      }

      final first = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: fetch,
        now: now,
      ).ensure();

      expect(fetches, 1);
      expect(
        markdownFile().readAsStringSync(),
        first,
      );
      expect(File('${markdownFile().path}.tmp').existsSync(), isFalse);
      expect(File('${data.path}/release-history.json').existsSync(), isTrue);

      final second = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: fetch,
        now: now.add(const Duration(hours: 5)),
      ).ensure();

      expect(fetches, 1);
      expect(second, first);
    });

    test('refreshes an old cache', () async {
      var fetches = 0;
      Future<List<ReleaseEntry>> fetch() async {
        fetches++;
        return [
          entry(
            fetches == 1 ? '0.11.3' : '0.11.4',
            published: '2026-12-10T10:00:00Z',
          ),
        ];
      }

      await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: fetch,
        now: now,
      ).ensure();
      final refreshed = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.4',
        fetch: fetch,
        now: now.add(const Duration(hours: 7)),
      ).ensure();

      expect(fetches, 2);
      expect(refreshed, contains('## 0.11.4'));
      expect(refreshed, isNot(contains('## 0.11.3')));
    });

    test('an offline refresh falls back to the stale cache', () async {
      await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: () async => [
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
        ],
        now: now,
      ).ensure();

      final offline = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: () async => throw const SocketException('offline'),
        now: now.add(const Duration(hours: 7)),
      ).ensure();

      expect(offline, contains('## 0.11.3'));
      expect(offline, isNot(contains('No release notes cached yet')));
    });

    test('a first run offline writes the stub', () async {
      final markdown = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: () async => throw const SocketException('offline'),
        now: now,
      ).ensure();

      expect(markdown, contains('No release notes cached yet.'));
      expect(markdownFile().existsSync(), isTrue);
      expect(markdownFile().readAsStringSync(), markdown);
    });

    test('reuses the cache across installed versions', () async {
      var fetches = 0;
      Future<List<ReleaseEntry>> fetch() async {
        fetches++;
        return [
          entry('0.11.4', published: '2026-12-12T10:00:00Z'),
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
          entry('0.11.2', published: '2026-12-01T10:00:00Z'),
        ];
      }

      await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: fetch,
        now: now,
      ).ensure();
      final newer = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.4',
        fetch: fetch,
        now: now.add(const Duration(minutes: 5)),
      ).ensure();

      expect(fetches, 1);
      // The same cache reused, filtered for the newer build.
      expect(newer, contains('## 0.11.4'));
      expect(newer, contains('## 0.11.3'));
    });

    test('a fresh cache that predates the build is refetched', () async {
      var fetches = 0;
      Future<List<ReleaseEntry>> fetch() async {
        fetches++;
        return [
          if (fetches > 1)
            entry('0.11.3-pre+31', published: '2026-12-14T01:49:00Z'),
          entry('0.11.3-pre+26', published: '2026-12-13T20:00:00Z'),
        ];
      }

      await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3-pre+26',
        fetch: fetch,
        now: now,
      ).ensure();
      final markdown = await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3-pre+31',
        fetch: fetch,
        now: now.add(const Duration(minutes: 5)),
      ).ensure();

      expect(fetches, 2);
      expect(markdown, contains('Installed build: 0.11.3-pre+31'));
      expect(markdown, contains('## 0.11.3-pre+31'));
      expect(markdown, contains('## 0.11.3-pre+26'));
    });

    test('a build the releases never had is not refetched every time',
        () async {
      var fetches = 0;

      Future<List<ReleaseEntry>> fetch() async {
        fetches++;
        return [entry('0.11.3', published: '2026-12-10T10:00:00Z')];
      }

      for (var i = 0; i < 3; i++) {
        await ReleaseHistoryStore(
          dataDir: data,
          installedVersion: '0.11.3-pre+99',
          fetch: fetch,
          now: now.add(Duration(minutes: i)),
        ).ensure();
      }

      expect(fetches, 1);
    });

    test('ensureChangelog is the one-line entry point', () async {
      final markdown = await ensureChangelog(
        data,
        installedVersion: '0.11.3',
        fetch: () async => [
          entry('0.11.3', published: '2026-12-10T10:00:00Z'),
        ],
        now: now,
      );

      expect(markdown, contains('## 0.11.3'));
      expect(markdownFile().readAsStringSync(), markdown);
    });

    test('a cache is JSON so a corrupt one refetches', () async {
      File('${data.path}/release-history.json').writeAsStringSync('{oops');
      var fetches = 0;

      await ReleaseHistoryStore(
        dataDir: data,
        installedVersion: '0.11.3',
        fetch: () async {
          fetches++;
          return [entry('0.11.3', published: '2026-12-10T10:00:00Z')];
        },
        now: now,
      ).ensure();

      expect(fetches, 1);
    });
  });

  test('cache and markdown both round-trip through JSON', () {
    final original = entry('0.11.3-pre+24', published: '2026-12-11T10:00:00Z');
    final restored = ReleaseEntry.fromJson(
      jsonDecode(jsonEncode(original.toJson())),
    )!;

    expect(restored.version, original.version);
    expect(restored.body, original.body);
    expect(restored.isPrerelease, isTrue);
    expect(restored.publishedAt, original.publishedAt);
  });
}