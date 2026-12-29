import 'dart:io';

import 'package:sqlite3/sqlite3.dart';

import 'ids.dart';
import 'models.dart';
import 'record_store.dart';
import 'schema.dart';

/// [RecordStore] in a SQLite file through `package:sqlite3` and plain SQL.
///
/// Opening the file runs the pending [schemaMigrations]. A file written by a
/// newer schema is refused with [RecordStoreErrors.schemaTooNew].
class SqliteRecordStore implements RecordStore {
  SqliteRecordStore._(this._db, this._clock, this._newId);

  /// Opens (or creates) the database at [path], creating parent folders.
  factory SqliteRecordStore.open(
    String path, {
    DateTime Function()? clock,
    String Function()? newId,
  }) {
    final Database db;
    try {
      File(path).parent.createSync(recursive: true);
      db = sqlite3.open(path);
    } on Object catch (e) {
      throw RecordStoreException(
        RecordStoreErrors.openFailed,
        'Could not open the record store $path: $e',
      );
    }
    return _init(db, clock, newId);
  }

  /// A store in memory; data is lost on [close]. For tests.
  factory SqliteRecordStore.openInMemory({
    DateTime Function()? clock,
    String Function()? newId,
  }) => _init(sqlite3.openInMemory(), clock, newId);

  static SqliteRecordStore _init(
    Database db,
    DateTime Function()? clock,
    String Function()? newId,
  ) {
    try {
      db.execute('PRAGMA foreign_keys = ON');
      db.execute('PRAGMA busy_timeout = 5000');
      migrate(db);
    } on Object {
      db.close();
      rethrow;
    }
    return SqliteRecordStore._(db, clock ?? utcNow, newId ?? newRecordId);
  }

  /// Brings [db] up to [schemaVersion], one transaction per step.
  ///
  /// The version is read inside each write transaction, so two processes
  /// opening a new database at the same time do not run a step twice.
  /// Foreign key enforcement is off while the steps run (a step may rebuild
  /// a table that others reference) and back on afterwards; each step must
  /// pass `PRAGMA foreign_key_check` before it commits.
  static void migrate(Database db) {
    final enforced = db.select('PRAGMA foreign_keys').first.columnAt(0) == 1;
    db.execute('PRAGMA foreign_keys = OFF');
    try {
      _migrateSteps(db);
    } finally {
      if (enforced) db.execute('PRAGMA foreign_keys = ON');
    }
  }

  static void _migrateSteps(Database db) {
    while (true) {
      try {
        db.execute('BEGIN IMMEDIATE');
      } on SqliteException catch (e) {
        throw _mapSqlite(e, 'Could not start the schema migration');
      }
      final int version;
      try {
        version = db.select('PRAGMA user_version').first.columnAt(0) as int;
        if (version > schemaVersion) {
          throw RecordStoreException(
            RecordStoreErrors.schemaTooNew,
            'The record store has schema version $version; this program '
            'knows only up to $schemaVersion. Update the program.',
          );
        }
        if (version == schemaVersion) {
          db.execute('COMMIT');
          return;
        }
        for (final statement in schemaMigrations[version]) {
          db.execute(statement);
        }
        if (db.select('PRAGMA foreign_key_check').isNotEmpty) {
          throw StateError('step ${version + 1} leaves foreign key violations');
        }
        db.execute('PRAGMA user_version = ${version + 1}');
        db.execute('COMMIT');
      } on RecordStoreException {
        _rollback(db);
        rethrow;
      } on Object catch (e) {
        _rollback(db);
        throw RecordStoreException(
          RecordStoreErrors.openFailed,
          'Schema migration failed: $e',
        );
      }
    }
  }

  /// Rolls back only when a transaction is open, so a failed `BEGIN` keeps
  /// its own error.
  static void _rollback(Database db) {
    if (!db.autocommit) db.execute('ROLLBACK');
  }

  final Database _db;
  final DateTime Function() _clock;
  final String Function() _newId;
  var _closed = false;

  /// The schema version of the open database.
  int get userVersion =>
      _db.select('PRAGMA user_version').first.columnAt(0) as int;

  /// The underlying connection, for backup (`VACUUM INTO`) and tests.
  Database get database {
    _open();
    return _db;
  }

  DateTime _now() => _clock().toUtc();

  void _open() {
    if (_closed) throw StateError('The record store is closed.');
  }

  Never _fail(String code, String message) =>
      throw RecordStoreException(code, message);

  /// Runs a read, mapping SQLite errors to [RecordStoreException].
  T _read<T>(T Function() body) {
    _open();
    try {
      return body();
    } on SqliteException catch (e) {
      throw _mapSqlite(e, 'Could not read the record store');
    }
  }

  /// Runs [body] in a write transaction, mapping SQLite errors to
  /// [RecordStoreException].
  T _transaction<T>(T Function() body) {
    _open();
    try {
      _db.execute('BEGIN IMMEDIATE');
      try {
        final result = body();
        _db.execute('COMMIT');
        return result;
      } on Object {
        _rollback(_db);
        rethrow;
      }
    } on SqliteException catch (e) {
      throw _mapSqlite(e, 'Could not write the record store');
    }
  }

  bool _exists(String sql, List<Object?> params) =>
      _db.select(sql, params).isNotEmpty;

  // Payment sources.

  void _checkNickname(PaymentSource s) {
    if (!s.isActive) return;
    if (_exists(
      'SELECT 1 FROM payment_sources WHERE nickname = ? AND id <> ? '
      'AND deletedAt IS NULL AND retiredAt IS NULL',
      [s.nickname, s.id],
    )) {
      _fail(
        RecordStoreErrors.nicknameTaken,
        'An active payment source already uses this nickname.',
      );
    }
  }

  void _checkWalletDefault(PaymentSource s) {
    if (!s.isActive || !s.walletDefault) return;
    if (_exists(
      'SELECT 1 FROM payment_sources WHERE spendeeWalletId = ? AND id <> ? '
      'AND walletDefault = 1 AND deletedAt IS NULL AND retiredAt IS NULL',
      [s.spendeeWalletId, s.id],
    )) {
      _fail(
        RecordStoreErrors.walletDefaultTaken,
        'Another active payment source is already the default of this '
        'wallet.',
      );
    }
  }

  void _checkSourceRef(String? id, String what) {
    if (id == null) return;
    if (!_exists(
      'SELECT 1 FROM payment_sources WHERE id = ? AND deletedAt IS NULL',
      [id],
    )) {
      _fail(RecordStoreErrors.notFound, '$what $id does not exist.');
    }
  }

  List<Object?> _sourceValues(PaymentSource s) => [
    s.id,
    _ts(s.createdAt),
    _ts(s.updatedAt),
    _tsOrNull(s.deletedAt),
    s.nickname,
    s.kind.code,
    s.fundingSourceId,
    s.joint ? 1 : 0,
    s.spendeeWalletId,
    _tsOrNull(s.retiredAt),
    s.currency,
    s.walletDefault ? 1 : 0,
  ];

  @override
  Future<void> addPaymentSource(PaymentSource source) async {
    validatePaymentSource(source);
    _transaction(() {
      if (_exists('SELECT 1 FROM payment_sources WHERE id = ?', [source.id])) {
        _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${source.id}.');
      }
      _checkNickname(source);
      _checkWalletDefault(source);
      _checkSourceRef(source.fundingSourceId, 'Funding source');
      _db.execute(
        'INSERT INTO payment_sources (id, createdAt, updatedAt, deletedAt, '
        'nickname, kind, fundingSourceId, joint, spendeeWalletId, retiredAt, '
        'currency, walletDefault) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        _sourceValues(source),
      );
    });
  }

  @override
  Future<PaymentSource> updatePaymentSource(PaymentSource source) async {
    return _transaction(() {
      final stored = _sourceById(source.id);
      if (stored == null) {
        _fail(RecordStoreErrors.notFound, 'No payment source ${source.id}.');
      }
      final merged = PaymentSource(
        id: stored.id,
        createdAt: stored.createdAt,
        updatedAt: _now(),
        deletedAt: source.deletedAt,
        nickname: source.nickname,
        kind: source.kind,
        fundingSourceId: source.fundingSourceId,
        joint: source.joint,
        spendeeWalletId: source.spendeeWalletId,
        currency: source.currency,
        walletDefault: source.walletDefault,
        retiredAt: source.retiredAt,
      );
      validatePaymentSource(merged);
      _checkNickname(merged);
      _checkWalletDefault(merged);
      _checkSourceRef(merged.fundingSourceId, 'Funding source');
      final funding = merged.fundingSourceId;
      if (funding != null &&
          fundingChainReaches(funding, merged.id, _sourceById)) {
        _fail(
          RecordStoreErrors.invalidRecord,
          'A payment source cannot be funded by a source it funds.',
        );
      }
      _db.execute(
        'UPDATE payment_sources SET updatedAt = ?, deletedAt = ?, '
        'nickname = ?, kind = ?, fundingSourceId = ?, joint = ?, '
        'spendeeWalletId = ?, retiredAt = ?, currency = ?, walletDefault = ? '
        'WHERE id = ?',
        [..._sourceValues(merged).sublist(2), merged.id],
      );
      return merged;
    });
  }

  PaymentSource? _sourceById(String id) {
    final rows = _db.select('SELECT * FROM payment_sources WHERE id = ?', [id]);
    return rows.isEmpty ? null : _sourceFromRow(rows.first);
  }

  @override
  Future<PaymentSource?> paymentSource(String id) async =>
      _read(() => _sourceById(id));

  @override
  Future<PaymentSource?> paymentSourceByNickname(String nickname) async =>
      _read(() {
        final rows = _db.select(
          'SELECT * FROM payment_sources WHERE nickname = ? '
          'AND deletedAt IS NULL AND retiredAt IS NULL',
          [nickname],
        );
        return rows.isEmpty ? null : _sourceFromRow(rows.first);
      });

  @override
  Future<List<PaymentSource>> paymentSources({
    bool includeRetired = false,
    bool includeDeleted = false,
  }) async {
    final where = [
      if (!includeDeleted) 'deletedAt IS NULL',
      if (!includeRetired) 'retiredAt IS NULL',
    ];
    final rows = _read(
      () => _db.select(
        'SELECT * FROM payment_sources '
        '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
        'ORDER BY nickname, id',
      ),
    );
    return rows.map(_sourceFromRow).toList();
  }

  // Entries.

  void _checkTransaction(EntryRecord e) {
    if (e.isDeleted) return;
    final ids = [e.spendeeTransactionId, ?e.transferTransactionId];
    final marks = List.filled(ids.length, '?').join(', ');
    if (_exists(
      'SELECT 1 FROM entries WHERE id <> ? AND deletedAt IS NULL '
      'AND (spendeeTransactionId IN ($marks) '
      'OR transferTransactionId IN ($marks))',
      [e.id, ...ids, ...ids],
    )) {
      _fail(
        RecordStoreErrors.duplicateTransaction,
        'A live entry already records Spendee transaction '
        '${e.spendeeTransactionId}.',
      );
    }
  }

  @override
  Future<void> addEntries(List<EntryRecord> entries) async {
    entries.forEach(validateEntry);
    _transaction(() {
      for (final e in entries) {
        if (_exists('SELECT 1 FROM entries WHERE id = ?', [e.id])) {
          _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${e.id}.');
        }
        _checkSourceRef(e.paymentSourceId, 'Payment source');
        _checkSourceRef(e.settlementSourceId, 'Settlement source');
        _checkTransaction(e);
        _db.execute(
          'INSERT INTO entries (id, createdAt, updatedAt, deletedAt, status, '
          'spendeeUserId, batchId, spendeeWalletId, spendeeTransactionId, '
          'type, amount, currency, date, time, payee, note, '
          'spendeeCategoryId, categoryName, walletName, paymentSourceId, '
          'jointOverride, transferWalletId, transferTransactionId, '
          'transferWalletName, originalCurrency, originalAmount, '
          'exchangeRate, paidAmount, settlementSourceId) '
          'VALUES (${List.filled(29, '?').join(', ')})',
          [
            e.id,
            _ts(e.createdAt),
            _ts(e.updatedAt),
            _tsOrNull(e.deletedAt),
            e.status.name,
            e.spendeeUserId,
            e.batchId,
            e.spendeeWalletId,
            e.spendeeTransactionId,
            e.type.name,
            e.amount,
            e.currency,
            e.date,
            e.time,
            e.payee,
            e.note,
            e.spendeeCategoryId,
            e.categoryName,
            e.walletName,
            e.paymentSourceId,
            _boolOrNull(e.jointOverride),
            e.transferWalletId,
            e.transferTransactionId,
            e.transferWalletName,
            e.originalCurrency,
            e.originalAmount,
            e.exchangeRate,
            e.paidAmount,
            e.settlementSourceId,
          ],
        );
      }
    });
  }

  @override
  Future<EntryRecord> updateEntry(EntryRecord entry) async {
    return _transaction(() {
      final stored = _entryById(entry.id);
      if (stored == null) {
        _fail(RecordStoreErrors.notFound, 'No entry ${entry.id}.');
      }
      final merged = stored.copyWith(
        updatedAt: _now(),
        deletedAt: () => entry.deletedAt,
        status: entry.status,
        time: () => entry.time,
        payee: () => entry.payee,
        note: () => entry.note,
        categoryName: () => entry.categoryName,
        walletName: () => entry.walletName,
        paymentSourceId: () => entry.paymentSourceId,
        jointOverride: () => entry.jointOverride,
        originalCurrency: () => entry.originalCurrency,
        originalAmount: () => entry.originalAmount,
        exchangeRate: () => entry.exchangeRate,
        paidAmount: () => entry.paidAmount,
        settlementSourceId: () => entry.settlementSourceId,
      );
      validateEntry(merged);
      if (merged.paymentSourceId != stored.paymentSourceId) {
        _checkSourceRef(merged.paymentSourceId, 'Payment source');
      }
      if (merged.settlementSourceId != stored.settlementSourceId) {
        _checkSourceRef(merged.settlementSourceId, 'Settlement source');
      }
      _checkTransaction(merged);
      _db.execute(
        'UPDATE entries SET updatedAt = ?, deletedAt = ?, status = ?, '
        'time = ?, payee = ?, note = ?, categoryName = ?, walletName = ?, '
        'paymentSourceId = ?, jointOverride = ?, originalCurrency = ?, '
        'originalAmount = ?, exchangeRate = ?, paidAmount = ?, '
        'settlementSourceId = ? WHERE id = ?',
        [
          _ts(merged.updatedAt),
          _tsOrNull(merged.deletedAt),
          merged.status.name,
          merged.time,
          merged.payee,
          merged.note,
          merged.categoryName,
          merged.walletName,
          merged.paymentSourceId,
          _boolOrNull(merged.jointOverride),
          merged.originalCurrency,
          merged.originalAmount,
          merged.exchangeRate,
          merged.paidAmount,
          merged.settlementSourceId,
          merged.id,
        ],
      );
      return merged;
    });
  }

  EntryRecord? _entryById(String id) {
    final rows = _db.select('SELECT * FROM entries WHERE id = ?', [id]);
    return rows.isEmpty ? null : _entryFromRow(rows.first);
  }

  @override
  Future<EntryRecord?> entry(String id) async => _read(() => _entryById(id));

  @override
  Future<List<EntryRecord>> entries([
    EntryQuery query = const EntryQuery(),
  ]) async {
    final where = <String>[];
    final params = <Object?>[];
    void add(String clause, Object? value) {
      if (value == null) return;
      where.add(clause);
      params.add(value);
    }

    if (!query.includeDeleted) where.add('deletedAt IS NULL');
    add('batchId = ?', query.batchId);
    add('status = ?', query.status?.name);
    add('spendeeTransactionId = ?', query.spendeeTransactionId);
    add('spendeeUserId = ?', query.spendeeUserId);
    add('paymentSourceId = ?', query.paymentSourceId);
    add('date >= ?', query.dateFrom);
    add('date <= ?', query.dateTo);
    final rows = _read(
      () => _db.select(
        'SELECT * FROM entries '
        '${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')} '}'
        "ORDER BY date, COALESCE(time, ''), createdAt, id",
        params,
      ),
    );
    return rows.map(_entryFromRow).toList();
  }

  @override
  Future<int> setBatchStatus(
    String batchId, {
    required Set<EntryStatus> from,
    required EntryStatus to,
    bool softDelete = false,
  }) async {
    if (from.isEmpty) return 0;
    return _transaction(() {
      final now = _ts(_now());
      final marks = List.filled(from.length, '?').join(', ');
      _db.execute(
        'UPDATE entries SET status = ?, updatedAt = ?'
        '${softDelete ? ', deletedAt = ?' : ''} '
        'WHERE batchId = ? AND deletedAt IS NULL AND status IN ($marks)',
        [
          to.name,
          now,
          if (softDelete) now,
          batchId,
          for (final s in from) s.name,
        ],
      );
      return _db.updatedRows;
    });
  }

  @override
  Future<bool> deleteEntry(String id) async {
    return _transaction(() {
      final now = _ts(_now());
      _db.execute(
        'UPDATE entries SET updatedAt = ?, deletedAt = ? '
        'WHERE id = ? AND deletedAt IS NULL',
        [now, now, id],
      );
      return _db.updatedRows > 0;
    });
  }

  @override
  Future<bool> isJoint(String entryId) async => _read(() {
    final e = _entryById(entryId);
    if (e == null) _fail(RecordStoreErrors.notFound, 'No entry $entryId.');
    final sourceId = e.paymentSourceId;
    return isJointEntry(e, sourceId == null ? null : _sourceById(sourceId));
  });

  // Attachments.

  @override
  Future<void> addAttachment(Attachment attachment) async {
    validateAttachment(attachment);
    _transaction(() {
      if (_exists('SELECT 1 FROM attachments WHERE id = ?', [attachment.id])) {
        _fail(RecordStoreErrors.duplicateId, 'Duplicate id ${attachment.id}.');
      }
      if (_exists('SELECT 1 FROM attachments WHERE sha256 = ?', [
        attachment.sha256,
      ])) {
        _fail(
          RecordStoreErrors.duplicateAttachment,
          'An attachment with this SHA-256 already exists.',
        );
      }
      _db.execute(
        'INSERT INTO attachments (id, createdAt, updatedAt, deletedAt, '
        'sha256, mediaType, sizeBytes, originalName) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?)',
        [
          attachment.id,
          _ts(attachment.createdAt),
          _ts(attachment.updatedAt),
          _tsOrNull(attachment.deletedAt),
          attachment.sha256,
          attachment.mediaType,
          attachment.sizeBytes,
          attachment.originalName,
        ],
      );
    });
  }

  @override
  Future<Attachment?> attachment(String id) async {
    final rows = _read(
      () => _db.select('SELECT * FROM attachments WHERE id = ?', [id]),
    );
    return rows.isEmpty ? null : _attachmentFromRow(rows.first);
  }

  @override
  Future<Attachment?> attachmentBySha256(String sha256) async {
    final rows = _read(
      () => _db.select('SELECT * FROM attachments WHERE sha256 = ?', [sha256]),
    );
    return rows.isEmpty ? null : _attachmentFromRow(rows.first);
  }

  EntryAttachment? _liveLink(String entryId, String attachmentId) {
    final rows = _db.select(
      'SELECT * FROM entry_attachments WHERE entryId = ? AND attachmentId = ? '
      'AND deletedAt IS NULL',
      [entryId, attachmentId],
    );
    return rows.isEmpty ? null : _linkFromRow(rows.first);
  }

  @override
  Future<EntryAttachment> linkAttachment(
    String entryId,
    String attachmentId,
  ) async {
    validateLinkIds(entryId, attachmentId);
    return _transaction(() {
      if (!_exists('SELECT 1 FROM entries WHERE id = ? AND deletedAt IS NULL', [
        entryId,
      ])) {
        _fail(RecordStoreErrors.notFound, 'No entry $entryId.');
      }
      if (!_exists(
        'SELECT 1 FROM attachments WHERE id = ? AND deletedAt IS NULL',
        [attachmentId],
      )) {
        _fail(RecordStoreErrors.notFound, 'No attachment $attachmentId.');
      }
      final existing = _liveLink(entryId, attachmentId);
      if (existing != null) return existing;
      final now = _now();
      final link = EntryAttachment(
        id: _newId(),
        createdAt: now,
        updatedAt: now,
        entryId: entryId,
        attachmentId: attachmentId,
      );
      _db.execute(
        'INSERT INTO entry_attachments (id, createdAt, updatedAt, deletedAt, '
        'entryId, attachmentId) VALUES (?, ?, ?, NULL, ?, ?)',
        [link.id, _ts(now), _ts(now), entryId, attachmentId],
      );
      return link;
    });
  }

  @override
  Future<bool> unlinkAttachment(String entryId, String attachmentId) async {
    return _transaction(() {
      final now = _ts(_now());
      _db.execute(
        'UPDATE entry_attachments SET updatedAt = ?, deletedAt = ? '
        'WHERE entryId = ? AND attachmentId = ? AND deletedAt IS NULL',
        [now, now, entryId, attachmentId],
      );
      return _db.updatedRows > 0;
    });
  }

  @override
  Future<List<Attachment>> attachmentsOf(String entryId) async {
    final rows = _read(
      () => _db.select(
        'SELECT a.* FROM entry_attachments l '
        'JOIN attachments a ON a.id = l.attachmentId '
        'WHERE l.entryId = ? AND l.deletedAt IS NULL AND a.deletedAt IS NULL '
        'ORDER BY l.createdAt, l.id',
        [entryId],
      ),
    );
    return rows.map(_attachmentFromRow).toList();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _db.close();
  }
}

/// Maps a SQLite error to a stable [RecordStoreException] code.
RecordStoreException _mapSqlite(SqliteException e, String what) {
  final code = switch (e.resultCode) {
    5 || 6 => RecordStoreErrors.storeBusy, // SQLITE_BUSY, SQLITE_LOCKED
    19 => RecordStoreErrors.constraintFailed, // SQLITE_CONSTRAINT
    _ => RecordStoreErrors.storageFailed,
  };
  return RecordStoreException(code, '$what: ${e.message}');
}

/// UTC timestamp as fixed-width ISO-8601 text with microseconds, so text
/// order equals time order.
String _ts(DateTime value) {
  final text = value.toUtc().toIso8601String();
  // toIso8601String omits the microseconds when they are zero.
  return text.length == 24 ? '${text.substring(0, 23)}000Z' : text;
}

String? _tsOrNull(DateTime? value) => value == null ? null : _ts(value);

DateTime _parseTs(Object? value) => DateTime.parse(value! as String);

DateTime? _parseTsOrNull(Object? value) =>
    value == null ? null : _parseTs(value);

int? _boolOrNull(bool? value) => value == null ? null : (value ? 1 : 0);

bool? _parseBoolOrNull(Object? value) => value == null ? null : value == 1;

PaymentSource _sourceFromRow(Row r) => PaymentSource(
  id: r['id'] as String,
  createdAt: _parseTs(r['createdAt']),
  updatedAt: _parseTs(r['updatedAt']),
  deletedAt: _parseTsOrNull(r['deletedAt']),
  nickname: r['nickname'] as String,
  kind: PaymentSourceKind.parse(r['kind'] as String),
  fundingSourceId: r['fundingSourceId'] as String?,
  joint: r['joint'] == 1,
  spendeeWalletId: r['spendeeWalletId'] as String?,
  currency: r['currency'] as String?,
  walletDefault: r['walletDefault'] == 1,
  retiredAt: _parseTsOrNull(r['retiredAt']),
);

EntryRecord _entryFromRow(Row r) => EntryRecord(
  id: r['id'] as String,
  createdAt: _parseTs(r['createdAt']),
  updatedAt: _parseTs(r['updatedAt']),
  deletedAt: _parseTsOrNull(r['deletedAt']),
  status: EntryStatus.parse(r['status'] as String),
  spendeeUserId: r['spendeeUserId'] as String,
  batchId: r['batchId'] as String,
  spendeeWalletId: r['spendeeWalletId'] as String,
  spendeeTransactionId: r['spendeeTransactionId'] as String,
  type: EntryType.parse(r['type'] as String),
  amount: r['amount'] as int,
  currency: r['currency'] as String,
  date: r['date'] as String,
  time: r['time'] as String?,
  payee: r['payee'] as String?,
  note: r['note'] as String?,
  spendeeCategoryId: r['spendeeCategoryId'] as String?,
  categoryName: r['categoryName'] as String?,
  walletName: r['walletName'] as String?,
  paymentSourceId: r['paymentSourceId'] as String?,
  jointOverride: _parseBoolOrNull(r['jointOverride']),
  transferWalletId: r['transferWalletId'] as String?,
  transferTransactionId: r['transferTransactionId'] as String?,
  transferWalletName: r['transferWalletName'] as String?,
  originalCurrency: r['originalCurrency'] as String?,
  originalAmount: r['originalAmount'] as int?,
  exchangeRate: r['exchangeRate'] as String?,
  paidAmount: r['paidAmount'] as int?,
  settlementSourceId: r['settlementSourceId'] as String?,
);

Attachment _attachmentFromRow(Row r) => Attachment(
  id: r['id'] as String,
  createdAt: _parseTs(r['createdAt']),
  updatedAt: _parseTs(r['updatedAt']),
  deletedAt: _parseTsOrNull(r['deletedAt']),
  sha256: r['sha256'] as String,
  mediaType: r['mediaType'] as String,
  sizeBytes: r['sizeBytes'] as int,
  originalName: r['originalName'] as String?,
);

EntryAttachment _linkFromRow(Row r) => EntryAttachment(
  id: r['id'] as String,
  createdAt: _parseTs(r['createdAt']),
  updatedAt: _parseTs(r['updatedAt']),
  deletedAt: _parseTsOrNull(r['deletedAt']),
  entryId: r['entryId'] as String,
  attachmentId: r['attachmentId'] as String,
);
