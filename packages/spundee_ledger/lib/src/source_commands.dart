part of 'cli.dart';

/// The `source` command group: the payment source registry of the local
/// entry record store (ADR-0011, ADR-0018). These commands never talk to
/// Spendee and need no login; `--wallet` takes a Spendee wallet id as listed
/// by `ledger wallets`.
class _SourceCommands {
  _SourceCommands(this.store, this.location, this.clock, this.newId);

  final RecordStore store;
  final String location;
  final DateTime Function() clock;
  final String Function() newId;

  Future<Map<String, Object?>> run(List<String> args) {
    if (args.isEmpty) {
      throw _UsageException(
        'source needs a subcommand: list, add, update or retire.',
      );
    }
    final sub = args.removeAt(0);
    return switch (sub) {
      'list' => _list(args),
      'add' => _add(args),
      'update' => _update(args),
      'retire' => _retire(args),
      _ => throw _UsageException('Unknown source subcommand "$sub".'),
    };
  }

  // ---------------------------------------------------------------- commands

  Future<Map<String, Object?>> _list(List<String> args) async {
    final r =
        (ArgParser()
              ..addFlag('all', negatable: false)
              ..addOption('wallet'))
            .parse(args);
    LedgerCli._noRest(r);
    final wallet = r.option('wallet')?.trim();
    final sources = await _Sources.load(store);
    final shown = [
      for (final s in sources.byId.values)
        if (!s.isDeleted &&
            (r.flag('all') || s.isActive) &&
            (wallet == null || s.spendeeWalletId == wallet))
          s,
    ]..sort(_byNickname);
    return {
      'store': location,
      'wallet': ?wallet,
      'count': shown.length,
      'sources': [for (final s in shown) _render(s, sources)],
      'defaults': {
        for (final s in sources.byId.values)
          if (s.isActive &&
              s.walletDefault &&
              (wallet == null || s.spendeeWalletId == wallet))
            s.spendeeWalletId!: s.id,
      },
    };
  }

  Future<Map<String, Object?>> _add(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('nickname')
              ..addOption('kind', allowed: _kindCodes)
              ..addOption('funding')
              ..addFlag('joint', negatable: false)
              ..addOption('wallet')
              ..addOption('currency')
              ..addFlag('default', negatable: false)
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final nicknameText = r.option('nickname');
    final kindText = r.option('kind');
    if (nicknameText == null || kindText == null) {
      throw _UsageException('source add needs --nickname N and --kind K.');
    }
    final sources = await _Sources.load(store);
    final now = clock();
    final source = PaymentSource(
      id: newId(),
      createdAt: now,
      updatedAt: now,
      nickname: _nickname(nicknameText),
      kind: PaymentSourceKind.parse(kindText),
      fundingSourceId: _funding(r.option('funding'), sources)?.id,
      joint: r.flag('joint'),
      spendeeWalletId: _wallet(r.option('wallet')),
      currency: _currency(r.option('currency')),
      walletDefault: r.flag('default'),
    );
    _check(source, sources);
    final previous = _previousDefault(source, sources);
    final dryRun = r.flag('dry-run');
    if (!dryRun) {
      await _clearDefault(previous);
      await store.addPaymentSource(source);
    }
    final after = _Sources([...sources.byId.values, ?previous, source]);
    return {
      'dryRun': dryRun,
      'store': location,
      'source': _render(source, after),
      if (previous != null) 'previousDefault': _render(previous, after),
    };
  }

  Future<Map<String, Object?>> _update(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('source')
              ..addOption('nickname')
              ..addOption('kind', allowed: _kindCodes)
              ..addOption('funding')
              ..addFlag('no-funding', negatable: false)
              ..addOption('joint', allowed: const ['yes', 'no'])
              ..addOption('wallet')
              ..addFlag('no-wallet', negatable: false)
              ..addOption('currency')
              ..addFlag('no-currency', negatable: false)
              ..addOption('default', allowed: const ['yes', 'no'])
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    for (final (set, clear) in [
      ('funding', 'no-funding'),
      ('wallet', 'no-wallet'),
      ('currency', 'no-currency'),
    ]) {
      if (r.option(set) != null && r.flag(clear)) {
        throw _UsageException('Use either --$set or --$clear.');
      }
    }
    const changes = [
      'nickname',
      'kind',
      'funding',
      'joint',
      'wallet',
      'currency',
      'default',
    ];
    if (!changes.any((o) => r.option(o) != null) &&
        !['no-funding', 'no-wallet', 'no-currency'].any(r.flag)) {
      throw _UsageException(
        'source update needs at least one change: --nickname, --kind, '
        '--funding, --no-funding, --joint, --wallet, --no-wallet, '
        '--currency, --no-currency or --default.',
      );
    }
    final sources = await _Sources.load(store);
    final stored = _active(_selected(r, sources));
    final nickname = r.option('nickname');
    final kind = r.option('kind');
    final funding = r.option('funding');
    final joint = r.option('joint');
    final wallet = r.option('wallet');
    final currency = r.option('currency');
    final walletDefault = r.option('default');
    final changed = stored.copyWith(
      updatedAt: clock(),
      nickname: nickname == null ? null : _nickname(nickname),
      kind: kind == null ? null : PaymentSourceKind.parse(kind),
      fundingSourceId: funding != null
          ? () => _funding(funding, sources)!.id
          : r.flag('no-funding')
          ? () => null
          : null,
      joint: joint == null ? null : joint == 'yes',
      spendeeWalletId: wallet != null
          ? () => _wallet(wallet)
          : r.flag('no-wallet')
          ? () => null
          : null,
      currency: currency != null
          ? () => _currency(currency)
          : r.flag('no-currency')
          ? () => null
          : null,
      walletDefault: walletDefault == null ? null : walletDefault == 'yes',
    );
    _check(changed, sources);
    if (changed.kind != stored.kind) _checkStillFunds(changed, sources);
    final previous = _previousDefault(changed, sources);
    final dryRun = r.flag('dry-run');
    var updated = changed;
    if (!dryRun) {
      await _clearDefault(previous);
      updated = await store.updatePaymentSource(changed);
    }
    final after = _Sources([...sources.byId.values, ?previous, updated]);
    return {
      'dryRun': dryRun,
      'store': location,
      'before': _render(stored, sources),
      'source': _render(updated, after),
      if (previous != null) 'previousDefault': _render(previous, after),
    };
  }

  Future<Map<String, Object?>> _retire(List<String> args) async {
    final r =
        (ArgParser()
              ..addOption('source')
              ..addFlag('dry-run', negatable: false))
            .parse(args);
    LedgerCli._noRest(r);
    final sources = await _Sources.load(store);
    final stored = _active(_selected(r, sources));
    final cards = _cardsDrawingFrom(stored, sources);
    if (cards.isNotEmpty) {
      throw LedgerException(
        'payment_source_in_use',
        'Active cards draw from "${stored.nickname}"; retire them or change '
            'their --funding first.',
        details: [for (final c in cards) c.id],
      );
    }
    final now = clock();
    var retired = stored.copyWith(
      updatedAt: now,
      retiredAt: () => now,
      walletDefault: false,
    );
    final dryRun = r.flag('dry-run');
    if (!dryRun) retired = await store.updatePaymentSource(retired);
    final after = _Sources([...sources.byId.values, retired]);
    return {
      'dryRun': dryRun,
      'store': location,
      'source': _render(retired, after),
    };
  }

  // ----------------------------------------------------------------- helpers

  static final _kindCodes = [for (final k in PaymentSourceKind.values) k.code];

  static int _byNickname(PaymentSource a, PaymentSource b) {
    final c = a.nickname.toLowerCase().compareTo(b.nickname.toLowerCase());
    return c != 0 ? c : a.id.compareTo(b.id);
  }

  /// Six or more digits in a row (ignoring spaces and dashes) look like an
  /// account or card number, which the registry never holds.
  static final _numberLike = RegExp(r'\d{6,}');

  static const _maxNickname = 60;

  static String _nickname(String text) {
    final nickname = text.trim();
    if (nickname.isEmpty || nickname.length > _maxNickname) {
      throw LedgerException(
        'invalid_input',
        '--nickname must be 1 to $_maxNickname characters.',
      );
    }
    if (_numberLike.hasMatch(nickname.replaceAll(RegExp(r'[\s-]'), ''))) {
      throw LedgerException(
        'invalid_input',
        '--nickname looks like an account or card number; use a short name '
            'instead. The registry never stores account or card numbers.',
      );
    }
    return nickname;
  }

  static String? _wallet(String? text) {
    if (text == null) return null;
    final wallet = text.trim();
    if (wallet.isEmpty) {
      throw LedgerException(
        'invalid_input',
        '--wallet must be a Spendee wallet id; use --no-wallet to clear it.',
      );
    }
    return wallet;
  }

  static final _currencyCode = RegExp(r'^[A-Z]{3}$');

  static String? _currency(String? text) {
    if (text == null) return null;
    final code = text.trim().toUpperCase();
    if (!_currencyCode.hasMatch(code)) {
      throw LedgerException(
        'unknown_currency',
        '--currency must be an ISO 4217 code such as EUR.',
      );
    }
    return code;
  }

  /// The funding source named by [ref]: active, and a bank account or other
  /// source (a card draws from an account, never from a card or cash).
  static PaymentSource? _funding(String? ref, _Sources sources) {
    if (ref == null) return null;
    final funding = _active(sources.resolve(ref));
    if (funding.kind == PaymentSourceKind.card ||
        funding.kind == PaymentSourceKind.cash) {
      throw LedgerException(
        'invalid_funding_source',
        'A card draws from a bank account or other source, not from '
            '"${funding.nickname}" (${funding.kind.code}).',
      );
    }
    return funding;
  }

  static PaymentSource _active(PaymentSource s) {
    if (!s.isActive) {
      throw LedgerException(
        'payment_source_inactive',
        'Payment source "${s.nickname}" is retired or deleted.',
      );
    }
    return s;
  }

  static PaymentSource _selected(ArgResults r, _Sources sources) {
    final ref = r.option('source');
    if (ref == null) {
      throw _UsageException('Name the source with --source <id or nickname>.');
    }
    return sources.resolve(ref);
  }

  /// Registry rules on top of the store's own checks (ADR-0018).
  static void _check(PaymentSource s, _Sources sources) {
    if (s.fundingSourceId != null && s.kind != PaymentSourceKind.card) {
      throw LedgerException(
        'invalid_funding_source',
        'Only a card draws from another source; use --no-funding for a '
            '${s.kind.code}.',
      );
    }
    if (s.walletDefault && s.spendeeWalletId == null) {
      throw LedgerException(
        'invalid_input',
        'A wallet default needs --wallet <Spendee wallet id>.',
      );
    }
    final key = s.nickname.toLowerCase();
    final clash = sources.byId.values.where(
      (o) => o.id != s.id && o.isActive && o.nickname.toLowerCase() == key,
    );
    if (clash.isNotEmpty) {
      throw LedgerException(
        RecordStoreErrors.nicknameTaken,
        'An active payment source is already named "${clash.first.nickname}".',
      );
    }
  }

  /// A source that active cards draw from must stay a bank account or other.
  static void _checkStillFunds(PaymentSource s, _Sources sources) {
    if (s.kind != PaymentSourceKind.card && s.kind != PaymentSourceKind.cash) {
      return;
    }
    final cards = _cardsDrawingFrom(s, sources);
    if (cards.isNotEmpty) {
      throw LedgerException(
        'payment_source_in_use',
        'Active cards draw from "${s.nickname}", so it cannot become a '
            '${s.kind.code}.',
        details: [for (final c in cards) c.id],
      );
    }
  }

  static List<PaymentSource> _cardsDrawingFrom(
    PaymentSource s,
    _Sources sources,
  ) => [
    for (final o in sources.byId.values)
      if (o.isActive && o.fundingSourceId == s.id) o,
  ]..sort(_byNickname);

  /// The other active default of [s]'s wallet that [s] replaces, if any,
  /// as it is after the move (no longer the default).
  PaymentSource? _previousDefault(PaymentSource s, _Sources sources) => sources
      .byId
      .values
      .where((o) => clashesAsWalletDefault(s, o))
      .firstOrNull
      ?.copyWith(updatedAt: clock(), walletDefault: false);

  /// Moves the wallet default: the store allows one active default per
  /// wallet, so the previous one is cleared first.
  Future<void> _clearDefault(PaymentSource? previous) async {
    if (previous != null) await store.updatePaymentSource(previous);
  }

  /// One payment source in the CLI contract (see the package README).
  static Map<String, Object?> _render(PaymentSource s, _Sources sources) {
    final funding = sources.byId[s.fundingSourceId];
    return {
      'id': s.id,
      'nickname': s.nickname,
      'kind': s.kind.code,
      'funding': s.fundingSourceId == null
          ? null
          : {'id': s.fundingSourceId, 'nickname': ?funding?.nickname},
      'joint': s.joint,
      'wallet': s.spendeeWalletId,
      'walletDefault': s.walletDefault,
      'currency': s.currency,
      'active': s.isActive,
      'retiredAt': ?s.retiredAt?.toIso8601String(),
      'createdAt': s.createdAt.toIso8601String(),
      'updatedAt': s.updatedAt.toIso8601String(),
    };
  }
}
