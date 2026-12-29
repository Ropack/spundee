import react from '@vitejs/plugin-react';
import { defineConfig } from 'vitest/config';

// The server with the made-up sign-in, or another one (see frontend/README.md).
const server = process.env.SPUNDEE_SERVER ?? 'http://localhost:5081';

export default defineConfig({
  plugins: [react()],
  build: {
    // The server's web root: its build and publish take the frontend along (ADR-0028).
    outDir: '../server/src/Spundee.Server/wwwroot',
    emptyOutDir: true,
  },
  server: {
    port: 5173,
    strictPort: true,
    // The browser sees one origin, as in production. The Host header stays localhost:5173.
    proxy: Object.fromEntries(
      ['/api', '/bff', '/connect', '/signin-google', '/.well-known'].map((path) => [path, server]),
    ),
  },
  test: {
    environment: 'jsdom',
    environmentOptions: { jsdom: { url: 'https://localhost/' } },
    setupFiles: 'src/test/setup.ts',
    restoreMocks: true,
    unstubGlobals: true,
  },
});
