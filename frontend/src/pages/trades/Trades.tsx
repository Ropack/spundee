import {
  Alert,
  Button,
  Center,
  Group,
  Loader,
  NativeSelect,
  Pagination,
  Stack,
  Table,
  Text,
  TextInput,
  Title,
} from '@mantine/core';
import { keepPreviousData, useQuery } from '@tanstack/react-query';
import { getRouteApi } from '@tanstack/react-router';
import { useEffect, useRef, useState } from 'react';
import { api, ApiError } from '../../api/client';
import type { components } from '../../api/schema';
import { userQuery } from '../../auth/user';
import { formatMoney, none } from './format';
import { maxSearchLength, parseTradesSearch, type TradesSearch } from './search';
import { TradeList } from './TradeList';

type TradePage = components['schemas']['TradePage'];

const route = getRouteApi('/trades');

export function Trades() {
  // The shell renders pages for a signed-in user only.
  const user = useQuery(userQuery);
  return user.data?.isOwner ? <OwnerTrades /> : <OwnerOnly />;
}

function OwnerOnly() {
  return <Alert color="yellow" title="Only the owner can see the trades" />;
}

function OwnerTrades() {
  const search = route.useSearch();
  const navigate = route.useNavigate();

  const trades = useQuery({
    queryKey: ['trades', search],
    queryFn: async (): Promise<TradePage> => {
      const { year, q, side, page } = search;
      const { data, response } = await api.GET('/api/invest/trades', {
        params: {
          query: {
            ...(year !== undefined && { year }),
            ...(q !== undefined && { search: q }),
            ...(side !== undefined && { side }),
            ...(page !== undefined && { page }),
          },
        },
      });
      if (!data) {
        throw new ApiError(response.status);
      }
      return data;
    },
    // The old page stays while the next one loads.
    placeholderData: keepPreviousData,
  });

  /** Changes filters; any change of them starts on the first page again. */
  const filter = (change: Partial<Record<keyof TradesSearch, string | number | undefined>>) => {
    void navigate({
      search: (previous) => parseTradesSearch({ ...previous, page: undefined, ...change }),
      replace: true,
    });
  };

  return (
    <Stack>
      <Title order={1} size="h3">
        Trades
      </Title>
      <Filters search={search} years={trades.data?.years ?? []} onChange={filter} />
      {trades.isError ? (
        <Failure error={trades.error} retry={() => void trades.refetch()} />
      ) : !trades.data ? (
        <Center mih="30dvh">
          <Loader aria-label="Loading trades" />
        </Center>
      ) : (
        <Result
          page={trades.data}
          filtered={Boolean(search.year ?? search.q ?? search.side)}
          onPage={(page) => {
            void navigate({ search: (previous) => parseTradesSearch({ ...previous, page }) });
          }}
        />
      )}
    </Stack>
  );
}

function Filters({
  search,
  years,
  onChange,
}: {
  search: TradesSearch;
  years: number[];
  onChange: (change: Partial<Record<keyof TradesSearch, string | number | undefined>>) => void;
}) {
  const { q, year, side } = search;
  const [draft, setDraft] = useState(q ?? '');
  const [shown, setShown] = useState(q);
  const timer = useRef<ReturnType<typeof setTimeout>>(undefined);

  // The address changed, for example with the back button: the field follows it.
  if (q !== shown) {
    setShown(q);
    if ((q ?? '') !== draft.trim()) {
      setDraft(q ?? '');
    }
  }
  // What was typed for another address is not sent any more.
  useEffect(
    () => () => {
      clearTimeout(timer.current);
    },
    [q],
  );

  const options = year !== undefined && !years.includes(year) ? [year, ...years] : years;

  return (
    <Group align="flex-end" grow preventGrowOverflow={false}>
      <NativeSelect
        label="Year"
        value={year === undefined ? '' : String(year)}
        data={[{ value: '', label: 'All years' }, ...options.map(String)]}
        onChange={(event) => {
          const value = event.currentTarget.value;
          onChange({ year: value ? Number(value) : undefined });
        }}
      />
      <NativeSelect
        label="Side"
        value={side ?? ''}
        data={[
          { value: '', label: 'Buys and sells' },
          { value: 'BUY', label: 'Buys' },
          { value: 'SELL', label: 'Sells' },
        ]}
        onChange={(event) => {
          onChange({ side: event.currentTarget.value });
        }}
      />
      <TextInput
        label="ISIN, ticker or name"
        type="search"
        maxLength={maxSearchLength}
        value={draft}
        onChange={(event) => {
          const value = event.currentTarget.value;
          setDraft(value);
          clearTimeout(timer.current);
          timer.current = setTimeout(() => {
            onChange({ q: value });
          }, 300);
        }}
      />
    </Group>
  );
}

function Result({
  page,
  filtered,
  onPage,
}: {
  page: TradePage;
  filtered: boolean;
  onPage: (page: number) => void;
}) {
  if (page.totalCount === 0) {
    return (
      <Text c="dimmed">
        {filtered ? 'No trades match the filters.' : 'No trades have been imported yet.'}
      </Text>
    );
  }

  const pages = Math.ceil(page.totalCount / page.pageSize);

  return (
    <>
      <Totals page={page} />
      {page.items.length > 0 ? (
        <TradeList trades={page.items} />
      ) : (
        <Group>
          <Text c="dimmed">This page is empty.</Text>
          <Button
            variant="default"
            size="xs"
            onClick={() => {
              onPage(1);
            }}
          >
            First page
          </Button>
        </Group>
      )}
      {pages > 1 && (
        <Pagination
          total={pages}
          value={page.page}
          onChange={onPage}
          size="sm"
          siblings={0}
          getItemProps={(number) => ({ 'aria-label': `Page ${String(number)}` })}
          getControlProps={(control) => ({ 'aria-label': `${control} page` })}
        />
      )}
    </>
  );
}

/** Sums over everything that matches the filters, not only the page. */
function Totals({ page }: { page: TradePage }) {
  const withoutValue = page.totals.reduce((sum, total) => sum + total.withoutNetValue, 0);

  return (
    <section aria-label="Totals">
      <Text size="sm" mb={4}>
        Fills found: {page.totalCount}
      </Text>
      {page.totals.length > 0 && (
        <Table.ScrollContainer minWidth={300}>
          <Table>
            <Table.Thead>
              <Table.Tr>
                <Table.Th>Total</Table.Th>
                <Table.Th ta="right">Trades</Table.Th>
                <Table.Th ta="right">Value</Table.Th>
                <Table.Th ta="right">Realised P/L</Table.Th>
              </Table.Tr>
            </Table.Thead>
            <Table.Tbody>
              {page.totals.map((total) => (
                <Table.Tr key={`${total.currency ?? ''} ${total.side}`}>
                  <Table.Td>
                    {total.side === 'BUY' ? 'Bought' : 'Sold'} ({total.currency ?? none})
                  </Table.Td>
                  <Table.Td ta="right">{total.count}</Table.Td>
                  <Table.Td ta="right">{formatMoney(total.netValue, total.currency)}</Table.Td>
                  <Table.Td ta="right">{formatMoney(total.realisedPnl, total.currency)}</Table.Td>
                </Table.Tr>
              ))}
            </Table.Tbody>
          </Table>
        </Table.ScrollContainer>
      )}
      {page.otherFillCount > 0 && (
        <Text size="xs" c="dimmed">
          Splits and other fills that are not trades, not counted in the totals:{' '}
          {page.otherFillCount}
        </Text>
      )}
      {withoutValue > 0 && (
        <Text size="xs" c="dimmed">
          Trades without a value, missing from the sums: {withoutValue}
        </Text>
      )}
    </section>
  );
}

function Failure({ error, retry }: { error: Error; retry: () => void }) {
  if (error instanceof ApiError && error.status === 403) {
    return <OwnerOnly />;
  }

  return (
    <Alert color="red" title="The trades could not be loaded">
      <Button variant="default" size="xs" onClick={retry}>
        Try again
      </Button>
    </Alert>
  );
}
