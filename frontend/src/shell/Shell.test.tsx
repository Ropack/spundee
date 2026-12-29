import { render, screen } from '@testing-library/react';
import { userEvent } from '@testing-library/user-event';
import { createMemoryHistory } from '@tanstack/react-router';
import { expect, it } from 'vitest';
import { App } from '../App';
import { createQueryClient } from '../queryClient';
import { createAppRouter } from '../router';
import { empty, fakeServer, json } from '../test/server';

const user = { name: 'Test Owner', email: 'owner@example.com', isOwner: true };

function renderApp(path = '/') {
  window.history.replaceState(null, '', path);
  render(
    <App
      queryClient={createQueryClient()}
      router={createAppRouter(createMemoryHistory({ initialEntries: [path] }))}
    />,
  );
}

it('shows only the sign-in when signed out', async () => {
  fakeServer({ 'GET /bff/user': empty(401) });
  renderApp('/?year=2030');

  const link = await screen.findByRole('link', { name: 'Sign in with Google' });

  expect(link.getAttribute('href')).toBe('/bff/login?returnUrl=%2F%3Fyear%3D2030');
  expect(screen.queryByRole('navigation')).toBeNull();
  expect(screen.queryByRole('heading', { name: 'Overview' })).toBeNull();
});

it.each([
  ['denied', /not allowed/],
  ['failed', /did not finish/],
])('explains a sign-in that was %s', async (reason, text) => {
  fakeServer({ 'GET /bff/user': empty(401) });
  renderApp(`/?signin=${reason}`);

  expect((await screen.findByRole('alert')).textContent).toMatch(text);
  expect(screen.getByRole('link', { name: /Sign in/ }).getAttribute('href')).toBe(
    '/bff/login?returnUrl=%2F',
  );
});

it('shows the page and the user when signed in, and signs out with the CSRF header', async () => {
  const sent = fakeServer({ 'GET /bff/user': json(user), 'POST /bff/logout': empty(204) });
  renderApp();

  await screen.findByRole('heading', { name: 'Overview' });
  expect(screen.getByText('Test Owner')).toBeTruthy();
  await userEvent.click(screen.getByRole('button', { name: 'Sign out' }));

  await screen.findByRole('link', { name: 'Sign in with Google' });
  expect(sent.map((r) => `${r.method} ${r.path}`)).toEqual(['GET /bff/user', 'POST /bff/logout']);
  expect(sent.every((r) => r.headers.get('X-Spundee-Csrf') === '1')).toBe(true);
});

it('stays signed in and says so when the sign-out fails', async () => {
  fakeServer({ 'GET /bff/user': json(user), 'POST /bff/logout': empty(500) });
  renderApp();

  await userEvent.click(await screen.findByRole('button', { name: 'Sign out' }));

  await screen.findByRole('button', { name: /Sign-out failed/ });
  expect(screen.queryByRole('link', { name: 'Sign in with Google' })).toBeNull();
});

it('keeps the closed phone menu out of reach', async () => {
  fakeServer({ 'GET /bff/user': json(user) });
  renderApp();

  const burger = await screen.findByLabelText('Navigation');
  const menu = screen.getByLabelText('Screens');
  expect(burger.getAttribute('aria-expanded')).toBe('false');
  expect(menu.hasAttribute('inert')).toBe(true);

  await userEvent.click(burger);

  expect(burger.getAttribute('aria-expanded')).toBe('true');
  expect(menu.hasAttribute('inert')).toBe(false);
});

it('says that a page does not exist', async () => {
  fakeServer({ 'GET /bff/user': json(user) });
  renderApp('/nothing-here');

  await screen.findByRole('heading', { name: 'Page not found' });
});
