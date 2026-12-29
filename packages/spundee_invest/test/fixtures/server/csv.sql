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
  id TEXT PRIMARY KEY,
  matchKey TEXT NOT NULL,
  apiKey TEXT,
  csvKey TEXT,
  csvId TEXT,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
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
  CHECK (apiKey IS NOT NULL OR csvKey IS NOT NULL)
);
CREATE UNIQUE INDEX trades_api ON trades(apiKey) WHERE apiKey IS NOT NULL;
CREATE UNIQUE INDEX trades_csv ON trades(csvKey) WHERE csvKey IS NOT NULL;
CREATE INDEX trades_match ON trades(matchKey);
CREATE INDEX trades_csv_id ON trades(csvId) WHERE csvId IS NOT NULL;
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
  id TEXT PRIMARY KEY,
  matchKey TEXT NOT NULL,
  apiKey TEXT,
  csvKey TEXT,
  csvId TEXT,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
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
  CHECK (apiKey IS NOT NULL OR csvKey IS NOT NULL)
);
CREATE UNIQUE INDEX dividends_api ON dividends(apiKey) WHERE apiKey IS NOT NULL;
CREATE UNIQUE INDEX dividends_csv ON dividends(csvKey) WHERE csvKey IS NOT NULL;
CREATE INDEX dividends_match ON dividends(matchKey);
CREATE INDEX dividends_csv_id ON dividends(csvId) WHERE csvId IS NOT NULL;
CREATE INDEX dividends_time ON dividends(paidAt);
CREATE TABLE cash_transactions (
  id TEXT PRIMARY KEY,
  matchKey TEXT NOT NULL,
  apiKey TEXT,
  csvKey TEXT,
  csvId TEXT,
  createdAt TEXT NOT NULL,
  updatedAt TEXT NOT NULL,
  type TEXT NOT NULL,
  amount TEXT NOT NULL,
  currency TEXT,
  time TEXT NOT NULL,
  CHECK (apiKey IS NOT NULL OR csvKey IS NOT NULL)
);
CREATE UNIQUE INDEX cash_transactions_api ON cash_transactions(apiKey) WHERE apiKey IS NOT NULL;
CREATE UNIQUE INDEX cash_transactions_csv ON cash_transactions(csvKey) WHERE csvKey IS NOT NULL;
CREATE INDEX cash_transactions_match ON cash_transactions(matchKey);
CREATE INDEX cash_transactions_csv_id ON cash_transactions(csvId) WHERE csvId IS NOT NULL;
CREATE INDEX cash_transactions_time ON cash_transactions(time);
CREATE TABLE sync_state (
  kind TEXT PRIMARY KEY CHECK (kind IN ('trade', 'dividend', 'transaction')),
  lastSyncAt TEXT,
  lastFullSyncAt TEXT
, syncStartedAt TEXT);
CREATE TABLE csv_imports (
  id INTEGER PRIMARY KEY,
  importedAt TEXT NOT NULL,
  fileName TEXT NOT NULL,
  rows INTEGER NOT NULL,
  imported INTEGER NOT NULL,
  matched INTEGER NOT NULL,
  skipped INTEGER NOT NULL
);
PRAGMA user_version = 2;
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'dividend', 'row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', '{"Action":"Dividend (Ordinary)","Time":"2030-04-02 10:00:00","ISIN":"XS0000000001","Ticker":"FAKE1","Name":"Fake Corp","Notes":"","ID":"","No. of shares":"2.0000000000","Price / share":"0.70","Currency (Price / share)":"USD","Exchange rate":"1.09","Result":"","Currency (Result)":"","Total":"1.23","Currency (Total)":"EUR","Withholding tax":"0.21","Currency (Withholding tax)":"USD","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'trade', 'id|limit sell|EOF1002', '{"Action":"Limit sell","Time":"2030-03-05 15:00:00","ISIN":"XS0000000002","Ticker":"FAKE2","Name":"Fake \"Two\" Inc","Notes":"","ID":"EOF1002","No. of shares":"1.5","Price / share":"20.00","Currency (Price / share)":"USD","Exchange rate":"1.09","Result":"3.10","Currency (Result)":"EUR","Total":"27.52","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"0.04","Currency (Currency conversion fee)":"EUR","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'trade', 'id|market buy|EOF1001', '{"Action":"Market buy","Time":"2030-03-01 14:30:05.120","ISIN":"XS0000000001","Ticker":"FAKE1","Name":"Fake Corp","Notes":"","ID":"EOF1001","No. of shares":"2.0000000000","Price / share":"100.50","Currency (Price / share)":"USD","Exchange rate":"1.08600","Result":"","Currency (Result)":"","Total":"185.40","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"0.28","Currency (Currency conversion fee)":"EUR","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|card debit|CARD-1', '{"Action":"Card debit","Time":"2030-04-03 12:00:00","ISIN":"","Ticker":"","Name":"","Notes":"","ID":"CARD-1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"-12.50","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"Fake Bakery","Merchant category":"RETAIL"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|deposit|REF-T1', '{"Action":"Deposit","Time":"2030-02-01 09:00:00","ISIN":"","Ticker":"","Name":"","Notes":"Bank Transfer","ID":"REF-T1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"500.00","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|interest on cash|INT-1', '{"Action":"Interest on cash","Time":"2030-04-04 01:00:00","ISIN":"","Ticker":"","Name":"","Notes":"","ID":"INT-1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"0.05","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('csv:id|limit sell|EOF1002', 'trade|XS0000000002|SELL|1.5|2030-03-05T15:00:00', NULL, 'id|limit sell|EOF1002', 'EOF1002', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', NULL, 'SELL', 'TRADE', 'LIMIT', 'FAKE2', 'XS0000000002', 'Fake "Two" Inc', '1.5', '20', 'USD', 'EUR', '1.09', '27.52', '3.1', '2030-03-05T15:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('csv:id|market buy|EOF1001', 'trade|XS0000000001|BUY|2|2030-03-01T14:30:05', NULL, 'id|market buy|EOF1001', 'EOF1001', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', NULL, 'BUY', 'TRADE', 'MARKET', 'FAKE1', 'XS0000000001', 'Fake Corp', '2', '100.5', 'USD', 'EUR', '1.086', '185.4', NULL, '2030-03-01T14:30:05.120Z');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|limit sell|EOF1002', 'csv', 0, 'CURRENCY_CONVERSION_FEE', '0.04', 'EUR');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|market buy|EOF1001', 'csv', 0, 'CURRENCY_CONVERSION_FEE', '0.28', 'EUR');
INSERT INTO dividends (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, ticker, isin, name, quantity, grossPerShare, instrumentCurrency, amount, currency, amountInEuro, withholdingTax, withholdingTaxCurrency, paidAt) VALUES ('csv:row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', 'dividend|XS0000000001|2030-04-02|2', NULL, 'row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'ORDINARY', 'FAKE1', 'XS0000000001', 'Fake Corp', '2', '0.7', 'USD', '1.23', 'EUR', NULL, '0.21', 'USD', '2030-04-02T10:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|card debit|CARD-1', 'transaction|CARD_DEBIT|12.5|2030-04-03T12:00:00', NULL, 'id|card debit|CARD-1', 'CARD-1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'CARD_DEBIT', '-12.5', 'EUR', '2030-04-03T12:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|deposit|REF-T1', 'transaction|DEPOSIT|500|2030-02-01T09:00:00', NULL, 'id|deposit|REF-T1', 'REF-T1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'DEPOSIT', '500', 'EUR', '2030-02-01T09:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|interest on cash|INT-1', 'transaction|INTEREST_ON_FREE_CASH|0.05|2030-04-04T01:00:00', NULL, 'id|interest on cash|INT-1', 'INT-1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'INTEREST_ON_FREE_CASH', '0.05', 'EUR', '2030-04-04T01:00:00.000Z');
INSERT INTO csv_imports (id, importedAt, fileName, rows, imported, matched, skipped) VALUES (1, '2030-06-01T00:00:00.000Z', 'a.csv', 7, 6, 0, 1);
