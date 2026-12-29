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
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'dividend', 'D1', '{"reference":"D1","type":"ORDINARY","amount":1.23,"amountInEuro":1.23,"currency":"EUR","grossAmountPerShare":0.7,"quantity":2,"paidOn":"2030-04-02T10:00:00.000Z","ticker":"FAKE1_US_EQ","tickerCurrency":"USD","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'dividend', 'D2', '{"reference":"D2","type":"ORDINARY","amount":0.1,"currency":"EUR","quantity":0.5,"paidOn":"2030-05-02T23:30:00-01:00","instrument":{"isin":"XS0000000004"}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '1002/2', '{"order":{"id":1002,"createdAt":"2030-03-05T15:00:01.000Z","currency":"USD","side":"SELL","status":"FILLED","type":"MARKET","quantity":-1.5,"ticker":"FAKE2_US_EQ","instrument":{"ticker":"FAKE2_US_EQ","isin":"XS0000000002","name":"Fake Corp","currency":"USD"}},"fill":{"id":2,"filledAt":"2030-03-05T15:00:01.000Z","price":100.5,"quantity":-1.5,"type":"TRADE","walletImpact":{"currency":"EUR","fxRate":0.92,"netValue":185.4,"realisedProfitLoss":0,"taxes":[{"name":"CURRENCY_CONVERSION_FEE","quantity":-0.28,"currency":"EUR","chargedAt":"2030-03-01T14:30:05.120Z"}]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '1998/198', '{"order":{"id":1998,"side":"BUY","ticker":"FAKE4","currency":"GBX","instrument":{"isin":"XS0000000004"}},"fill":{"id":198,"filledAt":"2030-04-01T08:00:00Z","quantity":3}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '1999/-', '{"order":{"id":1999,"side":"BUY","status":"CANCELLED"},"fill":null}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '2001/F-1', '{"order":{"id":"2001","createdAt":"2030-04-10T01:29:59+02:00","currency":"USD","side":"BUY","status":"FILLED","type":"MARKET","quantity":1234567.89,"ticker":"FAKE1_US_EQ","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}},"fill":{"id":"F-1","filledAt":"2030-04-10T01:29:59+02:00","price":123456789012345680000.0,"quantity":1234567.89,"type":"TRADE","walletImpact":{"currency":"EUR","fxRate":1e-7,"netValue":0.12345678901234568,"taxes":[{"name":"COMMISSION_TURNOVER","quantity":-1.5},{"name":"STAMP_DUTY","quantity":-3,"currency":"GBP"}]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '2001/F-2', '{"order":{"id":"2001","createdAt":"2030-04-10T01:30:00.123987+02:00","currency":"USD","side":"BUY","status":"FILLED","type":"MARKET","quantity":1e-7,"ticker":"FAKE1_US_EQ","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}},"fill":{"id":"F-2","filledAt":"2030-04-10T01:30:00.123987+02:00","price":100.0,"quantity":1e-7,"type":"TRADE","walletImpact":{"currency":"EUR","fxRate":1.0,"netValue":0.30000000000000004,"realisedProfitLoss":-0.0,"taxes":[{"name":"CURRENCY_CONVERSION_FEE","quantity":-0.28,"currency":"EUR","chargedAt":"2030-03-01T14:30:05.120Z"}]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '3001/301', '{"order":{"id":3001,"createdAt":"2030-05-20T00:00:00Z","currency":"USD","side":"SELL","status":"FILLED","type":"MARKET","quantity":-2,"ticker":"FAKE1_US_EQ","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}},"fill":{"id":301,"filledAt":"2030-05-20T00:00:00Z","price":100.5,"quantity":-2,"type":"STOCK_SPLIT","walletImpact":{"currency":"EUR","fxRate":0.92,"netValue":185.4,"realisedProfitLoss":0,"taxes":[]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '3002/302', '{"order":{"id":3002,"createdAt":"2030-05-20T00:00:00Z","currency":"USD","side":"BUY","status":"FILLED","type":"MARKET","quantity":20,"ticker":"FAKE1_US_EQ","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}},"fill":{"id":302,"filledAt":"2030-05-20T00:00:00Z","price":10.05,"quantity":20,"type":"STOCK_SPLIT","walletImpact":{"currency":"EUR","fxRate":0.92,"netValue":185.4,"realisedProfitLoss":0,"taxes":[]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'trade', '777/1', '{"order":{"id":777,"createdAt":"2030-03-01T14:30:05.120Z","currency":"USD","side":"BUY","status":"FILLED","type":"MARKET","quantity":2,"ticker":"FAKE1_US_EQ","instrument":{"ticker":"FAKE1_US_EQ","isin":"XS0000000001","name":"Fake Corp","currency":"USD"}},"fill":{"id":1,"filledAt":"2030-03-01T14:30:05.120Z","price":100.5,"quantity":2,"type":"TRADE","walletImpact":{"currency":"EUR","fxRate":0.92,"netValue":185.4,"realisedProfitLoss":0,"taxes":[{"name":"CURRENCY_CONVERSION_FEE","quantity":-0.28,"currency":"EUR","chargedAt":"2030-03-01T14:30:05.120Z"}]}}}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'transaction', 'BAD-1', '{"reference":"BAD-1","type":"DEPOSIT","amount":"not a number","currency":"EUR","dateTime":"2030-05-01T00:00:00Z"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'transaction', 'BAD-2', '{"reference":"BAD-2","type":"DEPOSIT","amount":1,"currency":"EUR","dateTime":"2030-05-01 00:00"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'transaction', 'INT-1', '{"reference":"INT-1","type":"INTEREST_ON_FREE_CASH","amount":0.05,"currency":"EUR","dateTime":"2030-04-04T01:00:00Z"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'transaction', 'W-1', '{"reference":"W-1","type":"WITHDRAW","amount":-50,"currency":"EUR","dateTime":"2030-04-20T09:00:00.000Z"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('api', 'transaction', 'X-OTHER-REF', '{"reference":"X-OTHER-REF","type":"DEPOSIT","amount":500,"currency":"EUR","dateTime":"2030-02-01T09:00:00.000Z"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'dividend', 'row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', '{"Action":"Dividend (Ordinary)","Time":"2030-04-02 10:00:00","ISIN":"XS0000000001","Ticker":"FAKE1","Name":"Fake Corp","Notes":"","ID":"","No. of shares":"2.0000000000","Price / share":"0.70","Currency (Price / share)":"USD","Exchange rate":"1.09","Result":"","Currency (Result)":"","Total":"1.23","Currency (Total)":"EUR","Withholding tax":"0.21","Currency (Withholding tax)":"USD","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'trade', 'id|limit sell|EOF1002', '{"Action":"Limit sell","Time":"2030-03-05 15:00:00","ISIN":"XS0000000002","Ticker":"FAKE2","Name":"Fake \"Two\" Inc","Notes":"","ID":"EOF1002","No. of shares":"1.5","Price / share":"20.00","Currency (Price / share)":"USD","Exchange rate":"1.09","Result":"3.10","Currency (Result)":"EUR","Total":"27.52","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"0.04","Currency (Currency conversion fee)":"EUR","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'trade', 'id|market buy|EOF1001', '{"Action":"Market buy","Time":"2030-03-01 14:30:05.120","ISIN":"XS0000000001","Ticker":"FAKE1","Name":"Fake Corp","Notes":"","ID":"EOF1001","No. of shares":"2.0000000000","Price / share":"100.50","Currency (Price / share)":"USD","Exchange rate":"1.08600","Result":"","Currency (Result)":"","Total":"185.40","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"0.28","Currency (Currency conversion fee)":"EUR","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|card debit|CARD-1', '{"Action":"Card debit","Time":"2030-04-03 12:00:00","ISIN":"","Ticker":"","Name":"","Notes":"","ID":"CARD-1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"-12.50","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"Fake Bakery","Merchant category":"RETAIL"}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|deposit|REF-T1', '{"Action":"Deposit","Time":"2030-02-01 09:00:00","ISIN":"","Ticker":"","Name":"","Notes":"Bank Transfer","ID":"REF-T1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"500.00","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO raw_items (source, kind, key, json, firstSeenAt, lastSeenAt) VALUES ('csv', 'transaction', 'id|interest on cash|INT-1', '{"Action":"Interest on cash","Time":"2030-04-04 01:00:00","ISIN":"","Ticker":"","Name":"","Notes":"","ID":"INT-1","No. of shares":"","Price / share":"","Currency (Price / share)":"","Exchange rate":"","Result":"","Currency (Result)":"","Total":"0.05","Currency (Total)":"EUR","Withholding tax":"","Currency (Withholding tax)":"","Currency conversion fee":"","Currency (Currency conversion fee)":"","Merchant name":"","Merchant category":""}', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('api:198', 'trade|XS0000000004|BUY|3|2030-04-01T08:00:00', '198', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '1998', 'BUY', 'TRADE', NULL, 'FAKE4', 'XS0000000004', NULL, '3', NULL, 'GBX', NULL, NULL, NULL, NULL, '2030-04-01T08:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('api:301', 'trade|XS0000000001|SELL|2|2030-05-20T00:00:00', '301', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '3001', 'SELL', 'STOCK_SPLIT', 'MARKET', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '2', '100.5', 'USD', 'EUR', '0.92', '185.4', '0', '2030-05-20T00:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('api:302', 'trade|XS0000000001|BUY|20|2030-05-20T00:00:00', '302', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '3002', 'BUY', 'STOCK_SPLIT', 'MARKET', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '20', '10.05', 'USD', 'EUR', '0.92', '185.4', '0', '2030-05-20T00:00:00.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('api:F-1', 'trade|XS0000000001|BUY|1234567.89|2030-04-09T23:29:59', 'F-1', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '2001', 'BUY', 'TRADE', 'MARKET', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '1234567.89', '123456789012345680000', 'USD', 'EUR', '0.0000001', '0.12345678901234568', NULL, '2030-04-09T23:29:59.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('api:F-2', 'trade|XS0000000001|BUY|0.0000001|2030-04-09T23:30:00', 'F-2', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '2001', 'BUY', 'TRADE', 'MARKET', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '0.0000001', '100', 'USD', 'EUR', '1', '0.30000000000000004', '0', '2030-04-09T23:30:00.123Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('csv:id|limit sell|EOF1002', 'trade|XS0000000002|SELL|1.5|2030-03-05T15:00:01', '2', 'id|limit sell|EOF1002', 'EOF1002', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '1002', 'SELL', 'TRADE', 'MARKET', 'FAKE2_US_EQ', 'XS0000000002', 'Fake Corp', '1.5', '100.5', 'USD', 'EUR', '0.92', '185.4', '0', '2030-03-05T15:00:01.000Z');
INSERT INTO trades (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, apiOrderId, side, fillType, orderType, ticker, isin, name, quantity, price, instrumentCurrency, accountCurrency, fxRate, netValue, realisedPnl, filledAt) VALUES ('csv:id|market buy|EOF1001', 'trade|XS0000000001|BUY|2|2030-03-01T14:30:05', '1', 'id|market buy|EOF1001', 'EOF1001', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', '777', 'BUY', 'TRADE', 'MARKET', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '2', '100.5', 'USD', 'EUR', '0.92', '185.4', '0', '2030-03-01T14:30:05.120Z');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('api:F-1', 'api', 0, 'COMMISSION_TURNOVER', '-1.5', NULL);
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('api:F-1', 'api', 1, 'STAMP_DUTY', '-3', 'GBP');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('api:F-2', 'api', 0, 'CURRENCY_CONVERSION_FEE', '-0.28', 'EUR');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|limit sell|EOF1002', 'api', 0, 'CURRENCY_CONVERSION_FEE', '-0.28', 'EUR');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|limit sell|EOF1002', 'csv', 0, 'CURRENCY_CONVERSION_FEE', '0.04', 'EUR');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|market buy|EOF1001', 'api', 0, 'CURRENCY_CONVERSION_FEE', '-0.28', 'EUR');
INSERT INTO trade_charges (tradeId, source, position, name, amount, currency) VALUES ('csv:id|market buy|EOF1001', 'csv', 0, 'CURRENCY_CONVERSION_FEE', '0.28', 'EUR');
INSERT INTO dividends (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, ticker, isin, name, quantity, grossPerShare, instrumentCurrency, amount, currency, amountInEuro, withholdingTax, withholdingTaxCurrency, paidAt) VALUES ('api:D2', 'dividend|XS0000000004|2030-05-03|0.5', 'D2', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'ORDINARY', NULL, 'XS0000000004', NULL, '0.5', NULL, NULL, '0.1', 'EUR', NULL, NULL, NULL, '2030-05-03T00:30:00.000Z');
INSERT INTO dividends (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, ticker, isin, name, quantity, grossPerShare, instrumentCurrency, amount, currency, amountInEuro, withholdingTax, withholdingTaxCurrency, paidAt) VALUES ('csv:row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', 'dividend|XS0000000001|2030-04-02|2', 'D1', 'row|dividend (ordinary)|2030-04-02 10:00:00|XS0000000001|2|1.23', NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'ORDINARY', 'FAKE1_US_EQ', 'XS0000000001', 'Fake Corp', '2', '0.7', 'USD', '1.23', 'EUR', '1.23', NULL, NULL, '2030-04-02T10:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('api:W-1', 'transaction|WITHDRAW|50|2030-04-20T09:00:00', 'W-1', NULL, NULL, '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'WITHDRAW', '-50', 'EUR', '2030-04-20T09:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|card debit|CARD-1', 'transaction|CARD_DEBIT|12.5|2030-04-03T12:00:00', NULL, 'id|card debit|CARD-1', 'CARD-1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'CARD_DEBIT', '-12.5', 'EUR', '2030-04-03T12:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|deposit|REF-T1', 'transaction|DEPOSIT|500|2030-02-01T09:00:00', 'X-OTHER-REF', 'id|deposit|REF-T1', 'REF-T1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'DEPOSIT', '500', 'EUR', '2030-02-01T09:00:00.000Z');
INSERT INTO cash_transactions (id, matchKey, apiKey, csvKey, csvId, createdAt, updatedAt, type, amount, currency, time) VALUES ('csv:id|interest on cash|INT-1', 'transaction|INTEREST_ON_FREE_CASH|0.05|2030-04-04T01:00:00', 'INT-1', 'id|interest on cash|INT-1', 'INT-1', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', 'INTEREST_ON_FREE_CASH', '0.05', 'EUR', '2030-04-04T01:00:00.000Z');
INSERT INTO sync_state (kind, lastSyncAt, lastFullSyncAt, syncStartedAt) VALUES ('dividend', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', NULL);
INSERT INTO sync_state (kind, lastSyncAt, lastFullSyncAt, syncStartedAt) VALUES ('trade', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', NULL);
INSERT INTO sync_state (kind, lastSyncAt, lastFullSyncAt, syncStartedAt) VALUES ('transaction', '2030-06-01T00:00:00.000Z', '2030-06-01T00:00:00.000Z', NULL);
INSERT INTO csv_imports (id, importedAt, fileName, rows, imported, matched, skipped) VALUES (1, '2030-06-01T00:00:00.000Z', 'a.csv', 7, 6, 0, 1);
