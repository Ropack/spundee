/// The `ledger` command line: argument parsing, input validation and JSON
/// output. Backend specifics are behind [LedgerBackend] and [LedgerAdapter].
/// The command contract is documented in the package README.
library;

import 'dart:convert';
import 'dart:math';

import 'package:args/args.dart';

import 'batch_journal.dart';
import 'ledger.dart';
import 'local_time.dart';
import 'money.dart';

/// Login, logout and opening an adapter for one backend.
abstract interface class LedgerBackend {
  /// Signs in and stores the refresh token. Returns the account.
  Future<LedgerAccount> login(String email, String password);

  /// Forgets the stored login.
  Future<void> logout();

  /// An adapter using the stored login.
  Future<LedgerAdapter> open();

  /// Where the login is stored, for messages.
  String get tokenLocation;
}

/// Terminal and environment access, injectable for tests.
class CliIo {
  const CliIo({
    required this.environment,
    required this.readFile,
    required this.readStdin,
    required this.prompt,
    required this.promptSecret,
  });

  final Map<String, String> environment;
  final Future<String> Function(String path) readFile;
  final Future<String> Function() readStdin;

  /// Asks a question on the terminal (not on stdout), `null` if there is no
  /// interactive terminal.
  final String? Function(String question) prompt;

  /// Like [prompt] but without echo.
  final String? Function(String question) promptSecret;
}

const _defaultTime = (12, 0);

/// Runs one CLI invocation. Writes exactly one JSON document to [out] and
/// returns the exit code: 0 success, 1 error, 2 usage error.
class LedgerCli {
  LedgerCli({
    required this.backend,
    required this.journal,
    required this.io,
    required this.out,
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  final LedgerBackend backend;
  final BatchJournal journal;
  final CliIo io;
  final void Function(String line) out;
  final DateTime Function() _clock;
  final Random _random;

  bool _pretty = false;

  Future<int> run(List<String> arguments) async {
    final args = [...arguments];
    _pretty = args.remove('--pretty');
    if (args.isEmpty || args.first == 'help' || args.first == '--help') {
      _emit({'ok': true, 'usage': usage});
      return 0;
    }
    final command = args.removeAt(0);
    try {
      final result = switch (command) {
        'login' => _login(args),
        'logout' => _logout(args),
        'whoami' => _whoami(args),
        'wallets' => _wallets(args),
        'categories' => _categories(args),
        'list' => _list(args),
        'create' => _create(args),
        'delete' => _delete(args),
        'undo-batch' => _undoBatch(args),
        'batches' => _batches(args),
        _ => throw _UsageException('Unknown command "$command".'),
      };
      _emit({'ok': true, ...await result});
      return 0;
    } on _UsageException catch (e) {
      _emit({
        'ok': false,
        'error': {'code': 'usage', 'message': e.message, 'usage': usage},
      });
      return 2;
    } on ArgParserException catch (e) {
      _emit({
        'ok': false,
        'error': {'code': 'usage', 'message': e.message, 'usage': usage},
      });
      return 2;
    } on LedgerException catch (e) {
      _emit({'ok': false, 'error': e.toJson()});
      return 1;
    }
  }

  // ---------------------------------------------------------------- commands

  Future<Map<String, Object?>> _login(List<String> args) async {
    final r = (ArgParser()..addOption('email')).parse(args);
    _noRest(r);
    final email =
        r.option('email') ??
        _env('SPENDEE_TEST_EMAIL') ??
        io.prompt('Spendee email: ');
    final password =
        _env('SPENDEE_TEST_PASSWORD') ?? io.promptSecret('Spendee password: ');
    if (email == null ||
        email.isEmpty ||
        password == null ||
        password.isEmpty) {
      throw LedgerException(
        'login_needs_terminal',
        'Login needs an interactive terminal (or SPENDEE_TEST_EMAIL and '
            'SPENDEE_TEST_PASSWORD). The owner runs `ledger login` themselves.',
      );
    }
    final account = await backend.login(email, password);
    return {'account': account.toJson(), 'tokenStore': backend.tokenLocation};
  }

  Future<Map<String, Object?>> _logout(List<String> args) async {
    _noRest(ArgParser().parse(args));
    await backend.logout();
    return {'loggedOut': true};
  }

  Future<Map<String, Object?>> _whoami(List<String> args) async {
    _noRest(ArgParser().parse(args));
    final ledger = await backend.open();
    return {'account': (await ledger.account()).toJson()};
  }

  Future<Map<String, Object?>> _wallets(List<String> args) async {
    _noRest(ArgParser().parse(args));
    final ledger = await backend.open();
    return {
      'wallets': [for (final w in await ledger.wallets()) w.toJson()],
    };
  }

  Future<Map<String, Object?>> _categories(List<String> args) async {
    final r = (ArgParser()..addFlag('all', negatable: false)).parse(args);
    _noRest(r);
    final ledger = await backend.open();
    final all = await ledger.categories();
    final shown = r.flag('all') ? all : all.where((c) => c.isActive);
    return {
      'categories': [for (final c in shown) c.toJson()],
    };
  }

  Future<Map<String, Object?>> _list(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('from')
              ..addOption('to')
              ..addOption('wallet')
              ..addOption('batch'))
            .parse(args);
    _noRest(r);
    final ledger = await backend.open();
    final view = await _View.load(ledger);
    final batch = r.option('batch');
    if (batch != null) {
      if (r.option('from') != null || r.option('to') != null) {
        throw _UsageException('Use either --batch or --from/--to.');
      }
      final record = await _record(batch, ledger);
      final txs = await ledger.find(record.refs);
      final found = {for (final t in txs) t.id};
      return {
        'batch': batch,
        'count': txs.length,
        'transactions': [for (final t in txs) view.transaction(t)],
        'missing': [
          for (final ref in record.refs)
            if (!found.contains(ref.id)) ref.toJson(),
        ],
      };
    }
    final fromText = r.option('from');
    final toText = r.option('to');
    if (fromText == null || toText == null) {
      throw _UsageException('list needs --from and --to (YYYY-MM-DD).');
    }
    final from = LocalDate.parse(fromText, field: '--from');
    final to = LocalDate.parse(toText, field: '--to');
    if (from.isAfter(to)) {
      throw LedgerException('invalid_range', '--from is after --to.');
    }
    final walletRef = r.option('wallet');
    final wallet = walletRef == null ? null : view.wallet(walletRef);
    final txs = await ledger.transactions(
      from: from.startUtc(),
      to: to.addDays(1).startUtc(),
      walletId: wallet?.id,
    );
    return {
      'from': '$from',
      'to': '$to',
      if (wallet != null) 'wallet': wallet.id,
      'count': txs.length,
      'transactions': [for (final t in txs) view.transaction(t)],
    };
  }

  Future<Map<String, Object?>> _create(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('file')
              ..addOption('wallet')
              ..addOption('batch')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    _noRest(r);
    final file = r.option('file');
    if (file == null) {
      throw _UsageException(
        'create needs --file <path> (or --file - for stdin).',
      );
    }
    final text = file == '-' ? await io.readStdin() : await io.readFile(file);
    final Object? input;
    try {
      input = jsonDecode(text);
    } on FormatException catch (e) {
      throw LedgerException(
        'invalid_json',
        'Input is not valid JSON: ${e.message}',
      );
    }
    final ledger = await backend.open();
    final view = await _View.load(ledger);
    final batch = r.option('batch') ?? _newBatchId();
    if (!RegExp(r'^[A-Za-z0-9_.-]{1,64}$').hasMatch(batch)) {
      throw LedgerException(
        'invalid_batch',
        'Batch id may contain only letters, digits and _.- (max 64).',
      );
    }
    if (await journal.exists(batch)) {
      throw LedgerException(
        'batch_exists',
        'Batch "$batch" already exists; use a new batch id.',
      );
    }
    final items = _parseCreateInput(
      input,
      view,
      defaultWallet: r.option('wallet'),
    );
    final dryRun = r.flag('dry-run');
    final List<LedgerTransaction> result;
    if (dryRun) {
      result = [
        for (final t in items)
          LedgerTransaction(
            id: '',
            walletId: t.walletId,
            type: 'regular',
            categoryId: t.categoryId,
            amount: formatMinor(t.amountMinor),
            madeAt: t.madeAt,
            timezoneOffsetSeconds: t.timezoneOffsetSeconds,
            note: t.note,
          ),
      ];
    } else {
      result = await ledger.create(items);
    }
    final rendered = [
      for (final t in result) view.transaction(t, includeId: !dryRun),
    ];
    String? journalError;
    if (!dryRun) {
      try {
        await journal.save(
          BatchRecord(
            batch: batch,
            createdAt: _clock().toUtc(),
            userId: (await ledger.account()).userId,
            transactions: rendered,
          ),
        );
      } on Exception catch (e) {
        // The transactions are written; report the ids so nothing is lost.
        journalError = 'Created, but the batch journal was not saved: $e';
      }
    }
    return {
      'dryRun': dryRun,
      'batch': batch,
      'count': result.length,
      'transactions': rendered,
      'warning': ?journalError,
    };
  }

  Future<Map<String, Object?>> _delete(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('wallet')
              ..addMultiOption('id')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    _noRest(r);
    final walletRef = r.option('wallet');
    final ids = r.multiOption('id');
    if (walletRef == null || ids.isEmpty) {
      throw _UsageException(
        'delete needs --wallet <id|name> and --id <id> (repeatable).',
      );
    }
    final ledger = await backend.open();
    final view = await _View.load(ledger);
    final wallet = view.wallet(walletRef);
    final refs = [
      for (final id in ids) TransactionRef(walletId: wallet.id, id: id),
    ];
    final existing = {for (final t in await ledger.find(refs)) t.id};
    final missing = [
      for (final id in ids)
        if (!existing.contains(id)) id,
    ];
    if (missing.isNotEmpty) {
      throw LedgerException(
        'not_found',
        'No transaction with these ids in wallet "${wallet.name}"; nothing '
            'was deleted.',
        details: missing,
      );
    }
    final dryRun = r.flag('dry-run');
    if (!dryRun) await ledger.delete(refs);
    return {
      'dryRun': dryRun,
      'count': refs.length,
      'deleted': [for (final ref in refs) ref.toJson()],
    };
  }

  Future<Map<String, Object?>> _undoBatch(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('batch')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    final batch =
        r.option('batch') ?? (r.rest.length == 1 ? r.rest.single : null);
    if (batch == null || (r.option('batch') != null && r.rest.isNotEmpty)) {
      throw _UsageException('undo-batch needs --batch <id>.');
    }
    final ledger = await backend.open();
    final view = await _View.load(ledger);
    final record = await _record(batch, ledger);
    final txs = await ledger.find(record.refs);
    final found = {for (final t in txs) t.id};
    final dryRun = r.flag('dry-run');
    if (!dryRun) {
      if (txs.isNotEmpty) await ledger.delete([for (final t in txs) t.ref]);
      await journal.save(record..undoneAt = _clock().toUtc());
    }
    return {
      'dryRun': dryRun,
      'batch': batch,
      'count': txs.length,
      'deleted': [for (final t in txs) view.transaction(t)],
      'alreadyGone': [
        for (final ref in record.refs)
          if (!found.contains(ref.id)) ref.toJson(),
      ],
    };
  }

  Future<Map<String, Object?>> _batches(List<String> args) async {
    final r = (ArgParser()..addOption('limit', defaultsTo: '20')).parse(args);
    _noRest(r);
    final limit = int.tryParse(r.option('limit')!);
    if (limit == null || limit < 1) {
      throw _UsageException('--limit must be a positive number.');
    }
    final records = await journal.list();
    return {
      'journal': journal.location,
      'batches': [
        for (final b in records.take(limit))
          {
            'batch': b.batch,
            'createdAt': b.createdAt.toIso8601String(),
            'count': b.transactions.length,
            'undoneAt': ?b.undoneAt?.toIso8601String(),
            'transactions': b.transactions,
          },
      ],
    };
  }

  /// The journal record of [batch], checked against the signed-in account.
  Future<BatchRecord> _record(String batch, LedgerAdapter ledger) async {
    final record = await journal.load(batch);
    if (record == null) {
      throw LedgerException(
        'unknown_batch',
        'Batch "$batch" is not in the journal (${journal.location}).',
      );
    }
    final account = await ledger.account();
    if (record.userId != account.userId) {
      throw LedgerException(
        'wrong_account',
        'Batch "$batch" was created in another account.',
      );
    }
    return record;
  }

  // ----------------------------------------------------------------- helpers

  List<NewTransaction> _parseCreateInput(
    Object? input,
    _View view, {
    String? defaultWallet,
  }) {
    Object? walletRef = defaultWallet;
    final List<Object?> list;
    if (input is List) {
      list = input;
    } else if (input is Map && input.containsKey('transactions')) {
      _onlyKeys(input, const {'wallet', 'transactions'}, 'input');
      walletRef = input['wallet'] ?? walletRef;
      final txs = input['transactions'];
      if (txs is! List) {
        throw LedgerException(
          'invalid_input',
          '"transactions" must be an array.',
        );
      }
      list = txs;
    } else if (input is Map) {
      list = [input];
    } else {
      throw LedgerException(
        'invalid_input',
        'Input must be a transaction object, an array of them, or '
            '{"wallet": ..., "transactions": [...]}.',
      );
    }
    if (list.isEmpty) {
      throw LedgerException('invalid_input', 'No transactions in the input.');
    }
    final result = <NewTransaction>[];
    final errors = <Map<String, Object?>>[];
    for (var i = 0; i < list.length; i++) {
      try {
        result.add(_parseOne(list[i], view, walletRef));
      } on LedgerException catch (e) {
        errors.add({'index': i, ...e.toJson()});
      }
    }
    if (errors.isNotEmpty) {
      throw LedgerException(
        'invalid_input',
        '${errors.length} of ${list.length} transactions are invalid; nothing '
            'was written.',
        details: errors,
      );
    }
    return result;
  }

  NewTransaction _parseOne(Object? item, _View view, Object? defaultWallet) {
    if (item is! Map) {
      throw LedgerException('invalid_input', 'Transaction must be an object.');
    }
    _onlyKeys(item, const {
      'wallet',
      'category',
      'amount',
      'date',
      'time',
      'note',
    }, 'transaction');
    final walletRef = item['wallet'] ?? defaultWallet;
    if (walletRef is! String) {
      throw LedgerException(
        'missing_field',
        'No wallet given (per transaction, in the input or with --wallet).',
      );
    }
    final wallet = view.wallet(walletRef);
    if (!wallet.writable) {
      throw LedgerException(
        'wallet_read_only',
        'Wallet "${wallet.name}" does not accept new transactions.',
      );
    }
    final categoryRef = item['category'];
    if (categoryRef is! String) {
      throw LedgerException(
        'missing_field',
        '"category" (id or name) is required.',
      );
    }
    final category = view.category(categoryRef);
    if (!item.containsKey('amount')) {
      throw LedgerException('missing_field', '"amount" is required.');
    }
    final magnitude = parseAmountMinor(item['amount']);
    if (magnitude <= 0) {
      throw LedgerException(
        'invalid_amount',
        '"amount" must be positive; the sign comes from the category type.',
      );
    }
    final dateText = item['date'];
    if (dateText is! String) {
      throw LedgerException(
        'missing_field',
        '"date" (YYYY-MM-DD) is required.',
      );
    }
    final date = LocalDate.parse(dateText);
    final timeText = item['time'];
    if (timeText != null && timeText is! String) {
      throw LedgerException('invalid_time', '"time" must be a string HH:mm.');
    }
    final (hour, minute) = timeText == null
        ? _defaultTime
        : parseLocalTime(timeText as String);
    final madeAt = pragueToUtc(date.year, date.month, date.day, hour, minute);
    final note = item['note'];
    if (note != null && note is! String) {
      throw LedgerException('invalid_input', '"note" must be a string.');
    }
    return NewTransaction(
      walletId: wallet.id,
      categoryId: category.id,
      amountMinor: category.isExpense ? -magnitude : magnitude,
      madeAt: madeAt,
      timezoneOffsetSeconds: pragueOffsetSeconds(madeAt),
      note: (note as String?)?.trim(),
    );
  }

  String _newBatchId() {
    final now = _clock().toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    final suffix = _random.nextInt(0x10000).toRadixString(16).padLeft(4, '0');
    return 'b${now.year}${two(now.month)}${two(now.day)}-'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}-$suffix';
  }

  String? _env(String name) {
    final v = io.environment[name];
    return v == null || v.isEmpty ? null : v;
  }

  void _emit(Map<String, Object?> data) {
    final text = _pretty
        ? const JsonEncoder.withIndent('  ').convert(data)
        : jsonEncode(data);
    out(asciiJson(text));
  }

  static void _noRest(ArgResults r) {
    if (r.rest.isNotEmpty) {
      throw _UsageException('Unexpected arguments: ${r.rest.join(' ')}');
    }
  }

  static void _onlyKeys(
    Map<Object?, Object?> map,
    Set<String> allowed,
    String what,
  ) {
    final unknown = map.keys.where((k) => !allowed.contains(k)).toList();
    if (unknown.isNotEmpty) {
      throw LedgerException(
        'unknown_field',
        'Unknown field(s) in $what: ${unknown.join(', ')}. Allowed: '
            '${allowed.join(', ')}.',
      );
    }
  }
}

/// Escapes every non-ASCII character as `\uXXXX`, so the output survives any
/// console code page. Valid because non-ASCII can only occur inside JSON
/// strings.
String asciiJson(String json) {
  final b = StringBuffer();
  for (final unit in json.codeUnits) {
    if (unit < 0x80) {
      b.writeCharCode(unit);
    } else {
      b.write('\\u${unit.toRadixString(16).padLeft(4, '0')}');
    }
  }
  return b.toString();
}

/// Wallet and category lookups for resolving input and rendering output.
class _View {
  _View(this.wallets, this.categories);

  static Future<_View> load(LedgerAdapter ledger) async =>
      _View(await ledger.wallets(), await ledger.categories());

  final List<LedgerWallet> wallets;
  final List<LedgerCategory> categories;

  LedgerWallet wallet(String ref) => _resolve(
    ref,
    wallets,
    id: (w) => w.id,
    name: (w) => w.name,
    what: 'wallet',
  );

  LedgerCategory category(String ref) => _resolve(
    ref,
    categories.where((c) => c.isActive).toList(),
    id: (c) => c.id,
    name: (c) => c.name,
    what: 'category',
  );

  Map<String, Object?> transaction(
    LedgerTransaction t, {
    bool includeId = true,
  }) {
    final wallet = wallets.where((w) => w.id == t.walletId).firstOrNull;
    final category = categories.where((c) => c.id == t.categoryId).firstOrNull;
    final (date, time) = formatLocal(t.madeAt, t.timezoneOffsetSeconds);
    return {
      if (includeId) 'id': t.id,
      'wallet': t.walletId,
      if (wallet != null) 'walletName': wallet.name,
      'type': t.type,
      if (t.categoryId != null) 'category': t.categoryId,
      if (category != null) 'categoryName': category.name,
      'amount': t.amount,
      'currency': wallet?.currency,
      'date': date,
      'time': time,
      'madeAt': t.madeAt.toUtc().toIso8601String(),
      if (t.note != null && t.note!.isNotEmpty) 'note': t.note,
    };
  }

  static T _resolve<T>(
    String ref,
    List<T> items, {
    required String Function(T) id,
    required String Function(T) name,
    required String what,
  }) {
    final byId = items.where((i) => id(i) == ref).toList();
    if (byId.length == 1) return byId.single;
    final key = ref.trim().toLowerCase();
    final byName = items
        .where((i) => name(i).trim().toLowerCase() == key)
        .toList();
    if (byName.length == 1) return byName.single;
    if (byName.length > 1) {
      throw LedgerException(
        'ambiguous_$what',
        'More than one $what is named "$ref"; use the id.',
        details: [for (final i in byName) id(i)],
      );
    }
    throw LedgerException('unknown_$what', 'No $what with id or name "$ref".');
  }
}

class _UsageException implements Exception {
  _UsageException(this.message);
  final String message;
}

/// Short usage text, also returned by `ledger help`.
const usage = '''
ledger <command> [options] [--pretty]
  login [--email E]                 owner only: sign in, store refresh token
  logout                            forget the stored login
  whoami                            show the signed-in account
  wallets                           list wallets
  categories [--all]                list active (or all) categories
  list --from D --to D [--wallet W] transactions in a date range (inclusive)
  list --batch B                    current state of one created batch
  batches [--limit N]               recently created batches (local journal)
  create --file F|- [--wallet W] [--batch B] [--dry-run]
                                    create transactions from JSON
  delete --wallet W --id T [--id T2 ...] [--dry-run]
  undo-batch --batch B [--dry-run]  delete the transactions of a batch
Dates are YYYY-MM-DD in Europe/Prague. W is a wallet id or name.''';
