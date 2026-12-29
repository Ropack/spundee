import { Alert, Button, Paper, Stack, Text, Title } from '@mantine/core';
import { signInUrl } from '../auth/user';

/** Problems the server reports after a sign-in as `/?signin=<reason>`. */
const problems = new Map([
  ['denied', 'This Google account is not allowed to use Spundee.'],
  ['failed', 'The sign-in was cancelled or did not finish. Try again.'],
]);

export function SignIn() {
  const { pathname, search } = window.location;
  const problem = problems.get(new URLSearchParams(search).get('signin') ?? '');

  return (
    <Paper withBorder maw={380} mx="auto" mt="15dvh" p="xl">
      <Stack>
        <Title order={1} size="h3">
          Sign in to Spundee
        </Title>
        {problem && (
          <Alert color="red" role="alert">
            {problem}
          </Alert>
        )}
        <Text c="dimmed" size="sm">
          Only the accounts set up on this server can sign in.
        </Text>
        {/* A normal link: the sign-in leaves this page and comes back. */}
        <Button component="a" href={signInUrl({ pathname, search })}>
          Sign in with Google
        </Button>
      </Stack>
    </Paper>
  );
}
