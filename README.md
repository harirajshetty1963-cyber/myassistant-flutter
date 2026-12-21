# myassistant-flutter

The Android app for **MyAssistant**, a personal AI assistant you talk to.
It handles voice and chat with the assistant, calls on your behalf,
reminders and a calendar, documents, meetings, a shopping list, news,
Style Studio try-ons, and assistants for doctors, advocates and businesses.

It talks to the server in
[myassistant-backend](https://github.com/harirajshetty1963-cyber/myassistant-backend).


## Version

- **Version name:** `0.2.138` (`version:` in `pubspec.yaml`).
- **Build number (versionCode):** set by CI, not by `pubspec.yaml`. Each
  build reads the latest published number from the server
  (`GET /config` → `latestVersionCode`) and adds 1, so it always installs
  as an update. The `+179` in `pubspec.yaml` is only a local default.
- **Package id:** `com.myassistant.myassistant`
- **Flutter:** 3.47.5 (the version CI uses), Dart SDK `>=3.6.0 <4.0.0`

To find the version on a connected phone:

```bash
adb shell dumpsys package com.myassistant.myassistant | grep -m2 "versionCode\|versionName"
```

## What's inside

| Path | What it holds |
|---|---|
| `lib/main.dart` | Entry point. |
| `lib/shell/` | The app frame: the Home · Hub · Chats · You tabs and the mic dock. |
| `lib/screens/` | Full pages (Hub, You, calendar, reminders, documents, Style Studio…). |
| `lib/features/` | One folder per feature (assistant, home, shopping, calendar, price compare, wallet…). |
| `lib/ai/` | Live voice and the model connections. |
| `lib/services/` | API client, notifications, auth and other shared services. |
| `lib/design/`, `lib/theme/`, `lib/widgets/` | The design system (tokens, shared widgets, motion). See [docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md). |
| `lib/models/`, `lib/core/` | Data shapes and core helpers. |
| `android/` | The Android project, including the home-screen widgets (Kotlin). |
| `test/`, `integration_test/` | Unit and widget tests, and on-device tests. |
| `tool/` | Build, run and distribution scripts (`build_apk.sh`, `dev_run.sh`…). |
| `third_party/` | A patched copy of `firebase_ai`. |
| `docs/` | Design system and product readiness notes. |

## Requirements

- Flutter 3.47.5 (`flutter --version`)
- Java 17
- Android SDK with `adb`, and an Android phone with USB debugging on
- Access to the team Bitwarden organization, for the dev secrets
- For a local backend as well: Node.js 22 and Docker (see the backend's README)

## Install and run

The quickest path sets up the app **and** the backend. It is the same
`setup.sh` in both repositories:

```bash
git clone https://github.com/harirajshetty1963-cyber/myassistant-flutter.git
cd myassistant-flutter
./setup.sh            # full setup, then backend + app running on the phone
./setup.sh --no-run   # set everything up, start nothing
./setup.sh --help     # all options
```

`setup.sh` **backs up and discards local changes** in both repositories
and resets them to `origin/production`. It then pulls the secrets from
Bitwarden (`google-services.json`, `.env.dev.json`, the team debug
keystore) and starts the backend. Finally it runs the app on the phone with
`flutter run` (r = hot reload, R = hot restart, q = quit).

By hand, once the secret files are in place:

```bash
flutter pub get
flutter run --dart-define-from-file=.env.dev.json
# or point at any backend:
flutter run --dart-define=BASE_URL=http://192.168.1.5:3000
```

Without `BASE_URL` the app uses the production backend.

**Installing over an existing copy:** a phone that already has a CI build
has a higher versionCode than `pubspec.yaml`. Build with the installed
number, or the install fails with `INSTALL_FAILED_VERSION_DOWNGRADE`:

```bash
flutter build apk --debug --build-number=<installed versionCode>
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

For a release APK, always use `tool/build_apk.sh`; it builds for real
phones only.

## Tests

```bash
flutter analyze --no-fatal-infos   # warnings fail CI
flutter test                        # unit and widget tests
```

`test/first_minute_test.dart` also enforces the design scale: whole text
sizes and radii from the token set only.

## Branches and releases

- **`production`**: a push builds the app, publishes it to the in-app
  update channel (installed apps see "Update available") and sends it to
  the Firebase App Distribution **users** group.
- **`development`**: a push sends a build to the **testers** group only.
- Pushes that change only Markdown, `docs/` or `test/` build nothing.
