import 'dart:math';

import '../ledger.dart';
import '../local_time.dart';
import '../money.dart';
import 'firestore_values.dart';
import 'spendee_api.dart';

/// Name of the Firestore field holding the batch marker on transactions
/// created by this tool. Spendee ignores unknown fields.
const batchField = 'spundeeBatch';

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
  Future<LedgerAccount> account() async =>
      LedgerAccount(userId: _user, email: _fs.session.email);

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
  Future<List<LedgerTransaction>> batchTransactions(String batch) async {
    final result = <LedgerTransaction>[];
    for (final wallet in await wallets()) {
      final docs = await _fs.runQuery('users/$_user/wallets/${wallet.id}', {
        'from': [
          {'collectionId': 'transactions'},
        ],
        'where': _fieldFilter(batchField, 'EQUAL', batch),
      });
      result.addAll(docs.map(_transactionFrom));
    }
    result.sort((a, b) => a.madeAt.compareTo(b.madeAt));
    return result;
  }

  @override
  Future<List<LedgerTransaction>> create(
    List<NewTransaction> transactions, {
    required String batch,
  }) async {
    if (transactions.isEmpty) return const [];
    if (transactions.length > 400) {
      throw LedgerException(
        'batch_too_large',
        'At most 400 transactions can be created in one batch.',
      );
    }
    final walletsById = {for (final w in await wallets()) w.id: w};
    final rates = <String, String>{};
    final writes = <Map<String, Object?>>[];
    final created = <LedgerTransaction>[];
    for (final tx in transactions) {
      final wallet = walletsById[tx.walletId];
      if (wallet == null) {
        throw LedgerException(
          'unknown_wallet',
          'Wallet ${tx.walletId} does not exist.',
        );
      }
      _requireWritable(wallet);
      final rate = rates[wallet.currency] ??= await _usdRate(wallet.currency);
      final id = _newId();
      final amount = formatMinor(tx.amountMinor);
      final fields = <String, Object?>{
        'type': 'regular',
        'category': tx.categoryId,
        if (tx.note != null && tx.note!.isNotEmpty) 'note': tx.note,
        'amount': amount,
        'usdValue': {
          'exchangeRate': rate,
          'amount': multiplyMinor(tx.amountMinor, rate),
        },
        'madeAt': tx.madeAt.toUtc(),
        'madeAtTimezone': pragueTimeZone,
        'madeAtTimezoneOffset': tx.timezoneOffsetSeconds,
        'path': {'user': _user, 'wallet': wallet.id, 'transaction': id},
        'author': _user,
        'modelVersion': 1,
        batchField: batch,
      };
      writes.add({
        'update': {
          'name': '$spendeeDocuments/${_txPath(wallet.id, id)}',
          'fields': encodeFields(fields),
        },
        'currentDocument': {'exists': false},
        'updateTransforms': [
          {'fieldPath': 'updatedAt', 'setToServerValue': 'REQUEST_TIME'},
        ],
      });
      created.add(
        LedgerTransaction(
          id: id,
          walletId: wallet.id,
          type: 'regular',
          categoryId: tx.categoryId,
          amount: amount,
          madeAt: tx.madeAt.toUtc(),
          timezoneOffsetSeconds: tx.timezoneOffsetSeconds,
          note: tx.note,
          batch: batch,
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
    // Like the web app: a plain delete of the transaction document. Spendee
    // itself records deletions in users/{u}/deletedDocuments.
    await _fs.commit([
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
    batch: f[batchField] as String?,
  );
}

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
