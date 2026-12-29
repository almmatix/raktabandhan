#!/usr/bin/env bash
# Starts the local Firebase emulators and a simulated Pixel 5 on a Linux machine, then runs checks on it. Used by .github/workflows/phone-checks.yml.
#   bash tool/phone_checks.sh <android api> <call_states_test | app_states_test | journey_test> <check>...
# Needs lab/lab.apk and lab/web, or lab/journeys (built there). What doesn't pass runs once more on a freshly started phone, and the summary says so.
set -u
api=$1 script=$2; shift 2
sdk="${ANDROID_HOME:?}"; image="system-images;android-$api;google_apis;x86_64"; out=build/phone_checks; mkdir -p "$out"
export PATH="$sdk/platform-tools:$sdk/emulator:$sdk/cmdline-tools/latest/bin:$PATH" PYTHONUNBUFFERED=1
export CHROME="${CHROME:-/usr/bin/google-chrome}" CALL_LAB_WEB=lab/web CALL_LAB_SHOTS="$out/shots" ANDROID_SERIAL=emulator-5554
export ANDROID_AVD_HOME="$HOME/.android/avd"; mkdir -p "$ANDROID_AVD_HOME"  # else avdmanager and emulator use different folders on GitHub

firebase emulators:start --project rakta-bandhan-india --only auth,firestore,functions > "$out/server.log" 2>&1 &
yes 2>/dev/null | sdkmanager --licenses > /dev/null 2>&1
sdkmanager "$image" emulator platform-tools > "$out/sdk.log" 2>&1 || { tail -5 "$out/sdk.log"; exit 1; }
echo no | avdmanager create avd --force -n lab -k "$image" -d pixel_5 > /dev/null || exit 1

booted() { for _ in $(seq 150); do kill -0 "$phone_pid" 2>/dev/null || break; [ "$(timeout 10 adb shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && return; sleep 2; done; echo "THE PHONE DID NOT START"; tail -20 "$out/emulator.log"; exit 1; }
phone() {
  adb emu kill > /dev/null 2>&1; for _ in $(seq 30); do adb devices | grep -q emulator-5554 || break; sleep 1; done; sleep 3
  emulator -avd lab -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot -memory 4096 -cores 4 -gpu swiftshader > "$out/emulator.log" 2>&1 & phone_pid=$!
  booted; adb root > /dev/null; sleep 3; adb wait-for-device; adb shell locksettings clear --old 1234 > /dev/null 2>&1
  [ ! -f lab/lab.apk ] || adb install -r lab/lab.apk | tail -1; adb logcat -G 16M
  # A stopped run leaves its "no internet" or its silent mode behind.
  adb shell "svc wifi enable; svc data enable; cmd audio set-ringer-mode NORMAL; settings put global auto_time 1; appops set com.raktabandhan.app USE_FULL_SCREEN_INTENT allow; svc power stayon true; input keyevent 224; wm dismiss-keyguard" > /dev/null 2>&1
  sleep "$1"; echo "phone on, Android $(adb shell getprop ro.build.version.release)"
}
run() { python3 "tool/$script.py" "$@" 2>&1 | grep --line-buffered -v "Broken pipe" | tee -a "$out/results.txt"; round=$((round + 1)); adb logcat -d -v time > "$out/logcat_$round.txt"; }
missing() { for c in "$@"; do grep -qE "^PASS +$c \(" "$out/results.txt" || echo -n "$c "; done; }

round=0; : > "$out/results.txt"
for _ in $(seq 120); do grep -q "All emulators ready" "$out/server.log" && break; sleep 2; done
grep -q "All emulators ready" "$out/server.log" || { echo "THE TEST SERVER DID NOT START"; tail -30 "$out/server.log"; exit 1; }
phone 60  # a new phone is busy with itself at first
echo "the live server from this phone: $(adb shell ping -c1 -W2 firestore.googleapis.com 2>&1 | head -1)"
run "$@"; again=$(missing "$@")
[ -z "$again" ] || { echo "AGAIN, on a fresh start: $again"; for f in "$out"/shots/FAIL_*.png; do [ -f "$f" ] && mv "$f" "${f/FAIL_/first_FAIL_}"; done; phone 60; run $again; }
left=$(missing "$@"); broke=$(grep -ahE "ANR in com.raktabandhan.app|Process: com.raktabandhan.app" "$out"/logcat_*.txt | sort | uniq -c)
{ echo "### Android API $api, $script: $(($# - $(wc -w <<< "$left"))) of $# passed"; [ -z "$again" ] || echo "- Needed a second try: $again"; [ -z "$left" ] || echo "- **Not passed: $left**"; [ -z "$broke" ] || echo "- **The app crashed or froze:** $broke"; } | tee -a "$out/summary.md" "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ -z "$left$broke" ]
