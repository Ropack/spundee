import { QueryCache, QueryClient } from '@tanstack/react-query';
import { ApiError } from './api/client';
import { userQuery } from './auth/user';

export function createQueryClient(): QueryClient {
  const queryClient = new QueryClient({
    queryCache: new QueryCache({
      onError: (error) => {
        // The session ended on the server: show the sign-in instead of an error.
        if (error instanceof ApiError && error.status === 401) {
          queryClient.setQueryData(userQuery.queryKey, null);
        }
      },
    }),
    defaultOptions: {
      queries: {
        // An answer with a client error stays the same on a retry.
        retry: (failures, error) =>
          failures < 2 && !(error instanceof ApiError && error.status < 500),
      },
    },
  });
  return queryClient;
}
