import createClient from 'openapi-fetch';
import type { paths } from './schema';

/**
 * The server accepts the session cookie only with this header, which a cross-site form cannot
 * send (ADR-0023).
 */
const csrfHeader = { 'X-Spundee-Csrf': '1' };

/** The app API, typed from the server's OpenAPI document. The session cookie goes along by itself. */
export const api = createClient<paths>({
  baseUrl: window.location.origin,
  headers: csrfHeader,
  // Looked up on each call, so tests can replace it.
  fetch: (request) => fetch(request),
});

/** A request to the frontend-specific `/bff` endpoints, which the OpenAPI document leaves out. */
export function bffFetch(path: `/bff/${string}`, init?: RequestInit): Promise<Response> {
  return fetch(path, { ...init, headers: csrfHeader });
}

/** An answer of the server other than success. */
export class ApiError extends Error {
  readonly status: number;

  constructor(status: number) {
    super(`The server answered ${String(status)}.`);
    this.name = 'ApiError';
    this.status = status;
  }
}
