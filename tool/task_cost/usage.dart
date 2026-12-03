// Token usage ledger and cost report for Trekker tasks (TREK-78, ADR-0014).
//
// Only `dart:` imports, so the scripts run with plain `dart <file>` in any
// checkout, without `pub get`.
//
// The ledger lives outside git (default `~/.claude/spundee-cost`). It holds one
// JSON file per Claude session with cumulative token counts per model, and one
// marker file per session that was attributed to a task explicitly. It never
// holds transcript text.

import 'dart:convert';
import 'dart:io';

/// Token counts for one model.
class Usage {
  Usage({
    this.input = 0,
    this.output = 0,
    this.cacheWrite5m = 0,
    this.cacheWrite1h = 0,
    this.cacheRead = 0,
    this.messages = 0,
  });

  factory Usage.fromJson(Map<String, dynamic> json) => Usage(
    input: _int(json['input']),
    output: _int(json['output']),
    cacheWrite5m: _int(json['cacheWrite5m']),
    cacheWrite1h: _int(json['cacheWrite1h']),
    cacheRead: _int(json['cacheRead']),
    messages: _int(json['messages']),
  );

  /// Reads the `usage` object of an assistant message in a transcript.
  factory Usage.fromApi(Map<String, dynamic> usage) {
    final created = _int(usage['cache_creation_input_tokens']);
    final split = usage['cache_creation'];
    var write5m = created;
    var write1h = 0;
    if (split is Map) {
      write5m = _int(split['ephemeral_5m_input_tokens']);
      write1h = _int(split['ephemeral_1h_input_tokens']);
    }
    return Usage(
      input: _int(usage['input_tokens']),
      output: _int(usage['output_tokens']),
      cacheWrite5m: write5m,
      cacheWrite1h: write1h,
      cacheRead: _int(usage['cache_read_input_tokens']),
    );
  }

  int input;
  int output;
  int cacheWrite5m;
  int cacheWrite1h;
  int cacheRead;

  /// Number of distinct API responses counted.
  int messages;

  int get totalTokens =>
      input + output + cacheWrite5m + cacheWrite1h + cacheRead;

  void add(Usage other, {int sign = 1}) {
    input += sign * other.input;
    output += sign * other.output;
    cacheWrite5m += sign * other.cacheWrite5m;
    cacheWrite1h += sign * other.cacheWrite1h;
    cacheRead += sign * other.cacheRead;
    messages += sign * other.messages;
  }

  Map<String, int> toJson() => {
    'input': input,
    'output': output,
    'cacheWrite5m': cacheWrite5m,
    'cacheWrite1h': cacheWrite1h,
    'cacheRead': cacheRead,
    'messages': messages,
  };
}

int _int(Object? value) => value is num ? value.toInt() : 0;

/// Reading state and totals of one transcript file.
class FileState {
  FileState();

  factory FileState.fromJson(Map<String, dynamic> json) {
    final state = FileState()
      ..offset = _int(json['offset'])
      ..lastId = json['lastId'] as String?
      ..lastModel = json['lastModel'] as String?;
    final last = json['lastUsage'];
    if (last is Map<String, dynamic>) state.lastUsage = Usage.fromJson(last);
    final models = json['models'];
    if (models is Map<String, dynamic>) {
      models.forEach((model, usage) {
        if (usage is Map<String, dynamic>) {
          state.models[model] = Usage.fromJson(usage);
        }
      });
    }
    return state;
  }

  /// Bytes of the file already read (always at a line end).
  int offset = 0;

  /// The last counted message, so a message split over several lines (one per
  /// content block, all with the same usage) is counted once, also across
  /// reads that end between those lines.
  String? lastId;
  String? lastModel;
  Usage? lastUsage;

  final Map<String, Usage> models = {};

  Map<String, dynamic> toJson() => {
    'offset': offset,
    if (lastId != null) 'lastId': lastId,
    if (lastModel != null) 'lastModel': lastModel,
    if (lastUsage != null) 'lastUsage': lastUsage!.toJson(),
    'models': {for (final e in models.entries) e.key: e.value.toJson()},
  };

  /// Counts one transcript line. Returns the line's `gitBranch`, if any.
  String? addLine(String line) {
    if (line.trim().isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(line);
    } on FormatException {
      return null;
    }
    if (decoded is! Map<String, dynamic>) return null;
    final branch = decoded['gitBranch'];
    final message = decoded['message'];
    if (decoded['type'] == 'assistant' && message is Map<String, dynamic>) {
      _addMessage(message);
    }
    return branch is String && branch.isNotEmpty ? branch : null;
  }

  void _addMessage(Map<String, dynamic> message) {
    final model = message['model'];
    final usageJson = message['usage'];
    if (model is! String || model.isEmpty || model.startsWith('<')) return;
    if (usageJson is! Map<String, dynamic>) return;
    final usage = Usage.fromApi(usageJson);
    final key = usageJson['speed'] == 'fast' ? '$model:fast' : model;
    final id = message['id'];
    final total = models.putIfAbsent(key, Usage.new);
    if (id is String && id == lastId && lastUsage != null) {
      // Same message as the previous line: replace its usage, keep the count.
      models[lastModel]?.add(lastUsage!, sign: -1);
      total.add(usage);
    } else {
      total
        ..add(usage)
        ..messages += 1;
    }
    lastId = id is String ? id : null;
    lastModel = key;
    lastUsage = usage;
  }
}

/// The ledger record of one session.
class SessionRecord {
  SessionRecord(this.sessionId);

  factory SessionRecord.fromJson(Map<String, dynamic> json) {
    final record = SessionRecord(json['sessionId'] as String? ?? '')
      ..branch = json['branch'] as String?
      ..branchTask = json['branchTask'] as String?
      ..updated = json['updated'] as String?;
    final files = json['files'];
    if (files is Map<String, dynamic>) {
      files.forEach((name, state) {
        if (state is Map<String, dynamic>) {
          record.files[name] = FileState.fromJson(state);
        }
      });
    }
    return record;
  }

  final String sessionId;

  /// The last git branch seen in the main transcript.
  String? branch;

  /// The task id from the last branch that named one (`feat/trek-12-...`).
  String? branchTask;
  String? updated;

  /// Keyed by `main` or the subagent transcript path relative to the session.
  final Map<String, FileState> files = {};

  Map<String, Usage> get models {
    final totals = <String, Usage>{};
    for (final file in files.values) {
      file.models.forEach((model, usage) {
        totals.putIfAbsent(model, Usage.new).add(usage);
      });
    }
    return totals;
  }

  Map<String, dynamic> toJson() => {
    'version': 1,
    'sessionId': sessionId,
    if (branch != null) 'branch': branch,
    if (branchTask != null) 'branchTask': branchTask,
    if (updated != null) 'updated': updated,
    'files': {for (final e in files.entries) e.key: e.value.toJson()},
  };
}

final _trekInBranch = RegExp(
  r'(?:^|[/_-])trek-(\d+)(?=$|[^0-9])',
  caseSensitive: false,
);
final _taskId = RegExp(r'^TREK-\d+$');

/// The task id a branch name refers to, such as `TREK-12` for
/// `feat/trek-12-add-form`, or null.
String? taskFromBranch(String branch) {
  final match = _trekInBranch.firstMatch(branch);
  return match == null ? null : 'TREK-${int.parse(match.group(1)!)}';
}

/// Normalizes `trek-12` / `TREK-12` to `TREK-12`, or returns null.
String? normalizeTaskId(String value) {
  final upper = value.trim().toUpperCase();
  return _taskId.hasMatch(upper)
      ? 'TREK-${int.parse(upper.substring(5))}'
      : null;
}

/// Reads the new complete lines of [file] after [state.offset] and counts them.
/// Returns the branches seen, in order.
List<String> readNewLines(File file, FileState state) {
  final branches = <String>[];
  final length = file.lengthSync();
  if (length < state.offset) {
    // The file was replaced or truncated: count it again from the start.
    state
      ..offset = 0
      ..lastId = null
      ..lastModel = null
      ..lastUsage = null
      ..models.clear();
  }
  if (length == state.offset) return branches;
  final raf = file.openSync();
  try {
    raf.setPositionSync(state.offset);
    final bytes = raf.readSync(length - state.offset);
    final end = bytes.lastIndexOf(10); // '\n'
    if (end < 0) return branches; // No complete line yet.
    final text = utf8.decode(bytes.sublist(0, end + 1), allowMalformed: true);
    for (final line in const LineSplitter().convert(text)) {
      final branch = state.addLine(line);
      if (branch != null) branches.add(branch);
    }
    state.offset += end + 1;
  } finally {
    raf.closeSync();
  }
  return branches;
}

/// Brings [record] up to date with the main transcript and its subagent
/// transcripts (`<session>/subagents/*.jsonl`, searched recursively).
void updateRecord(SessionRecord record, File transcript, {DateTime? now}) {
  final main = record.files.putIfAbsent('main', FileState.new);
  if (transcript.existsSync()) {
    for (final branch in readNewLines(transcript, main)) {
      record.branch = branch;
      record.branchTask = taskFromBranch(branch) ?? record.branchTask;
    }
  }
  final base = transcript.path.endsWith('.jsonl')
      ? transcript.path.substring(0, transcript.path.length - 6)
      : transcript.path;
  final subagents = Directory('$base${Platform.pathSeparator}subagents');
  if (subagents.existsSync()) {
    final found =
        subagents
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((f) => f.path.endsWith('.jsonl'))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final file in found) {
      final name = file.path
          .substring(base.length + 1)
          .replaceAll(Platform.pathSeparator, '/');
      readNewLines(file, record.files.putIfAbsent(name, FileState.new));
    }
  }
  record.updated = (now ?? DateTime.now()).toUtc().toIso8601String();
}

/// The ledger folder with `sessions/` and `markers/`.
class Ledger {
  Ledger(this.root);

  /// `SPUNDEE_COST_DIR`, else `~/.claude/spundee-cost`
  /// (`CLAUDE_CONFIG_DIR/spundee-cost` when that is set).
  factory Ledger.fromEnvironment([Map<String, String>? env]) {
    final e = env ?? Platform.environment;
    final explicit = e['SPUNDEE_COST_DIR'];
    if (explicit != null && explicit.isNotEmpty) {
      return Ledger(Directory(explicit));
    }
    return Ledger(Directory('${claudeDir(e)}/spundee-cost'));
  }

  final Directory root;

  Directory get _sessions => Directory('${root.path}/sessions');
  Directory get _markers => Directory('${root.path}/markers');

  File _sessionFile(String id) => File('${_sessions.path}/$id.json');
  File _markerFile(String id) => File('${_markers.path}/$id');

  SessionRecord readSession(String id) {
    final file = _sessionFile(id);
    if (file.existsSync()) {
      try {
        final json = jsonDecode(file.readAsStringSync());
        if (json is Map<String, dynamic>) return SessionRecord.fromJson(json);
      } on FormatException {
        // A broken record is rebuilt from the transcript.
      }
    }
    return SessionRecord(id);
  }

  /// Overwrites the record (write to a temp file, then rename).
  void writeSession(SessionRecord record) {
    _sessions.createSync(recursive: true);
    final target = _sessionFile(record.sessionId);
    final temp = File('${target.path}.$pid.tmp');
    temp.writeAsStringSync(jsonEncode(record.toJson()), flush: true);
    temp.renameSync(target.path);
  }

  void writeMarker(String sessionId, String taskId) {
    _markers.createSync(recursive: true);
    _markerFile(sessionId).writeAsStringSync(taskId);
  }

  String? readMarker(String sessionId) {
    final file = _markerFile(sessionId);
    if (!file.existsSync()) return null;
    return normalizeTaskId(file.readAsStringSync());
  }

  List<SessionRecord> allSessions() {
    if (!_sessions.existsSync()) return [];
    final records = <SessionRecord>[];
    for (final file in _sessions.listSync().whereType<File>()) {
      if (!file.path.endsWith('.json')) continue;
      try {
        final json = jsonDecode(file.readAsStringSync());
        if (json is Map<String, dynamic>) {
          records.add(SessionRecord.fromJson(json));
        }
      } on Object {
        // Skip unreadable records.
      }
    }
    records.sort((a, b) => a.sessionId.compareTo(b.sessionId));
    return records;
  }

  /// The task a session counts for: its marker, else its branch.
  String? taskOf(SessionRecord record) =>
      readMarker(record.sessionId) ?? record.branchTask;

  List<SessionRecord> sessionsOf(String taskId) =>
      allSessions().where((r) => taskOf(r) == taskId).toList();
}

/// `CLAUDE_CONFIG_DIR`, else `~/.claude`.
String claudeDir(Map<String, String> env) {
  final config = env['CLAUDE_CONFIG_DIR'];
  if (config != null && config.isNotEmpty) return config;
  final home = env['USERPROFILE'] ?? env['HOME'] ?? '.';
  return '$home/.claude';
}

/// USD per million tokens for one model.
class Price {
  Price({
    required this.input,
    required this.output,
    required this.cacheWrite5m,
    required this.cacheWrite1h,
    required this.cacheRead,
  });

  factory Price.fromJson(Map<String, dynamic> json) => Price(
    input: (json['input'] as num).toDouble(),
    output: (json['output'] as num).toDouble(),
    cacheWrite5m: (json['cacheWrite5m'] as num).toDouble(),
    cacheWrite1h: (json['cacheWrite1h'] as num).toDouble(),
    cacheRead: (json['cacheRead'] as num).toDouble(),
  );

  final double input;
  final double output;
  final double cacheWrite5m;
  final double cacheWrite1h;
  final double cacheRead;

  double cost(Usage u) =>
      (u.input * input +
          u.output * output +
          u.cacheWrite5m * cacheWrite5m +
          u.cacheWrite1h * cacheWrite1h +
          u.cacheRead * cacheRead) /
      1e6;
}

/// Reads `pricing.json`: `{"models": {"<model id>": {input, output, ...}}}`.
Map<String, Price> parsePricing(String json) {
  final decoded = jsonDecode(json) as Map<String, dynamic>;
  final models = decoded['models'] as Map<String, dynamic>;
  return {
    for (final e in models.entries)
      e.key: Price.fromJson(e.value as Map<String, dynamic>),
  };
}

/// The cost of a set of sessions.
class CostReport {
  CostReport(this.sessions, this.models, this.pricing);

  /// Sums [records] per model.
  factory CostReport.of(
    List<SessionRecord> records,
    Map<String, Price> pricing,
  ) {
    final totals = <String, Usage>{};
    for (final record in records) {
      record.models.forEach((model, usage) {
        totals.putIfAbsent(model, Usage.new).add(usage);
      });
    }
    return CostReport(records.length, totals, pricing);
  }

  final int sessions;
  final Map<String, Usage> models;
  final Map<String, Price> pricing;

  /// Models without a price, which the total leaves out.
  List<String> get unpriced =>
      models.keys.where((m) => !pricing.containsKey(m)).toList()..sort();

  double get total {
    var sum = 0.0;
    models.forEach((model, usage) {
      final price = pricing[model];
      if (price != null) sum += price.cost(usage);
    });
    return sum;
  }

  /// One line for a Trekker comment, for example
  /// `Cost: $3.10 (2 sessions; claude-opus-5-5 $2.90, claude-sonnet-5-5 $0.20). Theoretical API price.`
  String summaryLine() {
    if (sessions == 0) {
      return r'Cost: no recorded sessions for this task.';
    }
    final names = models.keys.toList()
      ..sort((a, b) {
        final pa = pricing[a]?.cost(models[a]!) ?? -1;
        final pb = pricing[b]?.cost(models[b]!) ?? -1;
        final byCost = pb.compareTo(pa);
        return byCost != 0 ? byCost : a.compareTo(b);
      });
    final parts = [
      for (final model in names)
        pricing[model] == null
            ? '$model price unknown (${_tokens(models[model]!.totalTokens)} tokens)'
            : '$model ${money(pricing[model]!.cost(models[model]!))}',
    ];
    final label = sessions == 1 ? 'session' : 'sessions';
    final breakdown = parts.isEmpty ? '' : '; ${parts.join(', ')}';
    final partial = unpriced.isEmpty ? '' : ' Total excludes unpriced models.';
    return 'Cost: ${money(total)} ($sessions $label$breakdown). '
        'Theoretical API price.$partial';
  }
}

String money(double usd) => '\$${usd.toStringAsFixed(2)}';

String _tokens(int n) {
  if (n >= 1000000) return '${(n / 1e6).toStringAsFixed(1)}M';
  if (n >= 1000) return '${(n / 1e3).toStringAsFixed(0)}k';
  return '$n';
}
