import { render, screen, waitFor, within } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createMemoryHistory } from '@tanstack/react-router';
import { expect, it, vi } from 'vitest';
import { App } from '../../App';
import { createQueryClient } from '../../queryClient';
import { createAppRouter } from '../../router';
import { empty, fakeServer, json } from '../../test/server';
import { formatMoney, formatPrice, formatQuantity, formatTime } from './format';
import { parseTradesSearch } from './search';

const owner = { name: 'Test Owner', email: 'owner@example.com', isOwner: true };

const trade = {
  id: 'api:1',
  filledAtUtc: '2030-01-31T14:05:00.000Z',
  side: 'BUY',
  fillType: 'TRADE',
  ticker: 'FAKE1',
  isin: 'XS0000000001',
  name: 'Acme Corp',
  quantity: '1.5',
  price: '1234.5',
  instrumentCurrency: 'USD',
  netValue: '42000.25',
  realisedPnl: null,
  accountCurrency: 'CZK',
};

const page = {
  items: [trade, { ...trade, id: 'api:2', side: 'SELL', fillType: 'STOCK_SPLIT' }],
  page: 1,
  pageSize: 50,
  totalCount: 120,
  totals: [
    {
      currency: 'CZK',
      side: 'BUY',
      count: 119,
      netValue: '1000000.5',
      realisedPnl: null,
      withoutNetValue: 0,
    },
  ],
  otherFillCount: 1,
  years: [2030, 2029],
};

/** Intl puts no-break spaces into numbers and dates. */
const plain = (text: string | null) => (text ?? '').replace(/\s/g, ' ');

function renderApp(path: string) {
  const history = createMemoryHistory({ initialEntries: [path] });
  render(<App queryClient={createQueryClient()} router={createAppRouter(history)} />);
  return history;
}

/** The fake server, and the query strings it was asked for. */
function serve(answer = json(page), user = owner) {
  const queries: string[] = [];
  const answers = { 'GET /bff/user': json(user), 'GET /api/invest/trades': answer };
  const sent = fakeServer(answers);
  const inner = globalThis.fetch;
  vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) => {
    if (input instanceof Request && input.url.includes('/api/invest/trades')) {
      queries.push(new URL(input.url).search);
    }
    return inner(input, init);
  });
  return { sent, queries };
}

it('formats the Czech way without losing digits', () => {
  expect(plain(formatTime('2030-01-31T23:30:00.000Z'))).toBe('1. 2. 2030 0:30');
  expect(plain(formatQuantity('1234567.0000001'))).toBe('1 234 567,0000001');
  expect(plain(formatMoney('12345678901234567.891', 'CZK'))).toBe('12 345 678 901 234 567,89 Kč');
  expect(plain(formatPrice('0.123456', 'USD'))).toBe('0,123456 US$');
  expect(plain(formatMoney('5', 'Points'))).toBe('5,00 Points');
  expect(formatMoney(null, 'CZK')).toBe('—');
});

it('ignores what the address must not hold', () => {
  expect(parseTradesSearch({ year: 2030, q: 123, side: 'SELL', page: 3 })).toEqual({
    year: 2030,
    q: '123',
    side: 'SELL',
    page: 3,
  });
  expect(parseTradesSearch({ year: 'x', q: '  ', side: 'HOLD', page: 1.5 })).toEqual({});
});

it.each(['side=x', 'year=1', 'year=abc', 'page=0', 'page=1.5', 'page=abc'])(
  'shows the screen for an address with %s, and does not send it',
  async (parameter) => {
    const { queries } = serve();
    renderApp(`/trades?${parameter}`);

    await screen.findByRole('table', { name: 'Trades' });
    expect(queries).toEqual(['']);
    expect(screen.getByLabelText<HTMLSelectElement>('Year').value).toBe('');
  },
);

it('cuts a search that is longer than the server accepts', async () => {
  const { queries } = serve();
  renderApp(`/trades?q=${'a'.repeat(150)}`);

  await screen.findByRole('table', { name: 'Trades' });
  expect(queries).toEqual([`?search=${'a'.repeat(100)}`]);
  expect(screen.getByLabelText<HTMLInputElement>('ISIN, ticker or name').maxLength).toBe(100);
});

it('shows the trades and the totals, and marks a split', async () => {
  serve();
  renderApp('/trades');

  const table = await screen.findByRole('table', { name: 'Trades' });
  expect(within(table).getAllByRole('row')).toHaveLength(3);
  expect(within(table).getByText('Split')).toBeTruthy();
  const totals = screen.getByRole('region', { name: 'Totals' });
  expect(plain(totals.textContent)).toContain('Fills found: 120');
  expect(plain(totals.textContent)).toContain('1 000 000,50 Kč');
  expect(screen.getByRole('link', { name: 'Trades' })).toBeTruthy();
});

it('asks the server for what the address says, also after a reload', async () => {
  const { queries } = serve();
  renderApp('/trades?year=2029&q=acme&side=BUY&page=2');

  await screen.findByRole('table', { name: 'Trades' });
  expect(queries).toEqual(['?year=2029&search=acme&side=BUY&page=2']);
  expect(screen.getByLabelText<HTMLSelectElement>('Year').value).toBe('2029');
  expect(screen.getByLabelText<HTMLSelectElement>('Side').value).toBe('BUY');
  expect(screen.getByLabelText<HTMLInputElement>('ISIN, ticker or name').value).toBe('acme');
});

it('puts filters and page into the address, and a filter goes back to page one', async () => {
  const { queries } = serve();
  const history = renderApp('/trades');
  await screen.findByRole('table', { name: 'Trades' });

  await userEvent.click(screen.getByRole('button', { name: 'Page 2' }));
  await waitFor(() => {
    expect(history.location.search).toBe('?page=2');
  });
  await userEvent.selectOptions(screen.getByLabelText('Year'), '2029');
  await waitFor(() => {
    expect(history.location.search).toBe('?year=2029');
  });
  await userEvent.type(screen.getByLabelText('ISIN, ticker or name'), 'acme');
  await waitFor(() => {
    expect(history.location.search).toBe('?year=2029&q=acme');
  });

  // One request for the typed word, not one for each letter.
  await waitFor(() => {
    expect(queries).toEqual(['', '?page=2', '?year=2029', '?year=2029&search=acme']);
  });
});

it('shows cards on a narrow screen', async () => {
  vi.spyOn(window, 'matchMedia').mockImplementation(
    (query) =>
      ({
        matches: query.includes('max-width'),
        media: query,
        addEventListener: () => undefined,
        removeEventListener: () => undefined,
      }) as unknown as MediaQueryList,
  );
  serve();
  renderApp('/trades');

  const list = await screen.findByRole('list', { name: 'Trades' });
  expect(within(list).getAllByRole('listitem')).toHaveLength(2);
  expect(screen.queryByRole('table', { name: 'Trades' })).toBeNull();
});

it('says so when no trade matches', async () => {
  serve(json({ ...page, items: [], totalCount: 0, totals: [], otherFillCount: 0 }));
  renderApp('/trades?side=SELL');

  await screen.findByText('No trades match the filters.');
});

it('offers the screen to the owner only', async () => {
  const { queries } = serve(empty(403), { ...owner, isOwner: false });
  renderApp('/trades');

  await screen.findByText('Only the owner can see the trades');
  expect(screen.queryByLabelText('Year')).toBeNull();
  expect(screen.queryByRole('heading', { name: 'Trades' })).toBeNull();
  expect(queries).toEqual([]);
  expect(screen.queryByRole('link', { name: 'Trades' })).toBeNull();
});
