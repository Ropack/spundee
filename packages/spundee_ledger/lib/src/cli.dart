/// The `ledger` command line: argument parsing, input validation and JSON
/// output. Backend specifics are behind [LedgerBackend] and [LedgerAdapter].
/// The command contract is documented in the package README.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:args/args.dart';
import 'package:http/http.dart' as http;
import 'package:spundee_records/spundee_records.dart';

import 'backup.dart';
import 'batch_journal.dart';
import 'confirmed_account.dart';
import 'ledger.dart';
import 'local_time.dart';
import 'money.dart';

part 'entry_records.dart';
part 'record_commands.dart';
part 'source_commands.dart';

/// Login, logout and opening an adapter for one backend.
abstract interface class LedgerBackend {
  /// Signs in and stores the refresh token. Returns the account.
  Future<LedgerAccount> login(String email, String password);

  /// Signs in with a refresh token the owner copied from a signed-in web
  /// session (Google accounts) and stores it. Returns the account.
  Future<LedgerAccount> loginWithRefreshToken(String refreshToken);

  /// Whether a login is stored (a new login replaces it).
  Future<bool> hasStoredLogin();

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
    required this.confirmedAccount,
    required this.io,
    required this.out,
    required this.openRecords,
    required this.recordsLocation,
    required this.attachments,
    this.backup,
    DateTime Function()? clock,
    Random? random,
  }) : _clock = clock ?? DateTime.now,
       _random = random ?? Random.secure();

  final LedgerBackend backend;
  final BatchJournal journal;

  /// The account the owner confirmed for `create` (ADR-0026).
  final ConfirmedAccountStore confirmedAccount;
  final CliIo io;
  final void Function(String line) out;

  /// Opens the entry record store (ADR-0011). Called by the `record` and
  /// `source` commands and by the commands that write Spendee (`create`,
  /// `delete`, `undo-batch`, and `list --batch` when it confirms a batch),
  /// so read-only Spendee commands never touch SQLite. The caller owns the
  /// returned store and closes it; it may be called more than once and
  /// must return the same store.
  final RecordStore Function() openRecords;

  /// Where the record store lives, for output and messages.
  final String recordsLocation;

  /// The attachment folder of the record store (receipt photos).
  final AttachmentFiles attachments;

  /// Backup and restore of the local state; `null` where there are no files
  /// to back up (tests).
  final LedgerBackup? backup;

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
        'confirm-account' => _confirmAccount(args),
        'wallets' => _wallets(args),
        'categories' => _categories(args),
        'labels' => _labels(args),
        'list' => _list(args),
        'create' => _create(args),
        'delete' => _delete(args),
        'undo-batch' => _undoBatch(args),
        'batches' => _batches(args),
        'backup' => _backup(args),
        'record' => _RecordCommands(
          openRecords(),
          recordsLocation,
          attachments,
          () => _clock().toUtc(),
          journal,
        ).run(args),
        'source' => _SourceCommands(
          openRecords(),
          recordsLocation,
          () => _clock().toUtc(),
          newRecordId,
        ).run(args),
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
    } on RecordStoreException catch (e) {
      _emit({
        'ok': false,
        'error': {'code': _recordErrorCode(e.code), 'message': e.message},
      });
      return 1;
    } on Object catch (e) {
      // Contract: always exactly one JSON line, never a bare stack trace.
      final network = e is http.ClientException || e is TimeoutException;
      _emit({
        'ok': false,
        'error': {
          'code': network ? 'network_error' : 'internal',
          'message': network
              ? 'Could not reach the ledger backend: $e'
              : 'Unexpected error: $e',
        },
      });
      return 1;
    }
  }

  // ---------------------------------------------------------------- commands

  Future<Map<String, Object?>> _backup(List<String> args) async {
    final backup = this.backup;
    if (backup == null) {
      throw _UsageException('Backup is not available here.');
    }
    final action = args.isEmpty ? null : args.removeAt(0);
    switch (action) {
      case 'run':
        final r = (ArgParser()..addOption('to')).parse(args);
        _noRest(r);
        final to = r.option('to');
        if (to == null || to.trim().isEmpty) {
          throw _UsageException('backup run needs --to <folder>.');
        }
        return backup.run(to);
      case 'restore':
        final r =
            (ArgParser()
                  ..addOption('from')
                  ..addOption('into')
                  ..addFlag('dry-run', negatable: false))
                .parse(args);
        _noRest(r);
        final from = r.option('from');
        final into = r.option('into');
        if (from == null ||
            from.trim().isEmpty ||
            into == null ||
            into.trim().isEmpty) {
          throw _UsageException(
            'backup restore needs --from <backup folder> and --into <folder>.',
          );
        }
        return backup.restore(
          from: from,
          into: into,
          dryRun: r.flag('dry-run'),
        );
      default:
        throw _UsageException('Use "backup run" or "backup restore".');
    }
  }

  Future<Map<String, Object?>> _login(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('email')
              ..addFlag('google', negatable: false))
            .parse(args);
    _noRest(r);
    if (r.flag('google')) {
      if (r.option('email') != null) {
        throw _UsageException('Use either --google or --email.');
      }
      return _loginGoogle();
    }
    // The test credentials from the environment are used only as a pair and
    // only when no other account is named with --email.
    final envEmail = _env('SPENDEE_TEST_EMAIL');
    final envPassword = _env('SPENDEE_TEST_PASSWORD');
    final useEnv =
        r.option('email') == null && envEmail != null && envPassword != null;
    final email = useEnv
        ? envEmail
        : r.option('email') ?? io.prompt('Spendee email: ');
    final password = useEnv
        ? envPassword
        : io.promptSecret('Spendee password: ');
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
    final replaced = await backend.hasStoredLogin();
    final account = await backend.login(email, password);
    return _loggedIn(account, replaced);
  }

  /// Google accounts: the owner signs in to the Spendee web app with Google
  /// and pastes the Firebase refresh token of that session (ADR-0010). There
  /// is no environment-variable fallback: the token is pasted at a prompt.
  Future<Map<String, Object?>> _loginGoogle() async {
    final token = io.promptSecret(googleLoginHelp);
    if (token == null || token.trim().isEmpty) {
      throw LedgerException(
        'login_needs_terminal',
        'Google login needs an interactive terminal. The owner runs '
            '`ledger login --google` themselves.',
      );
    }
    final replaced = await backend.hasStoredLogin();
    final account = await backend.loginWithRefreshToken(token);
    return _loggedIn(account, replaced);
  }

  Map<String, Object?> _loggedIn(LedgerAccount account, bool replaced) => {
    'account': account.toJson(),
    'tokenStore': backend.tokenLocation,
    // Only one login is stored: a login replaces the previous account's.
    'replacedPreviousLogin': replaced,
  };

  Future<Map<String, Object?>> _logout(List<String> args) async {
    _noRest(ArgParser().parse(args));
    await backend.logout();
    return {'loggedOut': true};
  }

  Future<Map<String, Object?>> _whoami(List<String> args) async {
    _noRest(ArgParser().parse(args));
    final account = await (await backend.open()).account();
    final confirmed = await confirmedAccount.read();
    return {
      'account': account.toJson(),
      'tokenStore': backend.tokenLocation,
      // Null when `create` would refuse to write to this account.
      'confirmation': confirmed != null && confirmed.covers(account)
          ? {
              'mode': confirmed.mode,
              'confirmedAt': confirmed.confirmedAt.toUtc().toIso8601String(),
            }
          : null,
    };
  }

  /// Remembers the signed-in account as confirmed by the owner, so `create`
  /// may write to it (ADR-0026). The caller names the account it showed to
  /// the owner; a login switched in the meantime is refused.
  Future<Map<String, Object?>> _confirmAccount(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('user-id')
              ..addOption('mode', allowed: ['test', 'real']))
            .parse(args);
    _noRest(r);
    final userId = r.option('user-id');
    final mode = r.option('mode');
    if (userId == null || mode == null) {
      throw _UsageException(
        'confirm-account needs --user-id <id> and --mode test|real.',
      );
    }
    final account = await (await backend.open()).account();
    if (account.userId != userId) {
      throw LedgerException(
        'wrong_account',
        'The signed-in account is not "$userId"; nothing was confirmed.',
      );
    }
    final confirmed = ConfirmedAccount(
      userId: account.userId,
      email: account.email,
      mode: mode,
      confirmedAt: _clock().toUtc(),
    );
    await confirmedAccount.write(confirmed);
    return {'confirmed': confirmed.toJson()};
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

  Future<Map<String, Object?>> _labels(List<String> args) async {
    _noRest(ArgParser().parse(args));
    final ledger = await backend.open();
    final labels = await ledger.labels()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return {
      'labels': [for (final l in labels) l.toJson()],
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
      final warnings = <Map<String, Object?>>[];
      if (record.status == BatchStatus.pending &&
          record.undoneAt == null &&
          txs.length == record.refs.length) {
        // A write with an unknown outcome did reach Spendee.
        record.status = BatchStatus.committed;
        await journal.save(record);
        await _updateBatchRecords(
          openRecords,
          batch,
          warnings,
          from: const {EntryStatus.pending},
          to: EntryStatus.committed,
        );
      }
      return {
        'batch': batch,
        'status': record.status.name,
        if (record.undoneAt != null)
          'undoneAt': record.undoneAt!.toIso8601String(),
        'count': txs.length,
        'transactions': [for (final t in txs) view.transaction(t)],
        'missing': [
          for (final ref in record.refs)
            if (!found.contains(ref.id)) ref.toJson(),
        ],
        if (warnings.isNotEmpty) 'warnings': warnings,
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
              ..addMultiOption('new-label')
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
    final batch = validateBatchId(r.option('batch') ?? _newBatchId());
    final previous = await journal.load(batch);
    if (previous != null && previous.status != BatchStatus.failed) {
      throw LedgerException(
        'batch_exists',
        'Batch "$batch" already exists; use a new batch id.',
      );
    }
    final dryRun = r.flag('dry-run');
    final newLabelNames = r.multiOption('new-label');
    final labels = _Labels(
      newLabelNames.isNotEmpty || _mentionsLabels(input)
          ? await ledger.labels()
          : const [],
      newLabelNames,
      ledger.newId,
    );
    final parsed = _parseCreateInput(
      input,
      view,
      labels,
      ledger.newId,
      defaultWallet: r.option('wallet'),
    );
    final items = [for (final item in parsed) ...item.legs];
    final newLabels = labels.created;
    await ledger.check(items, newLabels: newLabels);
    // Every created transaction gets an entry record (ADR-0011, ADR-0019);
    // the record data is checked in the dry run too.
    final store = openRecords();
    final account = await ledger.account();
    final userId = account.userId;
    final now = _clock().toUtc();
    EntryRecord draft(_Item item, _RecordInput? recordInput) => _entryRecord(
      item,
      recordInput,
      view,
      id: newRecordId(),
      batch: batch,
      userId: userId,
      now: now,
    );
    final recordInputs = await _resolveRecords(
      parsed,
      view,
      store,
      attachments,
      draft,
    );
    final rendered = <Map<String, Object?>>[];
    for (final item in parsed) {
      final t = item.main;
      final line = item.isTransfer
          // One entry per transfer, rendered from its source leg.
          ? view.transfer(t, item.target, includeId: !dryRun)
          : {
              ...view.transaction(
                LedgerTransaction(
                  id: t.id,
                  walletId: t.walletId,
                  type: 'regular',
                  categoryId: t.categoryId,
                  amount: formatMinor(t.amountMinor),
                  madeAt: t.madeAt,
                  timezoneOffsetSeconds: t.timezoneOffsetSeconds,
                  note: t.note,
                ),
                includeId: !dryRun,
              ),
              if (t.labelIds.isNotEmpty)
                'labels': [for (final id in t.labelIds) labels.nameOf(id)],
            };
      rendered.add(line);
    }
    final renderedNewLabels = [for (final l in newLabels) l.name];
    final warnings = <Map<String, Object?>>[];
    if (!dryRun) {
      final confirmed = await confirmedAccount.read();
      if (confirmed == null || !confirmed.covers(account)) {
        throw LedgerException(
          'account_not_confirmed',
          'The owner has not confirmed writing to this account; nothing was '
              'written. Show the preview, and after their yes run '
              '`confirm-account`.',
          details: account.toJson(),
        );
      }
      // Journal first (pending), so a write with an unknown outcome can
      // still be checked and undone; ids are generated on the client. The
      // journal keeps the transactions without the record data (ADR-0019).
      final record = BatchRecord(
        batch: batch,
        createdAt: now,
        userId: userId,
        transactions: [
          for (final line in rendered) {...line},
        ],
        newLabels: renderedNewLabels,
      );
      await journal.save(record);
      await _writePendingRecords(
        store,
        attachments,
        [
          for (final item in parsed)
            (draft(item, recordInputs[item.index]), recordInputs[item.index]),
        ],
        journal: journal,
        batch: record,
        clock: () => _clock().toUtc(),
      );
      try {
        await ledger.create(items, newLabels: newLabels);
      } on LedgerException catch (e) {
        if (e.code == 'write_unknown') {
          throw LedgerException(
            'write_unknown',
            '${e.message} Run `list --batch $batch`: it shows which '
                'transactions exist. Do not create them again; use '
                '`undo-batch --batch $batch` to remove a partial result.',
            details: {'batch': batch},
          );
        }
        record.status = BatchStatus.failed;
        await journal.save(record);
        await _updateBatchRecords(
          () => store,
          batch,
          [],
          from: const {EntryStatus.pending},
          to: EntryStatus.failed,
        );
        rethrow;
      }
      record.status = BatchStatus.committed;
      try {
        await journal.save(record);
      } on LedgerException {
        // The record stays "pending"; `list --batch` confirms it later.
      }
      await _updateBatchRecords(
        () => store,
        batch,
        warnings,
        from: const {EntryStatus.pending},
        to: EntryStatus.committed,
      );
    }
    for (final item in parsed) {
      if (recordInputs[item.index] case final recordInput?) {
        rendered[parsed.indexOf(item)]['record'] = _renderRecordInput(
          recordInput,
          attachments,
          transfer: item.isTransfer,
        );
      }
    }
    return {
      'dryRun': dryRun,
      'batch': batch,
      'count': rendered.length,
      'transactions': rendered,
      if (renderedNewLabels.isNotEmpty) 'newLabels': renderedNewLabels,
      if (warnings.isNotEmpty) 'warnings': warnings,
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
    final found = await ledger.find(refs);
    final existing = {for (final t in found) t.id};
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
    final all = await _withTransferLegs(ledger, found);
    final otherLegs = all.skip(found.length).toList();
    final dryRun = r.flag('dry-run');
    final warnings = <Map<String, Object?>>[];
    int? recordsUndone;
    if (!dryRun) {
      await ledger.delete([for (final t in all) t.ref]);
      recordsUndone = await _undoRecords([
        // A transfer's record is keyed by its source (outgoing) leg.
        for (final t in all)
          if (!t.isTransfer || t.amount.startsWith('-')) t.id,
      ], warnings);
    }
    return {
      'dryRun': dryRun,
      'count': all.length,
      'deleted': [for (final t in all) t.ref.toJson()],
      if (otherLegs.isNotEmpty)
        'otherTransferLegs': [for (final t in otherLegs) view.transaction(t)],
      'recordsUndone': ?recordsUndone,
      if (warnings.isNotEmpty) 'warnings': warnings,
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
    // A batch holds both legs of its transfers; a leg whose other leg is
    // gone is refused.
    final all = await _withTransferLegs(ledger, txs);
    final dryRun = r.flag('dry-run');
    final warnings = <Map<String, Object?>>[];
    int? recordsUndone;
    if (!dryRun) {
      if (all.isNotEmpty) await ledger.delete([for (final t in all) t.ref]);
      record.undoneAt ??= _clock().toUtc();
      await journal.save(record);
      // Records of a write with an unknown outcome are still pending.
      recordsUndone = await _updateBatchRecords(
        openRecords,
        batch,
        warnings,
        from: const {EntryStatus.pending, EntryStatus.committed},
        to: EntryStatus.undone,
        softDelete: true,
      );
    }
    return {
      'dryRun': dryRun,
      'batch': batch,
      'count': all.length,
      'deleted': [for (final t in all) view.transaction(t)],
      'alreadyGone': [
        for (final ref in record.refs)
          if (!found.contains(ref.id)) ref.toJson(),
      ],
      'recordsUndone': ?recordsUndone,
      if (warnings.isNotEmpty) 'warnings': warnings,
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
            'status': b.status.name,
            'count': b.transactions.length,
            'undoneAt': ?b.undoneAt?.toIso8601String(),
            'transactions': b.transactions,
          },
      ],
    };
  }

  /// The journal record of [batch], checked against the signed-in account.
  Future<BatchRecord> _record(String batch, LedgerAdapter ledger) async {
    final record = await journal.load(validateBatchId(batch));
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

  /// Marks the live `pending` and `committed` records of the deleted Spendee
  /// transactions [ids] `undone` and soft-deletes them. A transfer's record
  /// is keyed by its source leg, which `delete` always deletes together with
  /// the target leg. Returns the number of changed records, or `null` with a
  /// warning. The journal does not know about `delete`, so `record repair`
  /// cannot fix a failure here: the warning names `record delete` instead.
  Future<int?> _undoRecords(
    List<String> ids,
    List<Map<String, Object?>> warnings,
  ) async {
    try {
      final store = openRecords();
      var changed = 0;
      for (final id in ids) {
        final live = await store.entries(EntryQuery(spendeeTransactionId: id));
        for (final e in live) {
          if (e.status != EntryStatus.pending &&
              e.status != EntryStatus.committed) {
            continue;
          }
          final now = _clock().toUtc();
          await store.updateEntry(
            e.copyWith(status: EntryStatus.undone, deletedAt: () => now),
          );
          changed++;
        }
      }
      return changed;
    } on Object catch (e) {
      if (e is! RecordStoreException && e is! StateError) rethrow;
      warnings.add({
        ..._warning(
          e,
          fix:
              'Run `record delete --transaction T` for each of these Spendee '
              'transaction ids that still has a live record: '
              '${ids.join(', ')}. `record repair` cannot do it: the journal '
              'does not know about `delete`.',
        ),
        'transactions': ids,
      });
    }
    return null;
  }

  /// Refuses to delete transfers and documents of an unknown shape
  /// (ADR-0005); nothing is deleted if any transaction is refused.
  static void _requireSafeToDelete(List<LedgerTransaction> transactions) {
    final unsafe = [
      for (final t in transactions)
        if (!t.safeToDelete)
          {...t.ref.toJson(), 'type': t.type, 'modelVersion': t.modelVersion},
    ];
    if (unsafe.isNotEmpty) {
      throw LedgerException(
        'unsafe_delete',
        'Only regular transactions and transfers between two wallets, with '
            'modelVersion 1, can be deleted; nothing was deleted.',
        details: unsafe,
      );
    }
  }

  /// [transactions] followed by the other legs of their transfers that are
  /// not in the list yet. Refuses (nothing is deleted) when a transaction
  /// may not be deleted, or when a transfer leg's other leg is missing or
  /// does not link back: deleting one leg alone would leave the other
  /// behind as a one-way transfer (ADR-0017).
  static Future<List<LedgerTransaction>> _withTransferLegs(
    LedgerAdapter ledger,
    List<LedgerTransaction> transactions,
  ) async {
    _requireSafeToDelete(transactions);
    final byRef = {for (final t in transactions) t.ref: t};
    final wanted = {
      for (final t in transactions)
        if (t.isTransfer && !byRef.containsKey(t.linked)) t.linked!,
    }.toList();
    final others = await ledger.find(wanted);
    _requireSafeToDelete(others);
    for (final t in others) {
      byRef[t.ref] = t;
    }
    final unpaired = [
      for (final t in byRef.values)
        if (t.isTransfer && byRef[t.linked]?.linked != t.ref)
          {...t.ref.toJson(), 'linked': t.linked!.toJson()},
    ];
    if (unpaired.isNotEmpty) {
      throw LedgerException(
        'unpaired_transfer',
        'A transfer leg can be deleted only together with its other leg, '
            'which is missing or does not link back; nothing was deleted. '
            'Delete it in the Spendee app.',
        details: unpaired,
      );
    }
    return [...transactions, ...others];
  }

  /// Whether any transaction of the create input has a `labels` field.
  static bool _mentionsLabels(Object? input) {
    final items = input is Map && input['transactions'] is List
        ? input['transactions'] as List
        : input is List
        ? input
        : [input];
    return items.any((i) => i is Map && i.containsKey('labels'));
  }

  List<_Item> _parseCreateInput(
    Object? input,
    _View view,
    _Labels labels,
    String Function() newId, {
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
    final result = <_Item>[];
    final errors = <Map<String, Object?>>[];
    for (var i = 0; i < list.length; i++) {
      try {
        final item = list[i];
        final legs = item is Map && item['type'] == 'transfer'
            ? _parseTransfer(item, view, newId)
            : [_parseOne(item, view, labels, walletRef, newId)];
        final record = (item as Map)['record'];
        if (record != null && record is! Map) {
          throw LedgerException('invalid_input', '"record" must be an object.');
        }
        result.add(_Item(i, legs, record as Map?));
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

  NewTransaction _parseOne(
    Object? item,
    _View view,
    _Labels labels,
    Object? defaultWallet,
    String Function() newId,
  ) {
    if (item is! Map) {
      throw LedgerException('invalid_input', 'Transaction must be an object.');
    }
    _onlyKeys(item, const {
      'type',
      'wallet',
      'category',
      'amount',
      'date',
      'time',
      'note',
      'labels',
      'record',
    }, 'transaction');
    if (item['type'] case final type? when type != 'regular') {
      throw LedgerException(
        'invalid_input',
        '"type" must be "regular" (default) or "transfer".',
      );
    }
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
    final magnitude = _parseMagnitude(
      item,
      'the sign comes from the category type',
    );
    final madeAt = _parseMadeAt(item);
    final note = _parseNote(item);
    final labelRefs = item['labels'] ?? const <Object?>[];
    if (labelRefs is! List || labelRefs.any((l) => l is! String)) {
      throw LedgerException(
        'invalid_input',
        '"labels" must be an array of label ids or names.',
      );
    }
    final labelIds = {
      for (final ref in labelRefs.cast<String>()) labels.resolve(ref),
    }.toList();
    return NewTransaction(
      id: newId(),
      walletId: wallet.id,
      categoryId: category.id,
      amountMinor: category.isExpense ? -magnitude : magnitude,
      madeAt: madeAt,
      timezoneOffsetSeconds: pragueOffsetSeconds(madeAt),
      note: note,
      labelIds: labelIds,
    );
  }

  /// A transfer between two wallets of the account: its two legs, the
  /// source leg (negative amount) first.
  List<NewTransaction> _parseTransfer(
    Map<Object?, Object?> item,
    _View view,
    String Function() newId,
  ) {
    if (item.containsKey('labels') || item.containsKey('category')) {
      throw LedgerException(
        'invalid_input',
        'A transfer has no category and no labels in Spendee.',
      );
    }
    _onlyKeys(item, const {
      'type',
      'from',
      'to',
      'amount',
      'date',
      'time',
      'note',
      'record',
    }, 'transfer');
    LedgerWallet walletOf(String field) {
      final ref = item[field];
      if (ref is! String) {
        throw LedgerException(
          'missing_field',
          '"$field" (wallet id or name) is required for a transfer.',
        );
      }
      final wallet = view.wallet(ref);
      if (!wallet.writable) {
        throw LedgerException(
          'wallet_read_only',
          'Wallet "${wallet.name}" does not accept new transactions.',
        );
      }
      return wallet;
    }

    final from = walletOf('from');
    final to = walletOf('to');
    if (from.id == to.id) {
      throw LedgerException(
        'invalid_transfer',
        '"from" and "to" are the same wallet.',
      );
    }
    if (from.currency != to.currency) {
      throw LedgerException(
        'currency_mismatch',
        'Transfers between wallets with different currencies '
            '(${from.currency}, ${to.currency}) are not supported.',
      );
    }
    final magnitude = _parseMagnitude(item, 'the transfer goes from "from"');
    final madeAt = _parseMadeAt(item);
    final note = _parseNote(item);
    final out = TransactionRef(walletId: from.id, id: newId());
    final into = TransactionRef(walletId: to.id, id: newId());
    NewTransaction leg(TransactionRef ref, TransactionRef other, int amount) =>
        NewTransaction(
          id: ref.id,
          walletId: ref.walletId,
          categoryId: null,
          amountMinor: amount,
          madeAt: madeAt,
          timezoneOffsetSeconds: pragueOffsetSeconds(madeAt),
          note: note,
          linked: other,
        );
    return [leg(out, into, -magnitude), leg(into, out, magnitude)];
  }

  static int _parseMagnitude(Map<Object?, Object?> item, String sign) {
    if (!item.containsKey('amount')) {
      throw LedgerException('missing_field', '"amount" is required.');
    }
    final magnitude = parseAmountMinor(item['amount']);
    if (magnitude <= 0) {
      throw LedgerException(
        'invalid_amount',
        '"amount" must be positive; $sign.',
      );
    }
    return magnitude;
  }

  /// The UTC instant of `date` and optional `time` (Europe/Prague).
  static DateTime _parseMadeAt(Map<Object?, Object?> item) {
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
    return pragueToUtc(date.year, date.month, date.day, hour, minute);
  }

  static String? _parseNote(Map<Object?, Object?> item) {
    final note = item['note'];
    if (note != null && note is! String) {
      throw LedgerException('invalid_input', '"note" must be a string.');
    }
    return (note as String?)?.trim();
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
      if (t.isTransfer)
        'transfer': {
          'direction': t.amount.startsWith('-') ? 'out' : 'in',
          if (t.linked case final other?) ...{
            'otherWallet': other.walletId,
            'otherWalletName': ?_walletName(other.walletId),
            'otherId': other.id,
          },
        },
    };
  }

  /// One transfer to create, from its source leg [out] and target leg
  /// [into]: shown as one entry, not as an expense plus an income.
  Map<String, Object?> transfer(
    NewTransaction out,
    NewTransaction into, {
    bool includeId = true,
  }) {
    final wallet = wallets.where((w) => w.id == out.walletId).firstOrNull;
    final (date, time) = formatLocal(out.madeAt, out.timezoneOffsetSeconds);
    Map<String, Object?> side(NewTransaction leg) => {
      if (includeId) 'id': leg.id,
      'wallet': leg.walletId,
      'walletName': ?_walletName(leg.walletId),
    };
    return {
      'type': 'transfer',
      'from': side(out),
      'to': side(into),
      'amount': formatMinor(into.amountMinor),
      'currency': wallet?.currency,
      'date': date,
      'time': time,
      'madeAt': out.madeAt.toUtc().toIso8601String(),
      if (out.note != null && out.note!.isNotEmpty) 'note': out.note,
    };
  }

  String? _walletName(String id) =>
      wallets.where((w) => w.id == id).firstOrNull?.name;

  String? currencyOf(String walletId) =>
      wallets.where((w) => w.id == walletId).firstOrNull?.currency;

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

/// Resolves label references of the create input. A reference is a label
/// id or name (exact, then case-insensitive). An unknown name becomes a new
/// label only if it was named with `--new-label` (after the owner's explicit
/// yes, ADR-0016); new labels are created only when a transaction uses them.
class _Labels {
  _Labels(this.existing, List<String> newNames, this._newId)
    : _allowedNew = {
        for (final n in newNames)
          if (n.trim().isNotEmpty) n.trim().toLowerCase(): n.trim(),
      } {
    if (newNames.any((n) => n.trim().isEmpty)) {
      throw LedgerException('invalid_label', '--new-label must not be empty.');
    }
  }

  final List<LedgerLabel> existing;
  final Map<String, String> _allowedNew;
  final String Function() _newId;
  final _created = <String, NewLabel>{};

  /// The labels to create, in the order the input first used them.
  List<NewLabel> get created => _created.values.toList();

  String nameOf(String id) =>
      existing.where((l) => l.id == id).firstOrNull?.name ??
      _created.values.firstWhere((l) => l.id == id).name;

  /// The id of the label [ref] names, creating a planned new label if
  /// allowed.
  String resolve(String ref) {
    final byId = existing.where((l) => l.id == ref).toList();
    if (byId.length == 1) return byId.single.id;
    final text = ref.trim();
    if (text.isEmpty) {
      throw LedgerException('invalid_label', 'A label must not be empty.');
    }
    final exact = existing.where((l) => l.name.trim() == text).toList();
    if (exact.length == 1) return exact.single.id;
    final key = text.toLowerCase();
    final similar = exact.isNotEmpty
        ? exact
        : existing.where((l) => l.name.trim().toLowerCase() == key).toList();
    if (similar.length == 1) return similar.single.id;
    if (similar.length > 1) {
      throw LedgerException(
        'ambiguous_label',
        'More than one label is named "$ref"; use the id.',
        details: [for (final l in similar) l.id],
      );
    }
    if (_allowedNew[key] case final name?) {
      return (_created[key] ??= NewLabel(id: _newId(), name: name)).id;
    }
    throw LedgerException(
      'unknown_label',
      'No label with id or name "$ref". Use an existing label, or create it '
          'with --new-label after the owner said yes.',
      details: ref,
    );
  }
}

class _UsageException implements Exception {
  _UsageException(this.message);
  final String message;
}

/// Browser console snippet that copies the Firebase refresh token of the
/// signed-in Spendee web session to the clipboard (`copy` is a DevTools
/// console helper, available only while the console evaluates the line, so
/// it is captured before the first `await`). If the captured helper fails,
/// the token is kept in a page variable and the owner runs
/// `copy(spendeeRefreshToken)` as a second command. It prints only the
/// account email, never the token.
const googleTokenSnippet =
    '(c=>(async()=>{const d=await new Promise((r,j)=>{const q=indexedDB.open('
    "'firebaseLocalStorageDb');q.onsuccess=()=>r(q.result);q.onerror=()=>"
    'j(q.error)});const a=await new Promise((r,j)=>{const q=d.transaction('
    "'firebaseLocalStorage').objectStore('firebaseLocalStorage').getAll();"
    'q.onsuccess=()=>r(q.result);q.onerror=()=>j(q.error)});const u=a.find('
    "x=>String(x.fbase_key).startsWith('firebase:authUser:'));if(!u){"
    "console.log('Not signed in.');return}const t=u.value.stsTokenManager."
    'refreshToken;try{c(t)}catch(e){window.spendeeRefreshToken=t;console.log('
    "'Signed in as '+u.value.email+'. Now run: copy(spendeeRefreshToken)');"
    "return}console.log('Refresh token ('+t.length+' characters) copied for '"
    '+u.value.email)})())'
    '(copy)';

/// Instructions shown (on stderr) by `login --google`.
const googleLoginHelp =
    '''
Spendee Google sign-in (ADR-0010). Only the refresh token is stored; it
replaces any login stored before.
 1. Open a private browser window and sign in at https://app.spendee.com
    with Google.
 2. Press F12, open the Console tab and run this snippet (it copies the
    refresh token to the clipboard and prints only the account email;
    if it asks you to, run copy(spendeeRefreshToken) as well):

$googleTokenSnippet

 3. Close the private window without signing out.
 4. Paste the token here (it is not shown) and press Enter. Then copy
    something else to clear the clipboard.
Refresh token: ''';

/// Short usage text, also returned by `ledger help`.
const usage = '''
ledger <command> [options] [--pretty]
  login [--email E]                 owner only: sign in, store refresh token
  login --google                    owner only: paste the refresh token of a
                                    Google web session (see README)
  logout                            forget the stored login
  whoami                            show the signed-in account
  confirm-account --user-id U --mode test|real
                                    remember that the owner confirmed writing
                                    to the signed-in account (needed once
                                    before create)
  wallets                           list wallets
  categories [--all]                list active (or all) categories
  labels                            list labels (tags)
  list --from D --to D [--wallet W] transactions in a date range (inclusive)
  list --batch B                    current state of one created batch
  batches [--limit N]               recently created batches (local journal)
  create --file F|- [--wallet W] [--batch B] [--new-label L ...]
         [--dry-run]                create transactions and transfers from
                                    JSON; L is a new label the input may use
  delete --wallet W --id T [--id T2 ...] [--dry-run]
                                    a transfer leg takes its other leg along
  undo-batch --batch B [--dry-run]  delete the transactions of a batch
  record list --from D --to D | --batch B [--source S] [--joint]
              [--status X] [--deleted]
                                    entry records (local store, no Spendee)
  record show --id R | --transaction T
  record update --id R | --transaction T [--source S | --no-source]
                [--joint yes|no|auto] [--payee P | --no-payee]
                [--original-currency C --original-amount A --exchange-rate X
                 | --no-original]
                [--paid-amount A --settlement-source S | --no-paid]
                [--dry-run]
  record delete --id R | --transaction T [--dry-run]
                                    soft-delete a record (not in Spendee)
  record attach --id R | --transaction T --file F [--file F2 ...]
                [--dry-run]         copy receipt photos (JPEG, PNG, HEIC,
                                    WebP, PDF, max 20 MB) and link them
  record detach --id R | --transaction T --attachment A [--dry-run]
                                    unlink an attachment (id or sha256)
  record repair [--batch B] [--dry-run]
                                    bring records in step with the batch
                                    journal; backfill committed batches
  source list [--all] [--wallet W]  payment sources (local store, no Spendee)
  source add --nickname N --kind bank_account|card|cash|other
             [--funding S] [--joint] [--wallet W] [--currency C]
             [--default] [--dry-run]
  source update --source S [--nickname N] [--kind K]
                [--funding S | --no-funding] [--joint yes|no]
                [--wallet W | --no-wallet] [--currency C | --no-currency]
                [--default yes|no] [--dry-run]
  source retire --source S [--dry-run]
                                    for source commands W is a Spendee
                                    wallet id (see wallets)
  backup run --to DIR               back up the record store, attachments
                                    and batch journal (never the login)
  backup restore --from DIR --into HOME [--dry-run]
                                    check a backup and restore it into a
                                    folder without records
Dates are YYYY-MM-DD in Europe/Prague. W is a wallet id or name.
S is a payment source id or nickname.''';
