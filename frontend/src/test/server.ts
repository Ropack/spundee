import { vi } from 'vitest';

export interface SentRequest {
  method: string;
  path: string;
  headers: Headers;
}

type Answer = Response | (() => Response);

/** Replaces `fetch` with fixed answers per `METHOD /path` and records what was sent. */
export function fakeServer(answers: Record<string, Answer>): SentRequest[] {
  const sent: SentRequest[] = [];
  vi.stubGlobal('fetch', (input: RequestInfo | URL, init?: RequestInit) => {
    const request = new Request(
      input instanceof Request ? input : new URL(input, window.location.origin),
      // jsdom's abort signals are not the ones Node's Request accepts.
      { ...init, signal: null },
    );
    const path = new URL(request.url).pathname;
    sent.push({ method: request.method, path, headers: request.headers });
    const answer = answers[`${request.method} ${path}`];
    if (!answer) {
      return Promise.reject(new Error(`Unexpected request: ${request.method} ${path}`));
    }
    return Promise.resolve(typeof answer === 'function' ? answer() : answer.clone());
  });
  return sent;
}

export const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });

export const empty = (status: number) => new Response(null, { status });
