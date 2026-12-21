# Unique Knitting Mills

KMMS tracks machine status, bookings, knitting jobs and shift production for Unique Knitting Mills. Staff use it to plan machine capacity, check production against ordered quantities and generate company PDFs. [Open the GitHub Pages app](https://nikhilsourav347.github.io/KMMS/)

## Staff workflows

- **Admin** manages staff accounts and the machine registry, views running status and job history, manages calendar bookings, generates reports, and monitors Operator Details.
- **Manager** updates running status, manages calendar bookings, enters jobs and production, generates reports, and manages operator accounts, assignments and production approvals. The shift date for Night production is the date the shift starts.
- **Operator** records rolls for assigned machines through Production Entry and submits them for Manager approval. Temporary accounts must change their initial password before accessing production.
- Both roles have an inbox. Supabase routes events by role and tracks which notifications each user has read.

- **Job-wise** starts with All Dates or Specific Date. Choose all jobs or one job and all DIAs or one DIA. Ongoing, completed and archived jobs are available. The preview and PDF group programs by DIA, and the job PDF can show separate Day and Night columns.
- **Date and Shift-wise** starts with the production date. Choose Day, Night or Both, then choose a job or All Jobs, and a DIA or All DIA. Select **Generate Report** to see the result.
- **Date Range** starts with From Date and To Date. In Job Number-wise mode, choose jobs and then DIAs. In DIA-wise mode, choose DIAs and jobs for separate DIA tables and daily PDF totals. Both modes support All Jobs and All DIA.

## Architecture

The Flutter/Dart client uses Riverpod to load operational data and refresh screens. Supabase provides PostgreSQL, email/password Auth, Realtime and Cron. A TypeScript Edge Function provisions staff accounts. The Dart `pdf` package builds branded reports, and `printing` provides preview and print support.

- `lib/app/` starts the app, restores sessions and routes staff to the modules their role can access.
- `lib/core/` defines the repository and providers. `supabase_backend.dart` handles auth, database calls and the session-scoped Realtime channel. `domain.dart` contains shift dates, quantity conversion and natural DIA ordering.
- `lib/features/` contains the feature screens. In `reports/`, `report_model.dart` builds shared row calculations and preview sections, while `pdf_report_layout.dart` and `pdf_report.dart` arrange and render the PDF.
- `supabase/` contains incremental migrations, SQL tests, the recovery template and `functions/ukm-create-account/`. `test/` contains Flutter workflow, navigation, auth and report tests.

On sign-in and session restore, `ukm_profile` checks the user's active staff profile. Choosing the wrong role at login signs the user out. PostgreSQL row-level security and role checks in write functions enforce access at the database. `ukm-create-account` verifies active staff permissions before provisioning accounts. Admin provisions staff, and Manager provisions operators. Approved roll production and its audited corrections update the existing official production entries and reports.

The app listens on a single Supabase Realtime channel for operational and inbox changes. Events refresh the affected Riverpod providers. Machine status updates carry a revision so the app can ignore stale events, and a reconnect reloads the current state.

## Data and database functions

- `auth.users` links to `profiles`. A party has many `jobs`, each job has one or more `job_programs`, and each program has its own DIA, design and ordered quantity. `production_entries` belong to a program and are keyed by production date and shift.
- `machines` link to `schedules` and status records. `daily_machine_status` holds current daily state, with older status/history tables supplying fallback data. `ukm_events` stores notifications, and `ukm_event_reads` tracks per-user read state.
- `ukm_jobs` and `ukm_program_totals` summarize current completion and production. `ukm_report_options` builds the linked job, DIA and production date choices.
- `ukm_save_job`, `ukm_production_sheet` and `ukm_save_production` validate job changes and load or save shift quantities. `ukm_report_selection` drives all three reports and uses the production entry date to calculate period output and balances through the selected end date.
- `ukm_machine_day` and `ukm_write_running` read and update daily status. `ukm_calendar` and `ukm_manage_booking` load, book and cancel machine dates. `ukm_inbox` and `ukm_mark_read` manage notification visibility and read state.
- Supabase Cron calls `ukm_reset_daily_machine_status` at **8:00 AM and 8:00 PM IST**. It stops running machines, preserves updates made after the scheduled cutoff and records one notification per reset. `ukm_reset_shift` handles rollover for the older shift-status model.

## Local setup and deployment

Install Flutter 3.38.6 or newer and Chrome for web development. Follow the [Supabase setup guide](docs/supabase-setup.md) to configure the project and create the ignored `config.local.json` with `SUPABASE_URL` and `SUPABASE_PUBLISHABLE_KEY`. Keep privileged keys on the server.

```powershell
flutter pub get
flutter analyze
flutter test
flutter run -d chrome --web-port 8080 --dart-define-from-file=config.local.json
```

GitHub Actions builds and deploys the Flutter web app to `/KMMS/` on pushes to `main`. Configure the two client values as Actions variables. For Android builds, install the Android SDK and follow the signing and build steps in the [deployment guide](docs/supabase-setup.md#deploy-the-cloud-build).
