/** The filters and the page of the Trades screen, as the URL holds them. */
export interface TradesSearch {
  year?: number;
  /** Part of an ISIN, ticker or name. */
  q?: string;
  side?: 'BUY' | 'SELL';
  page?: number;
}

/** Drops what the server would refuse, so an edited address still shows the screen. */
export function parseTradesSearch(raw: Record<string, unknown>): TradesSearch {
  const { year, q, side, page } = raw;
  // The router reads "123" in an address as a number.
  const text = typeof q === 'number' ? String(q) : typeof q === 'string' ? q.trim() : '';
  return {
    ...(isWhole(year, 2000, 9998) && { year }),
    ...(text && { q: text }),
    ...((side === 'BUY' || side === 'SELL') && { side }),
    ...(isWhole(page, 2, 1_000_000) && { page }),
  };
}

function isWhole(value: unknown, min: number, max: number): value is number {
  return typeof value === 'number' && Number.isInteger(value) && value >= min && value <= max;
}
