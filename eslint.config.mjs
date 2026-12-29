import { defineConfig, globalIgnores } from "eslint/config";
import nextVitals from "eslint-config-next/core-web-vitals";
import nextTs from "eslint-config-next/typescript";
import prettier from "eslint-config-prettier";

const eslintConfig = defineConfig([
  ...nextVitals,
  ...nextTs,
  prettier,
  {
    // Choices are separate buttons (ChoiceButtons / ChoiceLinks), never a
    // sliding segmented control or tab strip.
    rules: {
      "no-restricted-imports": [
        "error",
        {
          paths: [
            {
              name: "@astryxdesign/core/SegmentedControl",
              message:
                "Use ChoiceButtons from @/components/staff/choice-buttons.",
            },
            {
              name: "@astryxdesign/core/TabList",
              message:
                "Use ChoiceButtons (or ChoiceLinks for route sections) from @/components/staff/choice-buttons.",
            },
            {
              name: "@astryxdesign/core/ToggleButtonGroup",
              message:
                "Use ChoiceButtons from @/components/staff/choice-buttons.",
            },
          ],
          patterns: [
            {
              group: ["**/segmented-tabs"],
              message:
                "Use ChoiceButtons from @/components/staff/choice-buttons.",
            },
          ],
        },
      ],
    },
  },
  // Override default ignores of eslint-config-next.
  globalIgnores([
    // Default ignores of eslint-config-next:
    ".next/**",
    ".next-*/**",
    "out/**",
    "build/**",
    "next-env.d.ts",
    "coverage/**",
    "playwright-report/**",
    "test-results/**",
    "blob-report/**",
    "src/themes/built/**",
    // Tauri desktop shell build output (Node sidecar + staged Next standalone).
    "src-tauri/**",
    // Local agent workspace (ledger, scratch scripts); never shipped.
    ".superpowers/**",
    "qr-menu-web/**",
  ]),
]);

export default eslintConfig;
