import { queryOptions, useMutation, useQueryClient } from '@tanstack/react-query';
import { ApiError, bffFetch } from '../api/client';

/** The answer of `/bff/user` (`WebUser` in the server's `BffEndpoints.cs`). */
export interface User {
  name: string | null;
  email: string | null;
  /** True for the account that may see the investments. */
  isOwner: boolean;
}

/** The signed-in user, or null when nobody is signed in. */
export const userQuery = queryOptions({
  queryKey: ['user'],
  queryFn: async ({ signal }): Promise<User | null> => {
    const response = await bffFetch('/bff/user', { signal });
    if (response.status === 401) {
      return null;
    }
    if (!response.ok) {
      throw new ApiError(response.status);
    }
    return (await response.json()) as User;
  },
  staleTime: 60_000,
});

/** Ends the session on the server and forgets everything that was loaded in it. */
export function useSignOut() {
  const queryClient = useQueryClient();
  return useMutation({
    mutationFn: async () => {
      const response = await bffFetch('/bff/logout', { method: 'POST' });
      // 401: the session had already ended.
      if (!response.ok && response.status !== 401) {
        throw new ApiError(response.status);
      }
    },
    onSuccess: () => {
      queryClient.removeQueries({ predicate: (query) => query.queryKey[0] !== 'user' });
      queryClient.setQueryData(userQuery.queryKey, null);
    },
  });
}

/** The address that starts the sign-in and comes back to the current page. */
export function signInUrl(location: { pathname: string; search: string }): string {
  const search = new URLSearchParams(location.search);
  search.delete('signin');
  const query = search.toString();
  const returnUrl = location.pathname + (query ? `?${query}` : '');
  return `/bff/login?${new URLSearchParams({ returnUrl }).toString()}`;
}
