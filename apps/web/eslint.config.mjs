import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import reactHooks from "eslint-plugin-react-hooks";

// Migrated from .eslintrc.json ("extends": "next/core-web-vitals").
// Next 16's bundled react-hooks v6 rules (set-state-in-effect, refs) flag
// 14 pre-existing effect patterns as errors; they are kept as warnings for
// now so the upgrade does not force business-logic refactors. Tracked as
// follow-up tech debt in the upgrade report.
const eslintConfig = defineConfig([
  ...nextVitals,
  {
    plugins: { "react-hooks": reactHooks },
    rules: {
      "react-hooks/set-state-in-effect": "warn",
      "react-hooks/refs": "warn",
    },
  },
  globalIgnores([
    ".next/**",
    "out/**",
    "build/**",
    "standalone/**",
    "next-env.d.ts",
  ]),
]);

export default eslintConfig;
