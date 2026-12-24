#!/usr/bin/env bash
# BUILD THE GOOGLE PLAY APP BUNDLE (2026-12-03).
#
# A Play build needs TWO switches, and missing either ships a broken or
# non-compliant bundle:
#   --dart-define=STORE=play        kPlayStoreBuild (lib/core/store_build.dart):
#                                   the updater, the Razorpay "Buy" buttons
#                                   and the battery-exemption prompt are off;
#   --android-project-arg=store=play  Gradle compiles the empty updater
#                                   stand-in and merges the playRelease
#                                   manifest (no install/SMS/call-log/battery
#                                   permissions).
# This script always passes both, runs the source check first, and refuses
# a bundle whose merged manifest still asks to install packages.
#
#   tool/build_play.sh <build-number> [version-name]
#
# Build on a developer machine or CI, never on the shared server.
set -euo pipefail
cd "$(dirname "$0")/.."

N="${1:?usage: tool/build_play.sh <build-number> [version-name]}"
NAME="${2:-}"

tool/check_play_build.sh

args=(appbundle --release --build-number="$N"
  --dart-define=STORE=play
  --android-project-arg=store=play)
[ -n "$NAME" ] && args+=(--build-name="$NAME")
flutter build "${args[@]}"

AAB=build/app/outputs/bundle/playRelease/app-play-release.aab
[ -f "$AAB" ] || AAB=$(ls -1t build/app/outputs/bundle/*/*.aab | head -1)
MERGED=$(ls -1t build/app/intermediates/merged_manifests/*/process*Manifest*/AndroidManifest.xml \
  build/app/intermediates/merged_manifest/*/*/AndroidManifest.xml 2>/dev/null | head -1 || true)
# Declarations only (android:name="..."): the merged file also carries the
# overlay's comment, which names these permissions to explain their removal.
if [ -n "$MERGED" ] && grep -qE 'android:name="android\.permission\.(REQUEST_INSTALL_PACKAGES|READ_CALL_LOG|SEND_SMS|REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)"' "$MERGED"; then
  echo "✗ the merged manifest ($MERGED) still has a permission Play refuses" >&2
  exit 1
fi
echo "✓ Play bundle: $AAB (build $N)"
