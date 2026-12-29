"""The on-device tests (integration_test/*_test.dart) on the simulated phone, under the conditions people have. Used by tool/phone_checks.sh.

  python tool/journey_test.py every_page,small,font=1.3 account_flow account_flow,deny

small = a phone 320 dp wide; font = the phone's text size; buttons = the bar with three buttons; deny = refuse every permission question.
Needs lab/journeys/<name>.apk and the local Firebase emulators. The pictures (SNAP:<name>) and the log go to CALL_LAB_SHOTS/<test>/.
What a screen reader can't name or a finger can't hit (A11Y) is printed, and counted on the PASS line.
"""
import os, re, subprocess, sys, threading, time

ADB = os.environ.get('ADB') or os.path.join(os.environ.get('ANDROID_HOME', ''), 'platform-tools', 'adb')
SHOTS = os.environ.get('CALL_LAB_SHOTS') or 'build/journey_shots'
PKG, NAV = 'com.raktabandhan.app', 'com.android.internal.systemui.navbar.'
LIMIT = 900  # seconds for one test

def adb(*a, raw=False, timeout=60):
    r = subprocess.run([ADB, '-s', 'emulator-5554', *a], capture_output=True, timeout=timeout)
    return r.stdout if raw else (r.stdout + r.stderr).decode('utf-8', 'replace').replace('\r', '').strip()
def sh(c): return adb('shell', c)

def meanwhile(done, deny):
    """What a person would do: the GPS keeps finding Chennai Central, Google's one-time accuracy question is answered, a permission is refused."""
    while not done.wait(2):
        try:
            if not deny:
                adb('emu', 'geo', 'fix', '80.2707', '13.0827')
                if re.search(r'mCurrentFocus.*com\.google\.android\.gms', sh('dumpsys window')):
                    w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1]); sh(f'input tap {w * 72 // 100} {h * 735 // 1000}'); print('  (accuracy question: Turn on)', flush=True)
            elif 'permissioncontroller' in sh('dumpsys window | grep mCurrentFocus'):
                m = re.search(r'resource-id="com\.android\.permissioncontroller:id/permission_deny(?:_and_dont_ask_again)?_button"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', sh('uiautomator dump --windows /sdcard/p.xml >/dev/null 2>&1; cat /sdcard/p.xml'))
                if m: a, b, c, d = map(int, m.groups()); sh(f'input tap {(a + c) // 2} {(b + d) // 2}'); print('  (a permission question: refused)', flush=True)
        except subprocess.TimeoutExpired: pass

def journey(spec):
    name, *opts = spec.split(','); out = os.path.join(SHOTS, spec.replace(',', '_').replace('=', '')); os.makedirs(out, exist_ok=True)
    def picture(what):
        with open(os.path.join(out, what + '.png'), 'wb') as p: p.write(adb('exec-out', 'screencap', '-p', raw=True))
    r = adb('install', '-r', f'lab/journeys/{name}.apk', timeout=180); assert 'Success' in r, r
    sh(f'am force-stop {PKG}; pm clear {PKG}; settings put global window_animation_scale 0; settings put global transition_animation_scale 0; input keyevent 224')
    sh('wm size 1080x1920; wm density 540' if 'small' in opts else 'wm size reset; wm density reset')
    sh(f"settings put system font_scale {next((o[5:] for o in opts if o.startswith('font=')), '1.0')}")
    sh(f"cmd overlay enable-exclusive --category {NAV}{'threebutton' if 'buttons' in opts else 'gestural'}"); time.sleep(3)
    if 'buttons' in opts: assert sh('settings get secure navigation_mode') == '0', 'the three buttons could not be switched on'
    if 'deny' not in opts:
        for p in ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'POST_NOTIFICATIONS', 'RECORD_AUDIO'): sh(f'pm grant {PKG} android.permission.{p}')
        sh(f'appops set {PKG} USE_FULL_SCREEN_INTENT allow')
    adb('logcat', '-c'); done = threading.Event(); threading.Thread(target=meanwhile, args=(done, 'deny' in opts), daemon=True).start()
    log = subprocess.Popen([ADB, '-s', 'emulator-5554', 'logcat', '-v', 'raw', '-s', 'flutter'], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    sh(f'am start -n {PKG}/.MainActivity --ez enable-impeller false')  # Flutter's older drawing engine: the new one stops now and then on a simulated phone
    clock = threading.Timer(LIMIT, log.kill); clock.start(); ok, seen, a11y, t = False, set(), 0, time.time()
    with open(os.path.join(out, 'run.log'), 'wb') as f:
        for raw in log.stdout:
            f.write(raw); line = raw.decode('utf-8', 'replace').rstrip(); m = re.search(r'SNAP:(\w+)', line); a11y += 'A11Y' in line
            if m and m[1] not in seen: seen.add(m[1]); picture(m[1])
            if re.search(r'^\d\d:\d\d \+|A11Y|overflowed|Expected:|Actual:|Timed out|was thrown|^#\d+ .*integration_test/|reason:|Which:|TestFailure|Exception:', line): print(f'{time.time() - t:5.0f}s {line[:300]}', flush=True)
            if 'All tests passed!' in line: ok = True; break
            if 'Some tests failed' in line: break
    late = time.time() - t >= LIMIT; clock.cancel(); done.set(); log.kill()
    if not ok: picture('zz_end')
    sh('wm size reset; wm density reset; settings put system font_scale 1.0')
    print(f"{'PASS' if ok else 'FAIL'}  {spec} ({time.time() - t:.0f}s): {len(seen)} pictures, {a11y} A11Y lines{', stopped: out of time' if late else ''}", flush=True)
    return ok

if __name__ == '__main__':
    adb('root'); time.sleep(3); subprocess.run([ADB, '-s', 'emulator-5554', 'wait-for-device'], timeout=60)
    os._exit(0 if all([journey(s) for s in sys.argv[1:]]) else 1)
