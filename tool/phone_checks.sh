#!/usr/bin/env bash
# Starts the local Firebase emulators and a simulated Pixel 5 on a Linux machine, then runs checks on it. Used by .github/workflows/phone-checks.yml.
#   bash tool/phone_checks.sh <android api> <call_states_test | app_states_test | edge_cases_test | newcomer_test | journey_test> <check>...
# Needs lab/lab.apk and lab/web, or lab/journeys (built there). A check that fails gets one more try on a freshly started phone, and the summary says so.
# The simulated phone's own program sometimes crashes: then it is started again and goes on with what is left. That says nothing about the app and doesn't
# count as a try. With its own drawing (swiftshader) every version crashed on our deep red pages, on Android 15 and 16 each time. With "-gpu host" on a
# machine without a graphics card, where Mesa draws, version 36.2.12 (build 14214601) did not.
set -u
api=$1 script=$2; shift 2
sdk="${ANDROID_HOME:?}"; image="system-images;android-$api;google_apis;x86_64"; out=build/phone_checks; mkdir -p "$out"
export PATH="$sdk/platform-tools:$sdk/emulator:$sdk/cmdline-tools/latest/bin:$PATH" PYTHONUNBUFFERED=1
export CHROME="${CHROME:-/usr/bin/google-chrome}" CALL_LAB_WEB=lab/web CALL_LAB_SHOTS="$out/shots" ANDROID_SERIAL=emulator-5554
[ "$script" != newcomer_test ] || cp lab/plain.apk lab/lab.apk  # their own fingers only: the app without the test buttons
export ANDROID_AVD_HOME="$HOME/.android/avd"; mkdir -p "$ANDROID_AVD_HOME"  # else avdmanager and emulator use different folders on GitHub

firebase emulators:start --project rakta-bandhan-india --only auth,firestore,functions > "$out/server.log" 2>&1 &
yes 2>/dev/null | sdkmanager --licenses > /dev/null 2>&1
phone() { sdkmanager "$image" emulator platform-tools > "$out/sdk.log" 2>&1; }
phone || { sleep 20; phone; } || { tail -5 "$out/sdk.log"; exit 1; }  # a broken download gets a second try
curl -fsS -m 300 -o /tmp/emulator.zip https://dl.google.com/android/repository/emulator-linux_x64-14214601.zip && mv "$sdk/emulator" /tmp/newest_emulator && unzip -q /tmp/emulator.zip -d "$sdk" || { echo "NO EMULATOR"; exit 1; }
cp /tmp/newest_emulator/package.xml "$sdk/emulator/"
Xvfb :99 -screen 0 1280x2400x24 +extension GLX > "$out/xvfb.log" 2>&1 & export DISPLAY=:99
echo no | avdmanager create avd --force -n lab -k "$image" -d pixel_5 > /dev/null || exit 1

# Every word to the phone has a time limit: a frozen one never answers.
to() { local secs=$1; shift; timeout -k 5 "$secs" adb "$@"; }
qemu() { pgrep -f 'qemu-system.*lab' | head -1; }
phone_off() {
  to 10 emu kill > /dev/null 2>&1; for _ in $(seq 20); do [ -n "$(qemu)" ] || break; sleep 1; done
  pkill -9 -f 'qemu-system.*lab'; to 10 kill-server > /dev/null 2>&1; rm -rf "${ANDROID_AVD_HOME:?}"/lab.avd/*.lock; sleep 2
}
phone_on() {  # <seconds to settle>
  phone_off
  { emulator -avd lab -port 5554 -no-window -no-audio -no-boot-anim -no-snapshot -memory 4096 -cores 4 -gpu host; echo "THE SIMULATED PHONE ENDED, code $?"; } > "$out/emulator_$round.log" 2>&1 &
  for _ in $(seq 100); do [ "$(to 10 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] && break; sleep 2; done
  [ "$(to 10 shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = 1 ] || { echo "THE PHONE DID NOT START"; tail -20 "$out/emulator_$round.log"; return 1; }
  to 30 root > /dev/null; sleep 3; to 60 wait-for-device; to 30 shell locksettings clear --old 1234 > /dev/null 2>&1
  [ ! -f lab/lab.apk ] || to 180 install -r lab/lab.apk | tail -1; to 20 logcat -G 16M
  # A stopped run leaves its "no internet" or its silent mode behind.
  to 60 shell "svc wifi enable; svc data enable; cmd audio set-ringer-mode NORMAL; settings put global auto_time 1; appops set com.raktabandhan.app USE_FULL_SCREEN_INTENT allow; svc power stayon true; input keyevent 224; wm dismiss-keyguard" > /dev/null 2>&1
  sleep "$1"; echo "phone on, Android $(to 20 shell getprop ro.build.version.release)"
}
# The phone's screen as a film, when the plan asks for one: in parts, as Android stops each after three minutes, and without sound.
film() { local n=0; while :; do n=$((n + 1)); adb shell screenrecord --size 544x1184 --bit-rate 1000000 --time-limit 175 "/sdcard/film_${round}_$(printf %02d $n).mp4" || sleep 2; done; }
film_over() {
  kill "$filming"; to 10 shell pkill -2 screenrecord; sleep 3; mkdir -p "$out/film"
  for f in $(to 10 shell ls /sdcard | tr -d '\r' | grep "^film_${round}_"); do to 60 pull "/sdcard/$f" "$out/film/"; done
}
# Once: what the simulated phone itself was doing when it froze.
why_frozen() {
  [ ! -f "$out/frozen.txt" ] || return
  { date; free -m; uptime; tail -3 "$out/emulator_$round.log"; sudo dmesg | tail -15; p=$(qemu)
    if [ -z "$p" ]; then echo "its program is gone"; else top -H -b -n1 -p "$p" | head -40; command -v gdb > /dev/null || sudo apt-get install -qy gdb > /dev/null; sudo timeout 90 gdb -p "$p" -batch -ex 'thread apply all bt 22'; fi; } > "$out/frozen.txt" 2>&1
}
passed() { grep -qE "^PASS +$1 \(" "$out/results.txt"; }
fails() { grep -cE "^FAIL +$1 \(" "$out/results.txt"; }
left() { for c in "$@"; do passed "$c" || [ "$(fails "$c")" -ge 2 ] || echo -n "$c "; done; }

: > "$out/results.txt"; round=0 frozen=0 broke=
for _ in $(seq 120); do grep -q "All emulators ready" "$out/server.log" && break; sleep 2; done
grep -q "All emulators ready" "$out/server.log" || { echo "THE TEST SERVER DID NOT START"; tail -30 "$out/server.log"; exit 1; }
while todo=$(left "$@"); [ -n "$todo" ] && [ $round -lt 14 ] && [ $SECONDS -lt 4500 ]; do
  round=$((round + 1)); [ $round = 1 ] || { echo "ROUND $round, on a fresh start: $todo"; for f in "$out"/shots/FAIL_*; do [ -f "$f" ] && mv "$f" "${f/FAIL_/try$((round - 1))_FAIL_}"; done; }
  phone_on 60 || continue  # a new phone is busy with itself at first
  [ $round != 1 ] || echo "the live server from this phone: $(to 10 shell ping -c1 -W2 firestore.googleapis.com 2>&1 | head -1)"
  adb logcat -v time '*:I' > "$out/logcat_$round.txt" 2>&1 & log=$!  # as it goes: a frozen phone can't be asked afterwards
  [ -z "${FILM:-}" ] || { film > /dev/null 2>&1 & filming=$!; }
  # shellcheck disable=SC2086
  timeout -k 10 $((5400 - SECONDS)) python3 "tool/$script.py" $todo 2>&1 | grep --line-buffered -v "Broken pipe" | tee "$out/round.txt" | tee -a "$out/results.txt"
  [ -z "${FILM:-}" ] || film_over > /dev/null 2>&1
  counts='ANR in com.raktabandhan.app|Process: com.raktabandhan.app'; [ "$(to 15 shell echo alive 2>/dev/null | tr -d '\r')" = alive ] && ! grep -q "^FROZE" "$out/round.txt" || { counts='Process: com.raktabandhan.app'; frozen=$((frozen + 1)); echo "THE SIMULATED PHONE FROZE"; why_frozen; }
  kill $log 2>/dev/null
  # On a frozen phone every app stops answering, ours too: only a crash counts then, and not one because Android itself died.
  broke+=$(awk -v w="$counts" 'held { if ($0 !~ /DeadSystemException/) print held; held = "" } $0 ~ w { held = $0 } END { if (held) print held }' "$out/logcat_$round.txt" | sort | uniq -c)
done
missing=$(for c in "$@"; do passed "$c" || echo -n "$c "; done); again=$(for c in "$@"; do [ "$(fails "$c")" = 0 ] || echo -n "$c "; done)
{ echo "### Android API $api, $script: $(($# - $(wc -w <<< "$missing"))) of $# passed"; [ -z "$again" ] || echo "- Failed at least once: $again"; [ -z "$missing" ] || echo "- **Not passed: $missing**"
  [ $frozen = 0 ] || echo "- The simulated phone froze $frozen times and was started again"; [ -z "$broke" ] || echo "- **The app crashed or froze:** $broke"; } | tee -a "$out/summary.md" "${GITHUB_STEP_SUMMARY:-/dev/null}"
[ -z "$missing$broke" ]
