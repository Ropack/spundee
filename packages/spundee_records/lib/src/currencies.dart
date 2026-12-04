/// Minor units of ISO 4217 currencies (ADR-0018, ADR-0019).
library;

/// Currencies whose minor unit is not 1/100: 0 decimals (for example JPY,
/// KRW) or 3 decimals (for example KWD). Every other code has 2 decimals.
const _minorDigits = <String, int>{
  'BIF': 0,
  'CLP': 0,
  'DJF': 0,
  'GNF': 0,
  'ISK': 0,
  'JPY': 0,
  'KMF': 0,
  'KRW': 0,
  'PYG': 0,
  'RWF': 0,
  'UGX': 0,
  'UYI': 0,
  'VND': 0,
  'VUV': 0,
  'XAF': 0,
  'XOF': 0,
  'XPF': 0,
  'BHD': 3,
  'IQD': 3,
  'JOD': 3,
  'KWD': 3,
  'LYD': 3,
  'OMR': 3,
  'TND': 3,
};

/// How many decimals the minor unit of [currency] has (ISO 4217).
int currencyMinorDigits(String currency) => _minorDigits[currency] ?? 2;
