import { Badge, Card, Group, Stack, Table, Text } from '@mantine/core';
import { useMediaQuery } from '@mantine/hooks';
import { createColumnHelper, tableFeatures, useTable } from '@tanstack/react-table';
import type { components } from '../../api/schema';
import { formatMoney, formatPrice, formatQuantity, formatTime, none } from './format';

export type Trade = components['schemas']['TradeItem'];

const features = tableFeatures({});
const helper = createColumnHelper<typeof features, Trade>();

const columns = helper.columns([
  helper.accessor('filledAtUtc', {
    header: 'Date',
    cell: (c) => (
      <Text size="sm" style={{ whiteSpace: 'nowrap' }}>
        {formatTime(c.getValue())}
      </Text>
    ),
  }),
  helper.accessor('side', { header: 'Side', cell: (c) => <Side trade={c.row.original} /> }),
  helper.accessor('isin', {
    header: 'Instrument',
    cell: (c) => <Instrument trade={c.row.original} />,
  }),
  helper.accessor('quantity', { header: 'Quantity', cell: (c) => formatQuantity(c.getValue()) }),
  helper.accessor('price', {
    header: 'Price',
    cell: (c) => formatPrice(c.getValue(), c.row.original.instrumentCurrency),
  }),
  helper.accessor('netValue', {
    header: 'Value',
    cell: (c) => formatMoney(c.getValue(), c.row.original.accountCurrency),
  }),
  helper.accessor('realisedPnl', {
    header: 'Realised P/L',
    cell: (c) => formatMoney(c.getValue(), c.row.original.accountCurrency),
  }),
]);

const numeric = new Set(['quantity', 'price', 'netValue', 'realisedPnl']);

/** The trades of one page: a table, or a list of cards on a narrow screen. */
export function TradeList({ trades }: { trades: Trade[] }) {
  const narrow = useMediaQuery('(max-width: 61.99em)', false, { getInitialValueInEffect: false });
  return narrow ? <Cards trades={trades} /> : <Rows trades={trades} />;
}

function Rows({ trades }: { trades: Trade[] }) {
  const table = useTable({ features, columns, data: trades, getRowId: (trade) => trade.id });

  return (
    <Table.ScrollContainer minWidth={760}>
      <Table striped aria-label="Trades">
        <Table.Thead>
          {table.getHeaderGroups().map((group) => (
            <Table.Tr key={group.id}>
              {group.headers.map((header) => (
                <Table.Th key={header.id} ta={numeric.has(header.column.id) ? 'right' : 'left'}>
                  <table.FlexRender header={header} />
                </Table.Th>
              ))}
            </Table.Tr>
          ))}
        </Table.Thead>
        <Table.Tbody>
          {table.getRowModel().rows.map((row) => (
            <Table.Tr key={row.id}>
              {row.getAllCells().map((cell) => (
                <Table.Td key={cell.id} ta={numeric.has(cell.column.id) ? 'right' : 'left'}>
                  <table.FlexRender cell={cell} />
                </Table.Td>
              ))}
            </Table.Tr>
          ))}
        </Table.Tbody>
      </Table>
    </Table.ScrollContainer>
  );
}

function Cards({ trades }: { trades: Trade[] }) {
  return (
    <Stack gap="xs" component="ul" m={0} p={0} aria-label="Trades" style={{ listStyle: 'none' }}>
      {trades.map((trade) => (
        <li key={trade.id}>
          <Card withBorder padding="sm">
            <Group justify="space-between" wrap="nowrap" align="flex-start">
              <Side trade={trade} />
              <Text size="sm" c="dimmed">
                {formatTime(trade.filledAtUtc)}
              </Text>
            </Group>
            <Instrument trade={trade} />
            <Group justify="space-between" mt="xs" align="flex-end">
              <Text size="sm">
                {formatQuantity(trade.quantity)} ×{' '}
                {formatPrice(trade.price, trade.instrumentCurrency)}
              </Text>
              <Text fw={600}>{formatMoney(trade.netValue, trade.accountCurrency)}</Text>
            </Group>
            {trade.realisedPnl !== null && (
              <Text size="sm" c="dimmed" ta="right">
                Realised P/L {formatMoney(trade.realisedPnl, trade.accountCurrency)}
              </Text>
            )}
          </Card>
        </li>
      ))}
    </Stack>
  );
}

/** Buy or sell, and a mark on fills that are not ordinary trades (splits). */
function Side({ trade }: { trade: Trade }) {
  // A badge clips its text, so the table would squeeze two of them to "B…" and "S…".
  return (
    <Group gap={4} wrap="nowrap" w="max-content">
      <Badge variant="light" color={trade.side === 'BUY' ? 'teal' : 'orange'}>
        {trade.side === 'BUY' ? 'Buy' : 'Sell'}
      </Badge>
      {trade.fillType !== 'TRADE' && (
        <Badge variant="outline" color="gray">
          {trade.fillType === 'STOCK_SPLIT' ? 'Split' : trade.fillType.replaceAll('_', ' ')}
        </Badge>
      )}
    </Group>
  );
}

function Instrument({ trade }: { trade: Trade }) {
  return (
    <div>
      <Text size="sm">{trade.name ?? trade.ticker ?? none}</Text>
      <Text size="xs" c="dimmed">
        {trade.ticker === null ? trade.isin : `${trade.ticker} · ${trade.isin}`}
      </Text>
    </div>
  );
}
