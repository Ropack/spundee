/// Schema of the Trading 212 store (ADR-0020). Version in
/// `PRAGMA user_version`; to change it, append a step to
/// [investMigrations], never edit a released one.
library;

/// Data columns per table, in order (besides the bookkeeping columns
/// `id`, `matchKey`, `apiKey`, `csvKey`, `csvId`, `createdAt`, `updatedAt`).
const tradeColumns = [
  'apiOrderId',
  'side',
  'fillType',
  'orderType',
  'ticker',
  'isin',
  'name',
  'quantity',
  'price',
  'instrumentCurrency',
  'accountCurrency',
  'fxRate',
  'netValue',
  'realisedPnl',
  'filledAt',
];

const dividendColumns = [
  'type',
  'ticker',
  'isin',
  'name',
  'quantity',
  'grossPerShare',
  'instrumentCurrency',
  'amount',
  'currency',
  'amountInEuro',
  'withholdingTax',
  'withholdingTaxCurrency',
  'paidAt',
];

const transactionColumns = ['type', 'amount', 'currency', 'time'];

const _bookkeeping = '''
  id TEXT PRIMARY KEY,
  matchKey TEXT NOT NULL,
  apiKey TEXT,
  csvKey TEXT,
  csvId TEXT,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL''';

/// A table constraint, so it comes after the columns.
const _keyCheck = 'CHECK (apiKey IS NOT NULL OR csvKey IS NOT NULL)';

String _indexes(String table) =>
    '''
CREATE UNIQUE INDEX ${table}_api ON $table(apiKey) WHERE apiKey IS NOT NULL;
CREATE UNIQUE INDEX ${table}_csv ON $table(csvKey) WHERE csvKey IS NOT NULL;
CREATE INDEX ${table}_match ON $table(matchKey);
CREATE INDEX ${table}_csv_id ON $table(csvId) WHERE csvId IS NOT NULL;
''';

/// Migration steps; step `i` brings the schema from version `i` to `i + 1`.
final investMigrations = <String>[
  '''
CREATE TABLE raw_items (
  source TEXT NOT NULL CHECK (source IN ('api', 'csv')),
  kind TEXT NOT NULL CHECK (kind IN ('trade', 'dividend', 'transaction')),
  key TEXT NOT NULL,
  json TEXT NOT NULL,
  firstSeenAt TEXT NOT NULL,
  lastSeenAt TEXT NOT NULL,
  PRIMARY KEY (source, kind, key)
);

CREATE TABLE trades (
$_bookkeeping,
  apiOrderId TEXT,
  side TEXT NOT NULL CHECK (side IN ('BUY', 'SELL')),
  fillType TEXT NOT NULL,
  orderType TEXT,
  ticker TEXT,
  isin TEXT NOT NULL,
  name TEXT,
  quantity TEXT NOT NULL,
  price TEXT,
  instrumentCurrency TEXT,
  accountCurrency TEXT,
  fxRate TEXT,
  netValue TEXT,
  realisedPnl TEXT,
  filledAt TEXT NOT NULL,
  $_keyCheck
);
${_indexes('trades')}
CREATE INDEX trades_order ON trades(apiOrderId) WHERE apiOrderId IS NOT NULL;
CREATE INDEX trades_time ON trades(filledAt);

CREATE TABLE trade_charges (
  tradeId TEXT NOT NULL REFERENCES trades(id),
  source TEXT NOT NULL CHECK (source IN ('api', 'csv')),
  position INTEGER NOT NULL,
  name TEXT NOT NULL,
  amount TEXT NOT NULL,
  currency TEXT,
  PRIMARY KEY (tradeId, source, position)
);

CREATE TABLE dividends (
$_bookkeeping,
  type TEXT,
  ticker TEXT,
  isin TEXT NOT NULL,
  name TEXT,
  quantity TEXT NOT NULL,
  grossPerShare TEXT,
  instrumentCurrency TEXT,
  amount TEXT NOT NULL,
  currency TEXT,
  amountInEuro TEXT,
  withholdingTax TEXT,
  withholdingTaxCurrency TEXT,
  paidAt TEXT NOT NULL,
  $_keyCheck
);
${_indexes('dividends')}
CREATE INDEX dividends_time ON dividends(paidAt);

CREATE TABLE cash_transactions (
$_bookkeeping,
  type TEXT NOT NULL,
  amount TEXT NOT NULL,
  currency TEXT,
  time TEXT NOT NULL,
  $_keyCheck
);
${_indexes('cash_transactions')}
CREATE INDEX cash_transactions_time ON cash_transactions(time);

CREATE TABLE sync_state (
  kind TEXT PRIMARY KEY CHECK (kind IN ('trade', 'dividend', 'transaction')),
  lastSyncAt TEXT,
  lastFullSyncAt TEXT
);

CREATE TABLE csv_imports (
  id INTEGER PRIMARY KEY,
  importedAt TEXT NOT NULL,
  fileName TEXT NOT NULL,
  rows INTEGER NOT NULL,
  imported INTEGER NOT NULL,
  matched INTEGER NOT NULL,
  skipped INTEGER NOT NULL
);
''',
  // v2: a sync that started and did not finish forces a full walk next
  // time, so an interrupted incremental sync cannot leave a gap.
  'ALTER TABLE sync_state ADD COLUMN syncStartedAt TEXT;',
];
