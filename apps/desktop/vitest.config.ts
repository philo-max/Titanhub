import { defineConfig } from 'vitest/config';

// Vitest 5 no longer excludes dist/ by default and cannot run the
// CommonJS-compiled test copies that `tsc` emits there. Tests run from
// TypeScript sources only.
export default defineConfig({
  test: {
    include: ['src/**/*.test.ts'],
    exclude: ['**/node_modules/**', 'dist/**'],
  },
});
