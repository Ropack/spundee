// Czech number, date and currency formats. The values arrive as exact decimal text and are
// formatted as text, so no digit is lost in a floating point number.

const locale = 'cs-CZ';

const dateTime = new Intl.DateTimeFormat(locale, {
  dateStyle: 'medium',
  timeStyle: 'short',
  timeZone: 'Europe/Prague',
});

const quantity = new Intl.NumberFormat(locale, { maximumFractionDigits: 10 });

/** What a missing value shows. */
export const none = '—';

export const formatTime = (utc: string): string => dateTime.format(new Date(utc));

export const formatQuantity = (value: string): string => quantity.format(value as `${number}`);

/** An amount of money, with at least two and at most `maximumFractionDigits` decimals. */
export function formatMoney(
  value: string | null,
  currency: string | null,
  maximumFractionDigits = 2,
): string {
  if (value === null) {
    return none;
  }

  const digits = { minimumFractionDigits: 2, maximumFractionDigits };
  // Intl takes any three letters (GBX for pence too) and throws on anything else.
  if (currency !== null && /^[A-Za-z]{3}$/.test(currency)) {
    const money = new Intl.NumberFormat(locale, { style: 'currency', currency, ...digits });
    return money.format(value as `${number}`);
  }

  const number = new Intl.NumberFormat(locale, digits).format(value as `${number}`);
  return currency === null ? number : `${number} ${currency}`;
}

export const formatPrice = (value: string | null, currency: string | null): string =>
  formatMoney(value, currency, 6);
