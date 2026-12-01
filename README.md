# Unique Knitting Mills

Unique Knitting Mills uses Supabase for staff authentication and shared operational records. Follow the [Supabase setup guide](docs/supabase-setup.md) to configure a build.

## Getting started

Open the [GitHub Pages app](https://nikhilsourav347.github.io/KMMS/) in Safari or Chrome.

1. Sign in with the work account provided by your administrator. Select the login matching your staff role.
2. In the Admin **Profile**, add staff accounts and register each machine with its machine number and DIA. Machine type and other specifications are optional.
3. Sign out and use **Manager Login**. Use the ON/OFF cards for daily machine status. Admins and Managers can select a date cell in **Machine Schedule** to book or cancel that date. A Night production entry uses the date its shift starts.
4. Open **Reports** to generate a Job-wise, Date and Shift-wise, or Date Range report. Check cumulative production and remaining balance before generating the PDF. Enable **Show Day and Night Shift Breakdown** in Job-wise reports when you need separate shift quantities.
5. Use the system back button or the page’s back arrow to return to the dashboard. Refreshing the browser verifies the stored Supabase session.

Administrators can monitor jobs and production without editing either. Removing a machine with history archives its registration, preserves prior records, and frees up its machine number for a new registration.

## Run and build

Use Flutter 3.38.6 or newer, an Android SDK for Android builds, and Chrome for local web development. On Windows without Developer Mode, set `$env:FLUTTER_WINDOWS = 'false'` first.

```powershell
flutter pub get
flutter analyze
flutter test
flutter run -d chrome --web-port 8080 --dart-define-from-file=config.local.json
flutter run -d <android-device-id> --dart-define-from-file=config.local.json
$env:UKM_TEST_SIGNING = '1'
flutter build apk --release --target-platform android-arm64 --dart-define-from-file=config.local.json
flutter build web --release --base-href /KMMS/ --pwa-strategy=none --dart-define-from-file=config.local.json
```

For Android distribution, unset `UKM_TEST_SIGNING` and configure the company signing key using `android/key.properties.example`. For hosting the web build at the root of a local server, use `--base-href /`.

GitHub Actions builds and deploys the site on pushes to `main`. Run **Deploy Flutter to GitHub Pages** from the Actions tab to redeploy manually.

## Project layout

- `lib/app/` contains startup, dashboard and platform back navigation.
- `lib/core/` contains Supabase sessions, profile verification, operational data access and Riverpod providers.
- `lib/features/` contains authentication, profiles, machines, scheduling, jobs, production and reporting.
- `test/` contains automated local workflow, navigation, mobile layout and report checks.
- `supabase/` contains cloud schema migrations, database tests, and the staff provisioning function.
