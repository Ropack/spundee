/** The filters and the page of the Trades screen, as the URL holds them. */
export interface TradesSearch {
  year?: number | undefined;
  /** Part of an ISIN, ticker or name. */
  q?: string | undefined;
  side?: 'BUY' | 'SELL' | undefined;
  page?: number | undefined;
}

/** The longest search the server accepts. */
export const maxSearchLength = 100;

/**
 * Drops what the server would refuse, so an edited address still shows the screen. Every key is
 * returned: the router lays the result over the address's own values, so a left-out key would
 * keep its invalid one.
 */
export function parseTradesSearch(raw: Record<string, unknown>): TradesSearch {
  const { year, q, side, page } = raw;
  // The router reads "123" in an address as a number.
  const text = typeof q === 'number' ? String(q) : typeof q === 'string' ? q.trim() : '';
  return {
    year: isWhole(year, 2000, 9998) ? year : undefined,
    q: text.slice(0, maxSearchLength).trim() || undefined,
    side: side === 'BUY' || side === 'SELL' ? side : undefined,
    page: isWhole(page, 2, 1_000_000) ? page : undefined,
  };
}

function isWhole(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;
}
