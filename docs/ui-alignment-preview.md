# UI alignment and Job-wise report preview

Preview: https://nikhilsourav347.github.io/KMMS-preview/

The preview uses `tool/operator_preview.dart` and disposable browser records. It does not open Supabase or modify company data. Use Manager `manager@example.invalid` / `LocalManager!2026`, or Admin `admin@example.invalid` / `LocalAdmin!2026`. Add sample Operators through Manager → Operator Management to obtain their temporary mobile credentials.

Login options now use equal responsive buttons. Operator Management uses four equal navigation cards: two columns on mobile and one row on wide screens. Operator production details and roll weights fit narrow screens, with the selected DIA highlighted in dark blue.

Job-wise Reports default to All Parties, All Jobs and All DIA. Specific parties, jobs, DIA and production dates use the existing report API, with unrestricted filters sent as null. The preview and PDF use the same report data and totals. Existing Date & Shift-wise Reports remain unchanged.

`.github/workflows/deploy-preview.yml` publishes only from `operator-final-improvements` in `Nikhilsourav347/KMMS-preview`. It cannot deploy the production repository. The production Pages workflow is unchanged.

Verification: Flutter widget layouts rendered at 320, 375, 390, 430, 768 and 1280 pixels in light and dark modes. Targeted tests cover authentication, filter combinations, dependent resets, Operator rolls and approvals, PDF generation, and both staff report entry points. Isolated PostgreSQL suites cover report quantities, completion balances, RLS, Operator approval corrections and automatic resets. Physical iPhone Safari remains a separate device check.
