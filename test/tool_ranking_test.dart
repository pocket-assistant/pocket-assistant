import 'package:flutter_test/flutter_test.dart';
import 'package:pocketassistant/connectors/agent_mcp.dart';

void main() {
  group('tool ranking', () {
    test('reads beat writes beat the unknown, and destructive comes last', () {
      final ranked = rankTools([
        'delete_repo',
        'create_issue',
        'list_issues',
        'some_other_thing',
        'search_code',
      ]);

      expect(ranked.take(3), containsAll(['list_issues', 'search_code']));
      expect(ranked.indexOf('create_issue'), lessThan(ranked.indexOf('some_other_thing')));
      expect(ranked.last, 'delete_repo');
    });

    test('the alphabetical twenty-five were the wrong twenty-five', () {
      // actions_delete_* and actions_* sort before issues_list_*, which is how a
      // GitHub integration ended up offering deletes and nothing to read.
      final tools = [
        'actions_delete_artifact',
        'actions_list_artifacts',
        'issues_list',
        'repos_delete',
        'repos_get',
      ];
      final ranked = rankTools(tools, limit: 3);
      expect(ranked, ['actions_list_artifacts', 'issues_list', 'repos_get']);
    });

    test('whole words decide the score, not accidental substrings', () {
      final ranked = rankTools([
        'reset_database',
        'settings_update',
        'list_issues',
        'thread_list',
      ]);

      expect(ranked.last, 'reset_database');
      expect(ranked.first, 'list_issues');
      expect(ranked.indexOf('thread_list'), lessThan(ranked.indexOf('settings_update')));
    });

    test('the cap is respected and order is stable for equal scores', () {
      final many = List.generate(40, (i) => 'list_thing_$i');
      final ranked = rankTools(many, limit: 25);
      expect(ranked, hasLength(25));
      expect(ranked.first, 'list_thing_0');
    });
  });
}
