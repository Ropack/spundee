import {
  Alert,
  AppShell,
  Burger,
  Button,
  Center,
  Group,
  Loader,
  NavLink,
  Text,
} from '@mantine/core';
import { useDisclosure, useMediaQuery } from '@mantine/hooks';
import { useQuery } from '@tanstack/react-query';
import { Link, Outlet, useLocation } from '@tanstack/react-router';
import { type User, userQuery, useSignOut } from '../auth/user';
import { SignIn } from './SignIn';

/** Screens in the navigation. Each new screen adds its line here and its route in `router.tsx`. */
const screens = [
  { to: '/', label: 'Overview', ownerOnly: false },
  { to: '/trades', label: 'Trades', ownerOnly: true },
] as const;

/** The frame of every page. Signed-out visitors get the sign-in instead of navigation and page. */
export function Shell() {
  const user = useQuery(userQuery);
  const [menuOpened, menu] = useDisclosure();
  // From the breakpoint "sm" up, where the navigation is always open.
  const wide = useMediaQuery('(min-width: 48em)', false, { getInitialValueInEffect: false });
  const { pathname } = useLocation();
  const signedIn = Boolean(user.data);

  return (
    <AppShell
      header={{ height: 56 }}
      navbar={{
        width: 220,
        breakpoint: 'sm',
        collapsed: { mobile: !menuOpened || !signedIn, desktop: !signedIn },
      }}
      padding="md"
    >
      <AppShell.Header>
        <Group h="100%" px="md" justify="space-between" wrap="nowrap">
          <Group gap="sm" wrap="nowrap" flex="none">
            {signedIn && (
              <Burger
                opened={menuOpened}
                onClick={menu.toggle}
                hiddenFrom="sm"
                size="sm"
                aria-label="Navigation"
                aria-expanded={menuOpened}
              />
            )}
            <Text fw={600}>Spundee</Text>
          </Group>
          {user.data && <Account user={user.data} />}
        </Group>
      </AppShell.Header>

      {signedIn && (
        // Closed, it is only moved off the screen; inert takes its links out of the tab order.
        <AppShell.Navbar p="xs" aria-label="Screens" inert={!wide && !menuOpened}>
          {screens
            .filter(({ ownerOnly }) => !ownerOnly || user.data?.isOwner)
            .map(({ to, label }) => (
              <NavLink
                key={to}
                renderRoot={(props) => <Link to={to} {...props} />}
                label={label}
                active={pathname === to}
                onClick={menu.close}
              />
            ))}
        </AppShell.Navbar>
      )}

      <AppShell.Main>
        {user.isPending ? (
          <Center mih="50dvh">
            <Loader aria-label="Loading" />
          </Center>
        ) : user.data ? (
          <Outlet />
        ) : user.isError ? (
          <Alert color="red" title="The server does not answer">
            <Button variant="default" size="xs" onClick={() => void user.refetch()}>
              Try again
            </Button>
          </Alert>
        ) : (
          <SignIn />
        )}
      </AppShell.Main>
    </AppShell>
  );
}

function Account({ user }: { user: User }) {
  const signOut = useSignOut();

  return (
    <Group gap="sm" wrap="nowrap" miw={0}>
      <Text size="sm" truncate title={user.email ?? undefined}>
        {user.name ?? user.email}
      </Text>
      <Button
        {...(signOut.isError ? { color: 'red' } : { variant: 'default' })}
        size="xs"
        flex="none"
        loading={signOut.isPending}
        onClick={() => {
          signOut.mutate();
        }}
      >
        {signOut.isError ? 'Sign-out failed, try again' : 'Sign out'}
      </Button>
    </Group>
  );
}
