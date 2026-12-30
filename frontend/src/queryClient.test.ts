import { expect, it } from 'vitest';
import { api, ApiError } from './api/client';
import { userQuery } from './auth/user';
import { createQueryClient } from './queryClient';
import { empty, fakeServer } from './test/server';

it('sends the CSRF header to the API and treats a 401 as signed out', async () => {
  const sent = fakeServer({ 'GET /api/me': empty(401) });
  const queryClient = createQueryClient();
  queryClient.setQueryData(userQuery.queryKey, { name: 'A', email: null, isOwner: false });

  const request = queryClient.query({
    queryKey: ['me'],
    queryFn: async () => {
      const { data, response } = await api.GET('/api/me');
      if (!data) {
        throw new ApiError(response.status);
      }
      return data;
    },
  });

  await expect(request).rejects.toThrow(ApiError);
  expect(sent[0]?.headers.get('X-Spundee-Csrf')).toBe('1');
  expect(queryClient.getQueryData(userQuery.queryKey)).toBeNull();
});
