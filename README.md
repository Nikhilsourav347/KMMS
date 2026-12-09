# KMMS · Knitting Machine Management System

A Flutter and Supabase web app for managing knitting operations, from machine availability and bookings to shift production and PDF reporting.

KMMS is a staff-only application. This repository documents how it works; it is not a public demo. This README contains no production records, sample records, credentials, or screenshots.

## How it works

| Workflow | What staff can do |
| --- | --- |
| Machine status | View daily running or stopped status. Managers can update status; administrators maintain the machine registry. |
| Program schedule | View and manage machine bookings by date and diameter (DIA). |
| Job entry | Record a knitting job with one or more program lines, each with its own DIA, design, and ordered quantity. |
| Production entry | Record production by job, program, date, and shift. For a night shift, use the date it starts. |
| Reports | Preview job-wise, date-and-shift, or date-range reports before generating PDFs. Reports support job and DIA filtering. Job-wise reports default to All Dates and let staff select a specific production date. |

Admins manage staff access and machines. Managers handle day-to-day jobs and production. Both roles have a staff inbox for operational updates.

## Architecture

- **Flutter / Dart** for the interface, **Riverpod** for state, and `pdf` / `printing` for reporting.
- **Supabase** for PostgreSQL, email/password authentication, Realtime updates, and scheduled machine status resets. Database policies and role checks enforce staff access.
- A server-side Edge Function provisions staff accounts after checking the caller's active Admin role.
- **GitHub Actions** builds the web app and deploys it to GitHub Pages.

| Path | Purpose |
| --- | --- |
| `lib/app/` | App startup, session restoration, and navigation |
| `lib/core/` | Domain models, backend integration, and state management |
| `lib/features/` | Staff screens and report generation |
| `supabase/` | Database migrations, SQL tests, and staff provisioning function |
| `test/` | Flutter tests for workflows, navigation, authentication, and reports |
| `docs/supabase-setup.md` | Backend configuration and deployment instructions |

Machine status updates carry a revision so older events do not overwrite newer state. Report previews and PDFs share the same calculation model so both use the same quantities and filters.

## Local development

Use Flutter **3.38.6** to match the deployment workflow, and install Chrome for web development.

```powershell
flutter pub get
flutter analyze
flutter test
```

To run the app with a backend, use a **separate, non-production Supabase project**. Follow the [Supabase setup guide](docs/supabase-setup.md) to configure it and create the ignored `config.local.json` with `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`. Never commit service-role keys or database passwords.

```powershell
flutter run -d chrome --web-port 8080 --dart-define-from-file=config.local.json
```

Do not use the live database for test accounts, machine changes, bookings, or production-entry checks.

## Deployment

The [GitHub Pages workflow](.github/workflows/deploy-pages.yml) builds and publishes the Flutter web app under `/KMMS/` on pushes to `main`. Run analysis and tests before merging. Follow the [deployment guide](docs/supabase-setup.md#deploy-the-cloud-build) for configuration and Android build instructions.
