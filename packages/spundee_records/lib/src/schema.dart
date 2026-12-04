/// SQLite schema of the entry record store (ADR-0011).
///
/// Plain SQL with `TEXT` and `INTEGER` types only, so the schema can move to
/// another SQL database. Timestamps are UTC ISO-8601 text with microseconds
/// (fixed width, so text order is time order); booleans are 0 or 1.
///
/// Each element of [schemaMigrations] moves the schema one version up. The
/// version is kept in `PRAGMA user_version`; never edit a released step, add
/// a new one instead.
library;

const schemaMigrations = <List<String>>[
  // Version 1: initial schema.
  [
    '''
CREATE TABLE payment_sources (
  id TEXT NOT NULL PRIMARY KEY,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
  deletedAt TEXT,
  nickname TEXT NOT NULL,
  kind TEXT NOT NULL
    CHECK (kind IN ('bank_account', 'card', 'cash', 'other')),
  fundingSourceId TEXT REFERENCES payment_sources (id),
  joint INTEGER NOT NULL CHECK (joint IN (0, 1)),
  spendeeWalletId TEXT,
  retiredAt TEXT
)''',
    '''
CREATE UNIQUE INDEX payment_sources_active_nickname
  ON payment_sources (nickname)
  WHERE deletedAt IS NULL AND retiredAt IS NULL''',
    '''
CREATE TABLE entries (
  id TEXT NOT NULL PRIMARY KEY,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
  deletedAt TEXT,
  status TEXT NOT NULL
    CHECK (status IN ('pending', 'committed', 'failed', 'undone')),
  spendeeUserId TEXT NOT NULL,
  batchId TEXT NOT NULL,
  spendeeWalletId TEXT NOT NULL,
  spendeeTransactionId TEXT NOT NULL,
  type TEXT NOT NULL CHECK (type IN ('expense', 'income')),
  amount INTEGER NOT NULL,
  currency TEXT NOT NULL,
  date TEXT NOT NULL,
  time TEXT,
  payee TEXT,
  note TEXT,
  spendeeCategoryId TEXT NOT NULL,
  categoryName TEXT,
  walletName TEXT,
  paymentSourceId TEXT REFERENCES payment_sources (id),
  jointOverride INTEGER CHECK (jointOverride IN (0, 1))
)''',
    'CREATE INDEX entries_batch ON entries (batchId)',
    'CREATE INDEX entries_date ON entries (date, time)',
    '''
CREATE UNIQUE INDEX entries_live_transaction
  ON entries (spendeeTransactionId)
  WHERE deletedAt IS NULL''',
    '''
CREATE TABLE attachments (
  id TEXT NOT NULL PRIMARY KEY,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
  deletedAt TEXT,
  sha256 TEXT NOT NULL UNIQUE,
  mediaType TEXT NOT NULL,
  sizeBytes INTEGER NOT NULL,
  originalName TEXT
)''',
    '''
CREATE TABLE entry_attachments (
  id TEXT NOT NULL PRIMARY KEY,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
  deletedAt TEXT,
  entryId TEXT NOT NULL REFERENCES entries (id),
  attachmentId TEXT NOT NULL REFERENCES attachments (id)
)''',
    '''
CREATE UNIQUE INDEX entry_attachments_live_pair
  ON entry_attachments (entryId, attachmentId)
  WHERE deletedAt IS NULL''',
    'CREATE INDEX entry_attachments_attachment ON entry_attachments (attachmentId)',
  ],
  // Version 2: payment source currency and wallet default (ADR-0018).
  [
    'ALTER TABLE payment_sources ADD COLUMN currency TEXT',
    '''
ALTER TABLE payment_sources ADD COLUMN walletDefault INTEGER NOT NULL
  DEFAULT 0 CHECK (walletDefault IN (0, 1))''',
    '''
CREATE UNIQUE INDEX payment_sources_wallet_default
  ON payment_sources (spendeeWalletId)
  WHERE walletDefault = 1 AND deletedAt IS NULL AND retiredAt IS NULL''',
  ],
];

/// The schema version this code writes.
final int schemaVersion = schemaMigrations.length;
