import 'dart:math';

import '../ledger.dart';
import '../local_time.dart';
import '../money.dart';
import 'firestore_values.dart';
import 'spendee_api.dart';

/// [LedgerAdapter] for Spendee, using its Firestore backend over REST
/// (ADR-0005). Documents are written in the Spendee web app's shape.
class SpendeeLedger implements LedgerAdapter {
  SpendeeLedger(this._fs, {String Function()? newId})
    : _newId = newId ?? uuidV4;

  final FirestoreClient _fs;
  final String Function() _newId;

  String get _user => _fs.session.userUuid;

  List<LedgerWallet>? _wallets;

  @override
  Future<LedgerAccount> account() async => LedgerAccount(
    userId: _user,
    email: _fs.session.email,
    signInProvider: _fs.session.signInProvider,
  );

  @override
  Future<List<LedgerWallet>> wallets() async => _wallets ??= [
    for (final doc in await _fs.list('users/$_user/wallets')) _walletFrom(doc),
  ];

  @override
  Future<List<LedgerCategory>> categories() async => [
    for (final doc in await _fs.list('users/$_user/categories'))
      _categoryFrom(doc),
  ];

  @override
  Future<List<LedgerLabel>> labels() async => [
    for (final doc in await _fs.list('users/$_user/labels')) _labelFrom(doc),
  ];

  @override
  Future<List<LedgerTransaction>> transactions({
    required DateTime from,
    required DateTime to,
    String? walletId,
  }) async {
    final ids = walletId != null
        ? [walletId]
        : [for (final w in await wallets()) w.id];
    final result = <LedgerTransaction>[];
    for (final id in ids) {
      final docs = await _fs.runQuery('users/$_user/wallets/$id', {
        'from': [
          {'collectionId': 'transactions'},
        ],
        'where': {
          'compositeFilter': {
            'op': 'AND',
            'filters': [
              _fieldFilter('madeAt', 'GREATER_THAN_OR_EQUAL', from),
              _fieldFilter('madeAt', 'LESS_THAN', to),
            ],
          },
        },
        'orderBy': [
          {
            'field': {'fieldPath': 'madeAt'},
            'direction': 'ASCENDING',
          },
        ],
      });
      result.addAll(docs.map(_transactionFrom));
    }
    result.sort((a, b) => a.madeAt.compareTo(b.madeAt));
    return result;
  }

  @override
  Future<List<LedgerTransaction>> find(List<TransactionRef> refs) async {
    if (refs.isEmpty) return const [];
    final docs = await _fs.batchGet([
      for (final ref in refs) _txPath(ref.walletId, ref.id),
    ]);
    final byName = {for (final d in docs) d['name']: d};
    return [
      for (final ref in refs)
        if (byName['$spendeeDocuments/${_txPath(ref.walletId, ref.id)}']
            case final doc?)
          _transactionFrom(doc),
    ];
  }

  @override
  String newId() => _newId();

  @override
  Future<void> check(
    List<NewTransaction> transactions, {
    List<NewLabel> newLabels = const [],
  }) async {
    await _prepare(transactions, newLabels);
  }

  /// Validates [transactions] and resolves the USD rate per wallet currency.
  Future<Map<String, String>> _prepare(
    List<NewTransaction> transactions,
    List<NewLabel> newLabels,
  ) async {
    if (transactions.length > 400) {
      throw LedgerException(
        'batch_too_large',
        'At most 400 transactions can be created in one batch.',
      );
    }
    final writes =
        transactions.length +
        newLabels.length +
        transactions.fold(0, (n, tx) => n + tx.labelIds.length);
    if (writes > maxCommitWrites) {
      throw LedgerException(
        'batch_too_large',
        'The batch needs $writes writes (transactions, labels and label '
            'links); at most $maxCommitWrites fit in one commit.',
      );
    }
    final walletsById = {for (final w in await wallets()) w.id: w};
    _checkTransfers(transactions, walletsById);
    // `usdExchangeRate` is units of the currency per 1 USD; the web app
    // stores its reciprocal and divides the amount by it.
    final perUsd = <String, String>{};
    for (final tx in transactions) {
      final wallet = walletsById[tx.walletId];
      if (wallet == null) {
        throw LedgerException(
          'unknown_wallet',
          'Wallet ${tx.walletId} does not exist.',
        );
      }
      _requireWritable(wallet);
      perUsd[wallet.currency] ??= await _usdRate(wallet.currency);
    }
    return {for (final w in walletsById.values) w.id: ?perUsd[w.currency]};
  }

  /// Both legs of every transfer are in [transactions] and name each other,
  /// in two different wallets of the same currency, with opposite amounts,
  /// the same time, no category and no labels.
  static void _checkTransfers(
    List<NewTransaction> transactions,
    Map<String, LedgerWallet> walletsById,
  ) {
    final byRef = {for (final tx in transactions) tx.ref: tx};
    for (final tx in transactions) {
      if (!tx.isTransfer) {
        if (tx.categoryId == null) {
          throw LedgerException(
            'invalid_transaction',
            'Transaction ${tx.id} has no category.',
          );
        }
        continue;
      }
      final other = byRef[tx.linked];
      String? problem;
      if (other == null || other.linked != tx.ref) {
        problem = 'its other leg is not in the same batch';
      } else if (tx.walletId == other.walletId) {
        problem = 'both legs are in the same wallet';
      } else if (tx.amountMinor + other.amountMinor != 0 ||
          tx.amountMinor == 0) {
        problem = 'the legs do not have opposite amounts';
      } else if (tx.madeAt != other.madeAt) {
        problem = 'the legs have different times';
      } else if (tx.categoryId != null || tx.labelIds.isNotEmpty) {
        problem = 'a transfer has no category and no labels';
      } else {
        final from = walletsById[tx.walletId]?.currency;
        final to = walletsById[other.walletId]?.currency;
        if (from != null && to != null && from != to) {
          throw LedgerException(
            'currency_mismatch',
            'Transfers between wallets with different currencies '
                '($from, $to) are not supported.',
          );
        }
      }
      if (problem != null) {
        throw LedgerException(
          'invalid_transfer',
          'Transfer leg ${tx.id}: $problem.',
        );
      }
    }
  }

  @override
  Future<List<LedgerTransaction>> create(
    List<NewTransaction> transactions, {
    List<NewLabel> newLabels = const [],
  }) async {
    if (transactions.isEmpty) return const [];
    final rateByWallet = await _prepare(transactions, newLabels);
    // Like the web app: labels, transactions and the transactions' label
    // links in one commit (verified shapes: docs/research/spendee-api.md).
    final writes = <Map<String, Object?>>[
      for (final label in newLabels)
        {
          'update': {
            'name': '$spendeeDocuments/users/$_user/labels/${label.id}',
            'fields': encodeFields({
              'text': label.name,
              'path': {'user': _user, 'label': label.id},
              'modelVersion': 1,
            }),
          },
          'currentDocument': {'exists': false},
          'updateTransforms': [
            {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
          ],
        },
    ];
    final created = <LedgerTransaction>[];
    for (final tx in transactions) {
      final perUsd = rateByWallet[tx.walletId]!;
      final amount = formatMinor(tx.amountMinor);
      final linked = tx.linked;
      final fields = <String, Object?>{
        if (linked == null) ...{
          'type': 'regular',
          'category': tx.categoryId,
          if (tx.note != null && tx.note!.isNotEmpty) 'note': tx.note,
        } else ...{
          // Like the web app's `saveTransfer`: each leg points to the other;
          // no category, no `targetWallet` (only on recurring templates) and
          // the note is always written, empty if there is none.
          'type': 'transfer',
          'note': tx.note ?? '',
          'linkedTransactionPath': _txPath(linked.walletId, linked.id),
        },
        'amount': amount,
        'usdValue': {
          'exchangeRate': reciprocal(perUsd),
          'amount': divideMinor(tx.amountMinor, perUsd),
        },
        'madeAt': tx.madeAt.toUtc(),
        'madeAtTimezone': pragueTimeZone,
        'madeAtTimezoneOffset': tx.timezoneOffsetSeconds,
        'path': {'user': _user, 'wallet': tx.walletId, 'transaction': tx.id},
        'author': _user,
        'modelVersion': 1,
      };
      writes.add({
        'update': {
          'name': '$spendeeDocuments/${_txPath(tx.walletId, tx.id)}',
          'fields': encodeFields(fields),
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
        ],
      });
      for (final labelId in tx.labelIds.toSet()) {
        final linkId = _newId();
        writes.add({
          'update': {
            'name':
                '$spendeeDocuments/${_txPath(tx.walletId, tx.id)}'
                '/transactionLabels/$linkId',
            'fields': encodeFields({
              'label': labelId,
              'author': _user,
              'path': {
                'user': _user,
                'wallet': tx.walletId,
                'transaction': tx.id,
                'transactionLabel': linkId,
              },
              'modelVersion': 1,
            }),
          },
          'currentDocument': {'exists': false},
          'updateTransforms': [
            {'fieldPath': 'createdAt', 'setToServerValue': 'REQUEST_TIME'},
          ],
        });
      }
      created.add(
        LedgerTransaction(
          id: tx.id,
          walletId: tx.walletId,
          type: linked == null ? 'regular' : 'transfer',
          linked: linked,
          categoryId: tx.categoryId,
          amount: amount,
          madeAt: tx.madeAt.toUtc(),
          timezoneOffsetSeconds: tx.timezoneOffsetSeconds,
          note: tx.note,
          modelVersion: 1,
        ),
      );
    }
    await _fs.commit(writes);
    return created;
  }

  @override
  Future<void> delete(List<TransactionRef> refs) async {
    if (refs.isEmpty) return;
    final walletsById = {for (final w in await wallets()) w.id: w};
    for (final ref in refs) {
      final wallet = walletsById[ref.walletId];
      if (wallet == null) {
        throw LedgerException(
          'unknown_wallet',
          'Wallet ${ref.walletId} does not exist.',
        );
      }
      _requireWritable(wallet);
    }
    // Firestore does not delete subcollections with their parent, so the
    // label links are deleted explicitly, in the same commit.
    final links = <String>[
      for (final ref in refs)
        for (final doc in await _fs.list(
          '${_txPath(ref.walletId, ref.id)}/transactionLabels',
        ))
          doc['name']! as String,
    ];
    if (refs.length + links.length > maxCommitWrites) {
      throw LedgerException(
        'batch_too_large',
        'Deleting needs ${refs.length + links.length} writes (transactions '
            'and label links); at most $maxCommitWrites fit in one commit.',
      );
    }
    // The transaction itself: a plain delete, like the web app. Spendee
    // itself records deletions in users/{u}/deletedDocuments. Firestore
    // answers 403 (not 404) when a document is already gone.
    await _fs.commit([
      for (final name in links) {'delete': name},
      for (final ref in refs)
        {
          'delete': '$spendeeDocuments/${_txPath(ref.walletId, ref.id)}',
          'currentDocument': {'exists': true},
        },
    ]);
  }

  String _txPath(String walletId, String id) =>
      'users/$_user/wallets/$walletId/transactions/$id';

  Future<String> _usdRate(String currency) async {
    final doc = await _fs.get('currencies/$currency');
    final rate = doc == null
        ? null
        : decodeFields(doc['fields'])['usdExchangeRate'];
    if (rate == null) {
      throw LedgerException(
        'unknown_currency',
        'No USD exchange rate found for $currency.',
      );
    }
    return normalizeDecimal('$rate');
  }

  static void _requireWritable(LedgerWallet wallet) {
    if (!wallet.writable) {
      throw LedgerException(
        'wallet_read_only',
        'Wallet "${wallet.name}" (${wallet.type}, ${wallet.status}) does not '
            'accept changes.',
      );
    }
  }

  static Map<String, Object?> _fieldFilter(
    String field,
    String op,
    Object value,
  ) => {
    'fieldFilter': {
      'field': {'fieldPath': field},
      'op': op,
      'value': encodeValue(value),
    },
  };
}

String _idOf(Map<String, Object?> doc) =>
    (doc['name'] as String).split('/').last;

LedgerWallet _walletFrom(Map<String, Object?> doc) {
  final f = decodeFields(doc['fields']);
  return LedgerWallet(
    id: _idOf(doc),
    name: f['name'] as String? ?? '',
    currency: f['currency'] as String? ?? 'CZK',
    type: f['type'] as String? ?? 'cash',
    status: f['status'] as String? ?? 'active',
  );
}

LedgerLabel _labelFrom(Map<String, Object?> doc) => LedgerLabel(
  id: _idOf(doc),
  name: decodeFields(doc['fields'])['text'] as String? ?? '',
);

LedgerCategory _categoryFrom(Map<String, Object?> doc) {
  final f = decodeFields(doc['fields']);
  final image = f['image'];
  return LedgerCategory(
    id: _idOf(doc),
    name: f['name'] as String? ?? '',
    type: f['type'] as String? ?? 'expense',
    state: f['state'] as String? ?? 'active',
    color: f['color'] as String?,
    image: image is int ? image : int.tryParse('${image ?? ''}'),
  );
}

LedgerTransaction _transactionFrom(Map<String, Object?> doc) {
  final f = decodeFields(doc['fields']);
  final path = f['path'];
  final madeAt =
      f['madeAt'] as DateTime? ?? DateTime.fromMillisecondsSinceEpoch(0);
  final walletId = path is Map ? path['wallet'] as String? : null;
  return LedgerTransaction(
    linked: _linkedFrom(f['linkedTransactionPath']),
    id: _idOf(doc),
    walletId:
        walletId ?? (doc['name'] as String).split('/').reversed.elementAt(2),
    type: f['type'] as String? ?? 'regular',
    categoryId: f['category'] as String?,
    amount: normalizeDecimal('${f['amount'] ?? '0'}'),
    madeAt: madeAt,
    timezoneOffsetSeconds:
        f['madeAtTimezoneOffset'] as int? ?? pragueOffsetSeconds(madeAt),
    note: f['note'] as String?,
    modelVersion: f['modelVersion'] as int?,
  );
}

/// The transaction a `linkedTransactionPath`
/// (`users/{u}/wallets/{w}/transactions/{t}`) names, `null` if absent or of
/// another shape.
TransactionRef? _linkedFrom(Object? path) {
  if (path is! String) return null;
  final parts = path.split('/');
  if (parts.length != 6 ||
      parts[0] != 'users' ||
      parts[2] != 'wallets' ||
      parts[4] != 'transactions' ||
      parts.any((p) => p.isEmpty)) {
    return null;
  }
  return TransactionRef(walletId: parts[3], id: parts[5]);
}

/// Firestore accepts at most 500 writes in one commit.
const maxCommitWrites = 500;

final _random = Random.secure();

/// A random UUID v4, as Spendee uses for document ids.
String uuidV4() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}
