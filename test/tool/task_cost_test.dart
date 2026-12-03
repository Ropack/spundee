import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/task_cost/usage.dart';

String _assistant(
  String id, {
  String model = 'claude-opus-5-5',
  int input = 10,
  int output = 20,
  int write5m = 0,
  int write1h = 0,
  int read = 0,
  String? speed,
  String? branch,
}) => jsonEncode({
  'type': 'assistant',
  'gitBranch': ?branch,
  'message': {
    'id': id,
    'model': model,
    'usage': {
      'input_tokens': input,
      'output_tokens': output,
      'cache_creation_input_tokens': write5m + write1h,
      'cache_read_input_tokens': read,
      'cache_creation': {
        'ephemeral_5m_input_tokens': write5m,
        'ephemeral_1h_input_tokens': write1h,
      },
      'speed': ?speed,
    },
  },
});

String _user({String? branch}) => jsonEncode({
  'type': 'user',
  'gitBranch': ?branch,
  'message': <String, Object>{},
});

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('task_cost_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  group('Usage.fromApi', () {
    test('splits cache writes by duration', () {
      final u = Usage.fromApi({
        'input_tokens': 1,
        'output_tokens': 2,
        'cache_creation_input_tokens': 30,
        'cache_read_input_tokens': 4,
        'cache_creation': {
          'ephemeral_5m_input_tokens': 10,
          'ephemeral_1h_input_tokens': 20,
        },
      });
      expect(u.toJson(), {
        'input': 1,
        'output': 2,
        'cacheWrite5m': 10,
        'cacheWrite1h': 20,
        'cacheRead': 4,
        'messages': 0,
      });
    });

    test('counts unsplit cache writes as 5 minute writes', () {
      final u = Usage.fromApi({'cache_creation_input_tokens': 7});
      expect(u.cacheWrite5m, 7);
      expect(u.cacheWrite1h, 0);
    });
  });

  group('FileState', () {
    test('counts a message split over several lines once', () {
      final state = FileState()
        ..addLine(_assistant('a'))
        ..addLine(_assistant('a'))
        ..addLine(_user())
        ..addLine(_assistant('b', output: 5));
      final opus = state.models['claude-opus-5-5']!;
      expect(opus.messages, 2);
      expect(opus.input, 20);
      expect(opus.output, 25);
    });

    test('keeps the latest usage of a repeated message', () {
      final state = FileState()
        ..addLine(_assistant('a', output: 1))
        ..addLine(_assistant('a', output: 9));
      expect(state.models['claude-opus-5-5']!.output, 9);
      expect(state.models['claude-opus-5-5']!.messages, 1);
    });

    test('ignores synthetic messages, bad JSON and other line types', () {
      final state = FileState()
        ..addLine(_assistant('s', model: '<synthetic>'))
        ..addLine('{not json')
        ..addLine('')
        ..addLine(jsonEncode({'type': 'summary'}));
      expect(state.models, isEmpty);
    });

    test('keeps fast mode apart from standard speed', () {
      final state = FileState()
        ..addLine(_assistant('a'))
        ..addLine(_assistant('b', speed: 'fast'));
      expect(
        state.models.keys,
        unorderedEquals(['claude-opus-5-5', 'claude-opus-5-5:fast']),
      );
    });

    test('returns the git branch of a line', () {
      expect(FileState().addLine(_user(branch: 'main')), 'main');
    });

    test('survives a round trip through JSON', () {
      final state = FileState()
        ..offset = 12
        ..addLine(_assistant('a', write1h: 3));
      final copy = FileState.fromJson(
        jsonDecode(jsonEncode(state.toJson())) as Map<String, dynamic>,
      );
      expect(copy.offset, 12);
      expect(copy.lastId, 'a');
      expect(copy.lastUsage!.cacheWrite1h, 3);
      expect(
        copy.models['claude-opus-5-5']!.toJson(),
        state.models['claude-opus-5-5']!.toJson(),
      );
    });
  });

  group('readNewLines', () {
    test('reads only complete new lines, and only once', () {
      final file = File('${temp.path}/s.jsonl')
        ..writeAsStringSync('${_assistant('a')}\n${_assistant('b')}');
      final state = FileState();

      readNewLines(file, state);
      expect(state.models['claude-opus-5-5']!.messages, 1);
      final firstOffset = state.offset;

      readNewLines(file, state);
      expect(state.offset, firstOffset);
      expect(state.models['claude-opus-5-5']!.messages, 1);

      file.writeAsStringSync('\n', mode: FileMode.append);
      readNewLines(file, state);
      expect(state.models['claude-opus-5-5']!.messages, 2);
      expect(state.offset, file.lengthSync());
    });

    test('counts a message once when its lines span two reads', () {
      final file = File('${temp.path}/s.jsonl')
        ..writeAsStringSync('${_assistant('a')}\n');
      final state = FileState();
      readNewLines(file, state);
      file.writeAsStringSync('${_assistant('a')}\n', mode: FileMode.append);
      readNewLines(file, state);
      expect(state.models['claude-opus-5-5']!.messages, 1);
      expect(state.models['claude-opus-5-5']!.input, 10);
    });

    test('starts over when the file got shorter', () {
      final file = File('${temp.path}/s.jsonl')
        ..writeAsStringSync('${_assistant('a')}\n${_assistant('b')}\n');
      final state = FileState();
      readNewLines(file, state);
      file.writeAsStringSync('${_assistant('c', output: 1)}\n');
      readNewLines(file, state);
      final opus = state.models['claude-opus-5-5']!;
      expect(opus.messages, 1);
      expect(opus.output, 1);
    });
  });

  group('updateRecord', () {
    test(
      'includes subagent transcripts and takes the task from the branch',
      () {
        final transcript = File('${temp.path}/abc.jsonl')
          ..writeAsStringSync(
            '${_user(branch: 'claude/some-worktree')}\n'
            '${_assistant('a', branch: 'feat/trek-12-add-form')}\n'
            '${_user(branch: 'feat/trek-12-add-form')}\n',
          );
        Directory('${temp.path}/abc/subagents').createSync(recursive: true);
        File(
          '${temp.path}/abc/subagents/agent-1.jsonl',
        ).writeAsStringSync('${_assistant('x', model: 'claude-haiku-5-5')}\n');

        final record = SessionRecord('abc');
        updateRecord(record, transcript);
        expect(record.branch, 'feat/trek-12-add-form');
        expect(record.branchTask, 'TREK-12');
        expect(
          record.files.keys,
          unorderedEquals(['main', 'subagents/agent-1.jsonl']),
        );
        expect(
          record.models.keys,
          unorderedEquals(['claude-opus-5-5', 'claude-haiku-5-5']),
        );

        // Running again changes nothing (the hook runs after every turn).
        final before = jsonEncode(
          record.models.map((k, v) => MapEntry(k, v.toJson())),
        );
        updateRecord(record, transcript);
        expect(
          jsonEncode(record.models.map((k, v) => MapEntry(k, v.toJson()))),
          before,
        );
      },
    );

    test('keeps the branch task after switching to a branch without one', () {
      final transcript = File('${temp.path}/abc.jsonl')
        ..writeAsStringSync(
          '${_user(branch: 'fix/trek-7-x')}\n${_user(branch: 'main')}\n',
        );
      final record = SessionRecord('abc');
      updateRecord(record, transcript);
      expect(record.branch, 'main');
      expect(record.branchTask, 'TREK-7');
    });
  });

  group('task ids', () {
    test('taskFromBranch', () {
      expect(taskFromBranch('feat/trek-12-add-form'), 'TREK-12');
      expect(taskFromBranch('chore/TREK-078-x'), 'TREK-78');
      expect(taskFromBranch('docs/trek-96'), 'TREK-96');
      expect(taskFromBranch('main'), isNull);
      expect(taskFromBranch('claude/nervous-easley-2090ef'), isNull);
      expect(taskFromBranch('feat/notrek-12'), isNull);
    });

    test('normalizeTaskId', () {
      expect(normalizeTaskId('trek-5'), 'TREK-5');
      expect(normalizeTaskId(' TREK-05\n'), 'TREK-5');
      expect(normalizeTaskId('TREK-'), isNull);
      expect(normalizeTaskId('12'), isNull);
    });
  });

  group('Ledger', () {
    test('finds sessions by marker first, then by branch', () {
      final ledger = Ledger(temp);
      SessionRecord task(String id, String? branchTask) =>
          SessionRecord(id)..branchTask = branchTask;
      ledger
        ..writeSession(task('author', 'TREK-1'))
        ..writeSession(task('reviewer', null))
        ..writeSession(task('orchestrator', null))
        ..writeSession(task('other', 'TREK-1'))
        ..writeMarker('reviewer', 'TREK-1')
        ..writeMarker('other', 'TREK-2');

      expect(ledger.sessionsOf('TREK-1').map((r) => r.sessionId), [
        'author',
        'reviewer',
      ]);
      expect(ledger.sessionsOf('TREK-2').map((r) => r.sessionId), ['other']);
    });

    test('overwrites a session record', () {
      final ledger = Ledger(temp);
      final record = SessionRecord('s')..branch = 'a';
      ledger.writeSession(record);
      ledger.writeSession(record..branch = 'b');
      expect(ledger.readSession('s').branch, 'b');
      expect(ledger.allSessions(), hasLength(1));
    });

    test('defaults to the Claude config folder', () {
      expect(
        Ledger.fromEnvironment({'USERPROFILE': 'C:/u'}).root.path,
        'C:/u/.claude/spundee-cost',
      );
      expect(
        Ledger.fromEnvironment({'SPUNDEE_COST_DIR': 'D:/x', 'HOME': '/h'})
            .root
            .path,
        'D:/x',
      );
    });
  });

  group('CostReport', () {
    final pricing = {
      'claude-opus-5-5': Price(
        input: 4,
        output: 20,
        cacheWrite5m: 5,
        cacheWrite1h: 8,
        cacheRead: 0.2,
      ),
    };

    SessionRecord session(String id, String model, Usage usage) {
      final record = SessionRecord(id);
      record.files['main'] = FileState()..models[model] = usage;
      return record;
    }

    test('prices every token kind', () {
      final usage = Usage(
        input: 1000000,
        output: 1000000,
        cacheWrite5m: 1000000,
        cacheWrite1h: 1000000,
        cacheRead: 1000000,
      );
      expect(pricing['claude-opus-5-5']!.cost(usage), closeTo(37.2, 1e-9));
    });

    test('sums sessions and reports unknown models without a price', () {
      final report = CostReport.of([
        session('a', 'claude-opus-5-5', Usage(output: 100000)),
        session('b', 'claude-opus-5-5', Usage(input: 250000)),
        session('c', 'claude-new-9', Usage(input: 1500)),
      ], pricing);
      expect(report.total, closeTo(3.0, 1e-9));
      expect(report.unpriced, ['claude-new-9']);
      expect(
        report.summaryLine(),
        r'Cost: $3.00 (3 sessions; claude-opus-5-5 $3.00, '
        'claude-new-9 price unknown (2k tokens)). Theoretical API price. '
        'Total excludes unpriced models.',
      );
    });

    test('says so when no session was recorded', () {
      expect(
        CostReport.of([], pricing).summaryLine(),
        'Cost: no recorded sessions for this task.',
      );
    });

    test('the pricing file parses and covers the current models', () {
      final prices = parsePricing(
        File('tool/task_cost/pricing.json').readAsStringSync(),
      );
      expect(
        prices.keys,
        containsAll([
          'claude-fable-5-2',
          'claude-opus-5-5',
          'claude-sonnet-5-5',
          'claude-haiku-5-5',
        ]),
      );
    });
  });
}
