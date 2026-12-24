# Working in this repo (read first)

MyAssistant is a voice-first personal assistant for Android. This is the
Flutter app; the server is `myassistant-backend`. Users name their own
assistant: never hardcode a name in the UI.

**Plans and the current to-do list are in the backend repo:
`docs/README.md`.** Layout, install and run steps are in `README.md`.

## Branches and releases

- **A push to `production` releases the app to every installed phone**
  (`in-app-update.yml`), and phones install it quietly. The commit's first
  line is the "What's new" text that users see.
- A push to `development` sends a build to the testers (`tester-build.yml`).
- Changes that touch only docs or tests build nothing.
- Work on a short-lived branch from `origin/production`, then open a pull
  request. Never force-push a shared branch.
- Claude: push to `production` or `development`, or merge a pull request,
  only when the owner asks for it in that session.

## Secrets: this repo is public

Never commit `google-services.json`, `.env*`, keystores or
`android/key.properties`.

## Checks before pushing

- Flutter **3.47.5** and Java 17, the versions CI uses.
- `flutter analyze`: no new errors or warnings.
- `flutter test`: all pass.
- Run `/ready-for-pr` before opening a pull request.
- On Windows, build with `--android-project-arg=kotlin.incremental=false`
  when the project and the Pub cache are on different drives.

## Architecture rules

`test/architecture_guard_test.dart` checks the hard ones. Never weaken it.

1. **Start from today's production.** If a class or field you need is
   missing, it was removed on purpose: find what replaced it
   (`git log -S <name>`).
2. **Every AI call goes through our server**, using the model ports in
   `lib/ai/`. No AI client or API key in the app.
3. **Every network call goes through `lib/services/api_service.dart`.**
4. **Removed features stay removed** unless the owner says otherwise.
5. **Reuse, don't duplicate.** Look in `lib/design/`, `lib/widgets/` and
   `lib/services/` first. No hard-coded colours.
6. **Formal English in the UI**; errors say what happened and what to do.
7. **Small, focused changes.** Do not reformat files you are not changing.
8. **Tests with every change** to models, parsing or logic.

## Easy to get wrong

- Hiding a screen is not security: the server enforces who may use what.
- Tolerate an older server: parse defensively, and never trap a user on a
  step the server cannot save.
- Use `lib/services/pro_words.dart` for profession wording (clinic,
  chambers, office).
- Never switch the system speakerphone on or leave the phone in call mode:
  it changes the sound of every other app (issue #6).
- The Google Play build differs: `tool/build_play.sh`, checked by
  `tool/check_play_build.sh`.
