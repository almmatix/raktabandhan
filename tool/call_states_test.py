"""Calls in every state a phone can be in, between a real Android build and a browser with real sound.

`flutter test` can't close an app, lock a phone or lose the network, and that is where calls break. This drives
integration_test/call_lab.dart (the real app, signed in as a test person) on an Android emulator (`lab_me`) and in a
headless Chrome with a fake microphone (`lab_other`). Local Firebase emulators only; nothing here can reach the live app.

  firebase emulators:start --project rakta-bandhan-india --only auth,firestore,functions
  flutter build apk --debug --target-platform android-x64 -t integration_test/call_lab.dart --dart-define=USE_EMULATORS=true --dart-define=EDGE_URL=
  adb install -r build/app/outputs/flutter-apk/app-debug.apk        (an Android 14+ emulator image that allows `adb root`)
  flutter build web --debug -t integration_test/call_lab.dart --dart-define=USE_EMULATORS=true --dart-define=EMULATOR_HOST=127.0.0.1 --dart-define=EDGE_URL= --no-web-resources-cdn -o build/call_lab_web

  python tool/call_states_test.py              every check
  python tool/call_states_test.py closed lock  only the checks whose name contains one of these words

The emulators have no FCM, so push() hands the phone the same message the server would send.
Not covered: Bluetooth, the earpiece, and makers that close apps on their own. Those need real phones.
"""
import contextlib, datetime, functools, glob, http.server, json, os, re, shutil, subprocess, sys, tempfile, threading, time, traceback, urllib.error, urllib.request

SDK = os.environ.get('ANDROID_HOME') or os.path.join(os.environ.get('LOCALAPPDATA', ''), 'Android', 'Sdk')
ADB = os.environ.get('ADB') or os.path.join(SDK, 'platform-tools', 'adb')
CHROME = os.environ.get('CHROME') or r'C:\Program Files\Google\Chrome\Application\chrome.exe'
WEB = os.environ.get('CALL_LAB_WEB') or 'build/call_lab_web'
SHOTS = os.environ.get('CALL_LAB_SHOTS') or 'build/call_lab_shots'
PORT, SERIAL, PKG, PIN = 8099, 'emulator-5554', 'com.raktabandhan.app', '1234'
DOCS = 'http://127.0.0.1:8080/v1/projects/rakta-bandhan-india/databases/(default)/documents'
ME, OTHER, REQ = 'lab_me', 'lab_other', 'lab_req'
SECOND = 'lab_me_second'  # another phone signed in as lab_me (a second Chrome)

# ---------------------------------------------------------------- the local database

def _val(v):
    if v is None: return {'nullValue': None}
    if isinstance(v, bool): return {'booleanValue': v}
    if isinstance(v, int): return {'integerValue': str(v)}
    if isinstance(v, float): return {'doubleValue': v}
    if isinstance(v, datetime.datetime): return {'timestampValue': v.astimezone(datetime.timezone.utc).isoformat().replace('+00:00', 'Z')}
    if isinstance(v, dict): return {'mapValue': {'fields': {k: _val(x) for k, x in v.items()}}}
    return {'stringValue': str(v)}

def _plain(v):
    k, x = next(iter(v.items()))
    if k == 'mapValue': return {a: _plain(b) for a, b in x.get('fields', {}).items()}
    return int(x) if k == 'integerValue' else x

def _http(method, path, body=None, tries=3):
    req = urllib.request.Request(f'{DOCS}/{path}', method=method, data=json.dumps(body).encode() if body is not None else None,
                                 headers={'Authorization': 'Bearer owner', 'Content-Type': 'application/json'})
    try:
        with urllib.request.urlopen(req, timeout=10) as r: return json.loads(r.read() or b'{}')
    except urllib.error.HTTPError as e:
        if e.code == 404: return None
        if tries > 1 and e.code in (409, 499, 500, 503): time.sleep(1); return _http(method, path, body, tries - 1)  # the emulator was busy
        raise RuntimeError(f'{method} {path}: {e.code} {e.read()[:300]}')

def put(path, data): return _http('PATCH', path, {'fields': {k: _val(v) for k, v in data.items()}})
def update(path, data): return _http('PATCH', path + '?' + '&'.join('updateMask.fieldPaths=' + k for k in data), {'fields': {k: _val(v) for k, v in data.items()}})
def delete(path): _http('DELETE', path)
def get(path):
    d = _http('GET', path)
    return None if d is None else {k: _plain(v) for k, v in d.get('fields', {}).items()}
def ls(path):
    d = _http('GET', path + '?pageSize=300') or {}
    return {x['name'].split('/')[-1]: {k: _plain(v) for k, v in x.get('fields', {}).items()} for x in d.get('documents', [])}
def now(s=0): return datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(seconds=s)

def person(uid, name, group, **x):
    put(f'usernames/{uid}', {'uid': uid, 'created_at': now(-9e6)})
    put(f'donors/{uid}', {'name': name, 'name_lower': name.lower(), 'username': uid, 'username_changed_at': now(-9e6), 'phone': '9876543210',
        'email': f'{uid}@example.com', 'blood_group': group, 'location_label': 'Chennai Central', 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27,
        'is_available': True, 'is_verified': False, 'is_banned': False, 'active_request_id': None, 'terms_version': '2026-10-28',
        'terms_accepted_at': now(-9e6), 'health_declared_at': now(-9e5), 'created_at': now(-9e6), **x})
    put(f'donors_public/{uid}', {'name': name.split()[0], 'username': uid, 'blood_group': group, 'geohash': 'tf346t', 'lat': 13.08, 'lng': 80.27,
        'area': 'Chennai', 'is_available': True, 'is_verified': False, 'updated_at': now()})

def match(rid=REQ, requester=OTHER, name='Priya Sharma', **x):
    put(f'requests/{rid}', {'requester_uid': requester, 'requester_name': name, 'requester_username': requester, 'blood_group': 'A+', 'units_needed': 1,
        'urgency': 'urgent', 'location_label': 'Test hospital', 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27, 'status': 'matched', 'matched_donor_id': ME,
        'matched_donor_name': 'Arun Kumar', 'matched_donor_username': ME, 'matched_at': now(-600), 'created_at': now(-900), 'expires_at': now(20000), 'purge_at': now(3e7), **x})

def calls(rid=REQ): return ls(f'requests/{rid}/calls')
def status(call, rid=REQ): return (get(f'requests/{rid}/calls/{call}') or {}).get('status')

def seed():
    """Two matched people and no calls: every check starts here."""
    person(ME, 'Arun Kumar', 'O+', active_request_id=REQ)
    person(OTHER, 'Priya Sharma', 'A+')
    match()
    for c in calls(): delete(f'requests/{REQ}/calls/{c}')
    for uid in (ME, OTHER):
        for b in ls(f'donors/{uid}/blocked'): delete(f'donors/{uid}/blocked/{b}')

# ---------------------------------------------------------------- the two apps

_n = {}
def state(uid): return get(f'lab_state/{uid}') or {}
def phase(uid): return state(uid).get('phase')

def until(check, secs, what):
    end = time.time() + secs
    while time.time() < end:
        r = check()
        if r: return r
        time.sleep(0.25)
    raise AssertionError(f'waited {secs:g}s for: {what}')

def tell(uid, do, wait=10):
    _n[uid] = n = max(_n.get(uid, 0) + 1, int(time.time()))
    put(f'lab/{uid}', {'n': n, 'do': do})
    until(lambda: state(uid).get('done') == str(n), wait, f'{uid} to {do}')

def dial():
    """The browser calls. Returns the call's id once it rings."""
    before = set(calls())
    tell(OTHER, 'call')
    return until(lambda: next((c for c, v in calls().items() if c not in before and v['status'] == 'ringing'), None), 10, 'the call to be placed')

def both_talk(secs=15):
    until(lambda: phase(ME) == phase(OTHER) == 'active', secs, f'both to be connected (phone {state(ME)}, browser {state(OTHER)})')
    a = get('lab_state/web_stats'); time.sleep(2); b = get('lab_state/web_stats')
    for way, k in (('from the phone', 'in'), ('from the browser', 'out')):
        assert int(b.get(k, 0)) > int(a.get(k, 0)), f'no sound {way}'

def both_ended(me=None, other=None, secs=8):
    until(lambda: phase(ME) == phase(OTHER) == 'ended', secs, f'both to end (phone {state(ME)}, browser {state(OTHER)})')
    for uid, want in ((ME, me), (OTHER, other)):
        assert want is None or state(uid)['end'] == want, f'{uid} should see {want}, sees {state(uid)["end"]}'

# ---------------------------------------------------------------- the phone

def adb(*a, raw=False, timeout=30):
    r = subprocess.run([ADB, '-s', SERIAL, *a], capture_output=True, timeout=timeout)
    return r.stdout if raw else (r.stdout + r.stderr).decode('utf-8', 'replace').replace('\r', '').strip()
def sh(cmd): return adb('shell', cmd)
def sdk(): return int(sh('getprop ro.build.version.sdk'))
def pid(): return sh(f'pidof {PKG}')
def home(): sh('input keyevent HOME')
def key(name): sh(f'input keyevent {name}')
def top(): return (re.findall(r'(?:topResumedActivity=|mResumedActivity: ).*? ([\w.]+/[\w.$]+)', sh('dumpsys activity activities')) or ['?'])[0]
def lock(): key(223); time.sleep(1.2)
def locked(): return bool(re.search(r'KeyguardShowing=true|mShowingLockscreen=true', sh('dumpsys window') + sh('dumpsys activity activities')))
def awake(): return 'mWakefulness=Awake' in sh('dumpsys power')
def shot(name):
    os.makedirs(SHOTS, exist_ok=True)
    with open(f'{SHOTS}/{name}.png', 'wb') as f: f.write(adb('exec-out', 'screencap', '-p', raw=True))
def heard(name):
    """The words on the screen, and the phone's own lists of sounds and vibrations: whether it was silent, or this file misread it."""
    try:
        with open(f'{SHOTS}/{name}.txt', 'w', encoding='utf-8') as f: f.write('\n'.join(screen()) + '\n\n' + sh(f'pidof {PKG}; dumpsys media.audio_flinger; dumpsys audio; dumpsys vibrator_manager'))
    except subprocess.TimeoutExpired: pass
def waiting(name):
    """Where every part of our app stands right now, from Android itself: whether the app is at fault, or waits for an Android that doesn't answer."""
    with open(f'{SHOTS}/{name}_app.txt', 'w', encoding='utf-8') as f: f.write(sh(f'p=$(pidof {PKG}) && kill -3 $p && sleep 2 && cd /data/anr && head -c 200000 $(ls -t | head -1)'))
def online(on):
    word = 'enable' if on else 'disable'
    sh(f'svc wifi {word}; svc data {word}')

def unlock():
    key(224); time.sleep(0.5)
    if locked():
        sh('wm dismiss-keyguard'); time.sleep(1); sh(f'input text {PIN}'); time.sleep(0.4); key(66)  # works with a call on top of the lock, too
        until(lambda: not locked(), 5, 'the phone to unlock')

google = {'answer': True}  # False while a check is about that question itself

def screen():
    """Every text on the screen, all windows, with the middle of its box. The first place to type is '(input)': Android doesn't tell its hint."""
    x = sh('rm -f /sdcard/u.xml; uiautomator dump --windows /sdcard/u.xml >/dev/null; cat /sdcard/u.xml')
    if re.search(r'System UI isn.{1,6}t responding', x):  # Android's own status bar on a slow machine, over whatever is open. Our app's own freeze stays on the screen and fails the check
        w = re.search(r'text="Wait"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x); print("    Android's status bar froze: tapped Wait")
        if w: a, b, c, d = map(int, w.groups()); sh(f'input tap {(a + c) // 2} {(b + d) // 2}'); time.sleep(1); x = sh('uiautomator dump --windows /sdcard/u.xml >/dev/null; cat /sdcard/u.xml')
    if google['answer'] and 'Location Accuracy' in x and (w := re.search(r'text="Turn on"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', x)):  # Google asks once on a new phone, over whatever is open
        a, b, c, d = map(int, w.groups()); sh(f'input tap {(a + c) // 2} {(b + d) // 2}'); print("    Google's question about location accuracy: Turn on"); google['asked'] = True; time.sleep(2); x = sh('uiautomator dump --windows /sdcard/u.xml >/dev/null; cat /sdcard/u.xml')
    out = {}
    for n in re.findall(r'<node [^>]*>', x):
        a = dict(re.findall(r'([\w-]+)="([^"]*)"', n))
        b = [int(v) for v in re.findall(r'\d+', a.get('bounds', ''))]
        for name in (a.get('text'), a.get('content-desc'), a.get('class') == 'android.widget.EditText' and '(input)'):
            if name and len(b) == 4: out.setdefault(name, ((b[0] + b[2]) // 2, (b[1] + b[3]) // 2))
    return out

def find(label, wait=6):
    end = time.time() + wait
    while True:
        s = screen()
        hit = s.get(label) or next((p for t, p in s.items() if t.startswith(label)), None)
        if hit: return hit
        assert time.time() < end, f'"{label}" is not on the screen: ' + ' | '.join(s).replace('&#10;', ' ')[:300]

def tap(label, wait=6):
    # Android 10 doesn't let a pop-up banner be read: its buttons by their place.
    banner = label in ('Answer', 'Decline') and PKG not in top() and sdk() < 30
    x, y = (784 if label == 'Answer' else 294, 327) if banner else find(label, wait)
    sh(f'input tap {x} {y}')

def page_up():
    """The full-screen ringing page is drawn and the lock screen has made way for it: a tap before that lands on the lock screen."""
    until(lambda: re.search(r'mCurrentFocus=.*CallkitIncomingActivity', sh('dumpsys window displays')) and re.search(r'Window\{\S+ \S+ \S*CallkitIncomingActivity\}:(?:(?!Window #).)*?mDrawState=HAS_DRAWN', sh('dumpsys window windows'), re.S), 12, 'the full-screen call')
    time.sleep(0.3)

def page_open(): return bool(re.search(r'\* Hist +#\d+: ActivityRecord\{.*CallkitIncomingActivity', sh('dumpsys activity activities')))  # Android 11 goes on naming the last one, closed or not

def tap_page(label):
    """A button on the full-screen ringing page, by its place: the page never stops moving, so it can't be read."""
    page_up()
    w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1])
    if sh('settings get secure navigation_mode') == '0': h -= 48 * int(re.findall(r'\d+', sh('wm density'))[-1]) // 160  # the bar with three buttons
    sh(f'input tap {int(w * (0.82 if label == "Answer" else 0.18))} {int(h * 0.865)}')

RED = lambda r, g, b: abs(r - 244) < 6 and abs(g - 67) < 6 and abs(b - 54) < 6  # the "Hang up" button
GREEN = lambda r, g, b: r < 40 and 90 < g < 170 and b < 100 and g > b + 40  # the small round icon at the start of the call's notification; not the lighter microphone sign at the top
def spot(picture, colour, least):
    """The middle of what has that colour in a picture, if there is enough of it."""
    from PIL import Image
    im = Image.open(f'{SHOTS}/{picture}.png').convert('RGB'); w = im.width
    hit = [(i % w, i // w) for i, c in enumerate(im.getdata()) if colour(*c)]
    return len(hit) > least and (sum(x for x, _ in hit) // len(hit), sum(y for _, y in hit) // len(hit))

def tap_note(hang_up=False):
    """The ongoing-call notification, or its Hang Up button. From Android 14 by its place: its running clock keeps the shade from being read."""
    end = time.time() + 12
    while True:
        sh('cmd statusbar expand-notifications'); time.sleep(1.5); shot('ongoing_note')
        if sdk() >= 34: break
        red, icon = spot('ongoing_note', RED, 5000), spot('ongoing_note', GREEN, 500); icon = icon and icon[0] < 220 and icon  # else the green of another app's icon: the shade isn't open yet
        if red: return sh(f'input tap {red[0]} {red[1] - (0 if hang_up else 170)}')  # the name is above it
        if icon and not hang_up: return sh(f'input tap {icon[0] + 200} {icon[1] + 80}')
        if icon: sh(f'input swipe {icon[0] + 200} {icon[1]} {icon[0] + 200} {icon[1] + 500} 400')  # folded
        assert time.time() < end, 'the notification of the call, with "Hang up", is not to be seen'
    w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1])
    sh(f'input tap {w // 2} {int(h * (0.353 if hang_up else 0.3))}')

def sounds():
    """What the app plays right now: '6' a ringtone, '2' a voice call (AudioFlinger's usage column). Android 16 writes the process as "pid/ uid"."""
    p = pid()
    return set(re.findall(r'\n\s+\d+\s+yes\s+%s(?:/\s*\d+)?\s+\d+\s+\d+\s+\S+\s+\S+\s+\S+\s+\S+\s+\d+\s+\S+\s+(\w+)' % p, sh('dumpsys media.audio_flinger'))) if p else set()

def phone_rings():
    """The phone's own ringtone, from the ringing page or banner."""
    return bool(re.search(r'state:started.*usage=USAGE_NOTIFICATION_RINGTONE', sh('dumpsys audio')))

def vibrates():
    """As a ringing phone does; a touch is another kind."""
    now = sh('dumpsys vibrator_manager')
    if "Can't find" in now: return bool(re.search(r'mCurrentVibration=(?!null)', sh('dumpsys vibrator')))  # before Android 12
    return bool(re.search(r'CurrentVibration:(?:(?!NextVibration).)*[uU]sage=RI(NG|GN)TONE', now, re.S))  # Android 12 spells it RIGNTONE

def notes():
    """This app's call notifications: {channel: buttons}."""
    out = {}
    for rec in re.split(r'\n\s+NotificationRecord\(', sh('dumpsys notification --noredact'))[1:]:
        if f'pkg={PKG}' in rec[:400] and re.search('channel=callkit_(incoming|ongoing)', rec):
            out[re.search(r'channel=(\S+)', rec).group(1)] = re.findall(r'\[\d+\] "([^"]*)"', rec)
    return out
RINGING, ONGOING = 'callkit_incoming_channel_id_v2', 'callkit_ongoing_channel_id'

def mic():
    """'live', 'silenced' (Android cut it off) or 'off': the last line of Android's own recording log."""
    log = [l for l in sh('dumpsys audio').splitlines() if ' rec ' in l and PKG in l]
    if not log or re.search(r'rec (stop|release)', log[-1]): return 'off'
    return 'live' if 'not silenced' in log[-1] or 'silenced:false' in sh('dumpsys audio | grep pack:' + PKG) else 'silenced'

def on_phone():
    """The calls Android itself knows of. One left there keeps the phone in call mode and makes the next call ask "end your…?"."""
    return re.findall(r'TC@\d+, (?:state=)?([A-Z_]+)', phone_list())  # Android 10 writes "[TC@3, ACTIVE"
def phone_list(): x = sh('dumpsys telecom'); i = x.find('mCalls:'); return x[i:x.find('mCallAudioManager:', i)]
def ours_on_phone(): return re.findall(r'TC@\d+, (?:state=)?([A-Z_]+)[^\[]*?' + re.escape(PKG), phone_list())

def refused(name, on=True):
    """The person has said no to this permission for good: the app can't even ask again. Or, [on] false, yes."""
    p = f'{PKG} android.permission.{name}'
    if on: sh(f'pm revoke {p}')
    if 'Unknown command' in sh(f'pm {"set" if on else "clear"}-permission-flags {p} user-fixed') and sdk() in (29, 30, 31):  # no such command there; 2 is user-fixed
        sh(f'service call {"package" if sdk() == 29 else "permissionmgr"} ' + (f'{27 if sdk() == 29 else 9} s16 android.permission.{name} s16 {PKG}' if sdk() < 31 else f'8 s16 {PKG} s16 android.permission.{name}') + f' i32 2 i32 {2 * on} i32 0 i32 0')
    if not on: sh(f'pm grant {p}')
    now = re.search(rf'{name}: granted=(\w+)(.*)', sh(f'dumpsys package {PKG}')); assert (now[1], 'USER_FIXED' in now[2]) == (('false', True) if on else ('true', False)), f'{name} could not be set: {now[0]}'

def notifications(on):
    """All of this app's notifications, in the phone's settings: before Android 13 they are no permission."""
    if sdk() >= 33: return refused('POST_NOTIFICATIONS', not on)
    sh(f'am start -a android.settings.APP_NOTIFICATION_SETTINGS --es android.provider.extra.APP_PACKAGE {PKG}'); _, y = find('All Rakta Bandhan notifications' if sdk() > 29 else 'Show notifications', 12)
    def is_on(): return re.search(r'class="android.widget.Switch"[^>]*checked="(\w+)"', sh('uiautomator dump /sdcard/u.xml >/dev/null; cat /sdcard/u.xml'))[1] == 'true'  # the first switch
    if is_on() != on: sh(f'input tap {int(re.findall(r"(\d+)x", sh("wm size"))[-1]) - 110} {y}')
    until(lambda: is_on() == on, 6, 'the switch to move'); home()

@functools.lru_cache
def set_ringer_number():
    """The number of setRingerModeInternal in IAudioService. Android 13 has it at 35, 36, 37 or 40 depending on the build, so there it is read from the phone's own file."""
    if sdk() != 33: return {29: 27, 30: 32, 31: 33, 34: 42}[sdk()]
    jar = os.path.join(tempfile.mkdtemp(), 'framework.jar'); adb('pull', '/system/framework/framework.jar', jar, timeout=120)
    dump = subprocess.Popen([sorted(glob.glob(f'{SDK}/build-tools/*/dexdump*'))[-1], jar], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    here = False
    for line in dump.stdout:
        if b"'TRANSACTION_setRingerModeInternal'" in line: here = True
        elif here and b'value' in line: dump.kill(); return int(line.split(b':')[1])
    raise AssertionError('setRingerModeInternal is not in framework.jar')
def ringer(mode):
    """As the volume buttons do it: the outer setting would turn on Do Not Disturb too."""
    done = lambda: f'mode (internal) = {mode}' in sh('dumpsys audio')
    sh(f'cmd audio set-ringer-mode {mode}'); time.sleep(0.5)
    if done(): return
    # these phones may lack the command
    sh(f'service call audio {set_ringer_number()} i32 {["SILENT", "VIBRATE", "NORMAL"].index(mode)} s16 android'); until(done, 3, f'the ringer to be {mode}')

def push(kind, call, rid=REQ, caller=OTHER, name='Priya Sharma', late=0, **x):
    """[late]: seconds it spent on its way, because the phone was offline or asleep."""
    data = {'google.message_id': f'0:{time.time_ns()}', 'google.sent_time': int((time.time() - late) * 1000), 'google.delivered_priority': 'high', 'google.original_priority': 'high', 'from': '469374681836',
            'type': kind, 'requestId': rid, 'callId': call, 'callerUid': caller, 'callerName': name, **x}
    sh(f'cmd deviceidle tempwhitelist -d 20000 {PKG} >/dev/null; am broadcast -f 0x10000000 -a com.google.android.c2dm.intent.RECEIVE -p {PKG} '
       + ' '.join(f'--es {k} "{v}"' for k, v in data.items()))

def all_off():
    """Nothing of the call is left on the phone."""
    try: until(lambda: mic() == 'off' and not notes() and not sounds() and not on_phone(), 6, '')
    except AssertionError: raise AssertionError(f'left on after the call: mic {mic()}, notifications {notes()}, sounds {sounds()}, calls in Android {on_phone()}') from None

def one_app():
    """Answering outside the app must not start a second copy of it."""
    n = len(set(re.findall(r'\* Hist +#\d+: ActivityRecord\{(\w+) \S+ \S+/\.MainActivity', sh('dumpsys activity activities'))))
    assert n == 1, f'{n} copies of the app are open'

def silent(): return not phone_rings() and '6' not in sounds() and RINGING not in notes()

def opened(uid=ME):
    """The app is up, past its opening screens, and listening."""
    delete(f'lab_state/{uid}')
    if uid == ME: sh(f'am start -n {PKG}/.MainActivity')
    until(lambda: state(uid), 40, f'{uid} to start')
    if uid == ME:
        def page():
            s = set(screen())
            if {'No location access', 'Close'} <= s: tap('Close')  # Android 16's own question, over every app, once the phone's location is off
            return {'My Page', 'Not now'} & s
        # "Turn on alerts" comes first, once, on a phone with notifications off.
        if until(page, 30, 'the app to open') == {'Not now'}: tap('Not now'); find('My Page', 10)
    tell(uid, 'noop', 20)

def closed(saved=True):
    """No process at all, as after a night in a pocket. [saved]: Android kept the page to restore; not so after a restart of the phone or an update."""
    home()
    if saved: until(lambda: not pid() or 'aveState=true' in sh('dumpsys activity activities | grep -A60 "Hist.*MainActivity"'), 10, 'Android to save the page')
    if pid(): sh(f'kill -9 {pid()}')
    until(lambda: not pid(), 6, 'the app to close'); time.sleep(1.5)  # Android clears up after it: a start before that is thrown away

def cards():
    """How often the app is in the list of recent apps: a second one would open a second copy."""
    return sum(f'{PKG}/.MainActivity' in b.split('intent={')[-1].split('}')[0] for b in re.split(r'\n\s+\* Recent #\d+: ', sh('dumpsys activity recents'))[1:])

def rings_outside(call):
    push('call', call)
    until(lambda: phone_rings() and RINGING in notes(), 12, 'the phone to ring')

# ---------------------------------------------------------------- the checks

CHECKS = {}
def check(f): CHECKS[f.__name__] = f; return f

@check
def open_accept():
    """App open: rings in the app, Accept, both hear each other, one hangs up, both end and nothing stays behind."""
    opened(); dial()
    until(lambda: '6' in sounds() and vibrates(), 5, 'the app to ring'); shot('open_ringing')
    tap('Accept'); until(lambda: '6' not in sounds() and not vibrates(), 3, 'the ringtone to stop')
    both_talk(); shot('open_talking')
    assert mic() == 'live' and ONGOING in notes(), f'mic {mic()}, notes {notes()}'
    tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')
    until(lambda: ls(f'requests/{REQ}/messages'), 5, 'the chat line about the call'); time.sleep(1)
    assert not any('Voice call' in t for t in screen()), 'a banner about the call that just ended'
    all_off(); shot('open_ended')

@check
def open_caller_calls_again():
    """App open: they give up and call again at once. No note about the first call covers the second one."""
    opened(); dial(); find('Decline', 8); tell(OTHER, 'hangup'); c = dial(); until(lambda: state(ME)['ringing'] == c, 6, 'the app to ring again')
    shot('open_called_again'); time.sleep(0.6); assert state(ME)['note'] == 'false', 'a note about the first call lies over the second one'
    tap('Accept'); both_talk(); assert state(ME)['call'] == c; tell(ME, 'hangup'); both_ended(); all_off()
    time.sleep(1.5); assert state(ME)['note'] == 'false', 'a note about the first call, after they have talked'
    assert not get(f'requests/{REQ}').get('last_message') or get(f'requests/{REQ}')['last_message']['text'] == 'Missed voice call', 'an answered call counts as unread'

@check
def closed_answer():
    """App closed: Answer on the banner goes straight to the call, never the splash or home screen."""
    for saved in (True, False):
        opened(); closed(saved); c = dial(); rings_outside(c); time.sleep(0.7); shot('closed_banner'); tap('Answer')
        for i in range(6):
            shot(f'closed_answer_{saved}_{i}')
            s = ' '.join(screen())
            assert 'My Page' not in s and 'Send me a code' not in s, 'another screen of the app showed first'
            if phase(ME) == 'active': break
        both_talk(); one_app(); assert cards() == 1, f'{cards()} entries in the recent apps'; assert mic() == 'live', f'mic {mic()}'
        tap('End call'); both_ended('hungUp', 'hungUp')

@check
def opened_again_later():
    """A call answered with the app closed. Later Android has closed the app to save memory, and they open it: the home page, not that old call."""
    opened(); closed(); c = dial(); rings_outside(c); time.sleep(0.7); tap('Answer'); both_talk(); tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')
    closed(); opened()

@check
def closed_decline():
    """App closed: Decline reaches the caller."""
    opened(); closed(); c = dial(); rings_outside(c); time.sleep(0.7); tap('Decline')
    until(lambda: phase(OTHER) == 'ended', 12, 'the caller to be told'); assert state(OTHER)['end'] == 'declined', state(OTHER)
    until(silent, 4, 'silence')

@check
def closed_caller_gives_up():
    """App closed: the ringing stops as soon as the caller gives up."""
    opened(); closed(); c = dial(); rings_outside(c); tell(OTHER, 'hangup'); push('call_ended', c, status='missed')
    until(silent, 4, 'silence'); assert status(c) == 'missed', status(c)

@contextlib.contextmanager
def slow_queue():
    """Android 10 to 13 hand most messages between apps over one by one, and one slow app holds up all others: after a restart, during a Play services update. It lets go after 60 s."""
    slow, pkg = 'com.android.providers.calendar/.CalendarReceiver', 'com.android.providers.calendar'
    sh(f'am broadcast -n {slow} -a lab.wake'); sh(f'kill -STOP $(pidof {pkg})')
    try:
        sh(f'am broadcast -n {slow} -a lab.wait >/dev/null 2>&1 &'); time.sleep(1); t = time.time(); yield t
        print(f'    done in {time.time() - t:.0f}s'); assert time.time() - t < 55, 'too slow to say anything: Android had let go by then'
    finally: sh(f'kill -CONT $(pidof {pkg}); am force-stop {pkg}')

@check
def busy_phone():
    """Android busy with other apps' messages, app closed: a call rings, connects and ends at once all the same."""
    opened(); closed()
    with slow_queue() as t:
        c = dial(); rings_outside(c); print(f'    rings {time.time() - t:.1f}s after the call'); tap('Answer'); both_talk(); until(lambda: ONGOING in notes(), 5, 'the notification of the call')
        tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp'); all_off()

@check
def busy_phone_buttons():
    """Android busy with other apps' messages: Decline on the banner and on the locked phone, and "Hang up" on the notification, work at once."""
    opened(); closed()
    with slow_queue():
        c = dial(); rings_outside(c); time.sleep(0.7); tap('Decline'); until(silent, 4, 'silence after Decline on the banner'); until(lambda: phase(OTHER) == 'ended', 12, 'the caller to be told')
    lock()
    with slow_queue():
        c = dial(); rings_outside(c); tap_page('Decline'); until(silent, 4, 'silence after Decline on the locked phone'); until(lambda: phase(OTHER) == 'ended', 12, 'the caller to be told')
    unlock(); opened(); dial(); tap('Accept', 10); both_talk(); home(); time.sleep(1)
    with slow_queue(): tap_note(hang_up=True); both_ended('hungUp', 'hungUp', 6); sh('cmd statusbar collapse')

@check
def closed_nobody_answers():
    """App closed, caller's phone dead: rings 45 seconds, then stops by itself as a missed call."""
    opened(); closed(); put(f'requests/{REQ}/calls/dead', {'caller_uid': OTHER, 'callee_uid': ME, 'caller_name': 'Priya Sharma', 'status': 'ringing',
        'offer': {'type': 'offer', 'sdp': 'v=0'}, 'created_at': now(), 'purge_at': now(600000)})
    t = time.time(); rings_outside('dead'); time.sleep(38); assert not silent(), 'stopped too early'
    until(silent, 15, 'the ringing to stop'); print(f'    stopped after {time.time() - t:.0f}s')
    until(lambda: status('dead') == 'missed', 8, 'a missed call')

@check
def late_push():
    """A late alert never rings for a finished call, and still rings for one that is waiting. If only the clocks agree, nothing is left behind."""
    opened(); closed(); c = dial(); tell(OTHER, 'hangup'); until(lambda: status(c) == 'missed', 5, 'the call to be over')
    push('call', c, late=20); end = time.time() + 10
    while time.time() < end: assert silent(), 'it rang for a finished call'
    closed(); push('call', c); time.sleep(6); until(silent, 6, 'silence')
    closed(); lock(); push('call', c); time.sleep(8); assert silent() and not page_open(), 'the full-screen call stays'; unlock()
    closed(); c = dial(); push('call', c, late=20); until(lambda: phone_rings() and RINGING in notes(), 15, 'the phone to ring'); time.sleep(0.7); tap('Decline')

@check
def locked_answer():
    """Locked with a PIN: full-screen call, Answer works without the PIN, only the call shows, and the lock is back after it."""
    opened(); closed(); lock(); c = dial(); rings_outside(c); page_up(); assert awake()
    shot('locked_ringing'); tap_page('Answer'); both_talk(20); assert locked(), 'the phone was unlocked'
    assert mic() == 'live', f'mic {mic()}'; shot('locked_talking')
    s = ' '.join(screen()); assert 'End call' in s and 'My Page' not in s, s[:300]
    key('BACK'); time.sleep(1); s = ' '.join(screen()); assert 'My Page' not in s and 'Requests' not in s, 'the app shows on a locked phone'
    tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp'); time.sleep(4); shot('locked_after')
    s = ' '.join(screen()); assert locked() and 'My Page' not in s, 'the app shows on a locked phone'

@check
def locked_decline():
    """Locked: Decline reaches the caller."""
    opened(); closed(); lock(); c = dial(); rings_outside(c); tap_page('Decline'); until(lambda: phase(OTHER) == 'ended', 12, 'the caller to be told'); assert state(OTHER)['end'] == 'declined', state(OTHER); until(silent, 4, 'silence')

@check
def locked_caller_calls_again():
    """Locked: the full-screen call closes with the ringing. When they give up and call again at once, Answer takes that new call."""
    opened()
    for away in (closed, home):
        away(); time.sleep(1); lock(); c = dial(); rings_outside(c); page_up(); tell(OTHER, 'hangup'); push('call_ended', c, status='missed')
        until(silent, 4, 'silence'); until(lambda: not page_open(), 3, 'the full-screen call to close')
        c = dial(); rings_outside(c); tap_page('Answer'); both_talk(20); assert state(ME)['call'] == c, f'answered {state(ME)["call"]}, not {c}'
        s = ' '.join(screen()); assert 'End call' in s, f'the microphone is on and the screen shows: {s[:200]}'
        assert RINGING not in notes() and not page_open(), 'it still rings'; one_app(); tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp'); all_off(); time.sleep(3); assert locked(); unlock(); opened()

@check
def dead_call_left_behind():
    """Their phone died while it rang, and they call again: the old call, which still counts as ringing, never takes over the new one."""
    opened(); closed(); put(f'requests/{REQ}/calls/dead', {'caller_uid': OTHER, 'callee_uid': ME, 'caller_name': 'Priya Sharma', 'status': 'ringing',
        'offer': {'type': 'offer', 'sdp': 'v=0'}, 'created_at': now(), 'purge_at': now(600000)})
    c = dial(); rings_outside(c); time.sleep(0.7); tap('Answer'); both_talk(); time.sleep(4)
    assert state(ME)['call'] == c and phase(ME) == phase(OTHER) == 'active', state(ME)
    tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')

@check
def locked_app_was_open():
    """Locked while the app was on the screen: still rings, still answers."""
    opened(); lock(); time.sleep(2); c = dial(); rings_outside(c)
    tap_page('Answer'); both_talk(20); assert locked(); one_app()
    s = ' '.join(screen()); assert 'End call' in s and 'My Page' not in s, s[:300]
    tap('End call'); both_ended('hungUp', 'hungUp')

@check
def locked_full_screen_refused():
    """Full-screen calls refused (Android 14+): the phone still rings, the lock screen shows the call, and the chat offers the way to allow them."""
    opened(); closed()
    if sdk() < 34:  # nobody can refuse them there: the call is always full screen, and the chat has nothing to say about it
        lock(); c = dial(); rings_outside(c); page_up(); tell(OTHER, 'hangup'); push('call_ended', c, status='missed'); until(silent, 4, 'silence'); until(lambda: not page_open(), 3, 'the full-screen call to close')
        unlock(); opened(); tell(ME, f'show chat {REQ}'); find('(input)'); time.sleep(2); s = screen(); shot('full_screen_no_note'); assert not any('only as a small banner' in t for t in s), list(s); return
    sh(f'appops set {PKG} USE_FULL_SCREEN_INTENT deny')
    try:
        lock(); c = dial(); rings_outside(c); key(224); time.sleep(1); find('Priya Sharma'); shot('locked_refused'); tell(OTHER, 'hangup')
        push('call_ended', c, status='missed'); until(silent, 4, 'silence')
        unlock(); opened(); tell(ME, f'show chat {REQ}'); find('While this phone is locked, a call shows only as a small banner.'); shot('full_screen_refused_note')
        tap('Allow'); until(lambda: 'settings' in top(), 5, "the phone's own page for it"); shot('full_screen_settings')
    finally: sh(f'appops set {PKG} USE_FULL_SCREEN_INTENT allow; am force-stop com.android.settings')

@check
def background_answer():
    """Another app on the screen: a banner, Answer, and exactly one call screen. A late "it's over" from the server doesn't cut the call."""
    opened(); home(); time.sleep(2); c = dial(); rings_outside(c); assert '6' not in sounds() or phone_rings(); shot('background_banner')
    tap('Answer'); both_talk(); shot('background_talking'); one_app()
    push('call_ended', c, status='missed'); time.sleep(3); assert phase(ME) == 'active', f'a late message ended the call: {state(ME)}'
    tap('End call'); both_ended('hungUp', 'hungUp')
    find('My Page', 6); shot('background_after')

@check
def answer_as_they_give_up():
    """Locked phone, Answer in the second the caller gives up and calls again: that new call rings or connects, and is never declined or lost by itself."""
    opened()
    # Answer, `late` seconds until they hang up, `gap` until they call again; on a busy phone the first call's page takes over a second to leave
    for away, late, gap, busy_phone in ((closed, 0.25, 2.2, False), (closed, 0, 0.2, False), (home, 0.15, 0.6, False), (home, 0.15, 0.6, True), (home, 0.15, 0.9, True)):
        away(); time.sleep(1); lock(); a = dial(); rings_outside(a); page_up(); w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1])
        if busy_phone: sh('for i in 1 2 3 4 5; do (timeout 14 sh -c "while :; do :; done" >/dev/null 2>&1 &); done')
        touch = threading.Thread(target=lambda: sh(f'input tap {int(w * 0.82)} {int(h * 0.865)}')); touch.start()
        time.sleep(late); tell(OTHER, 'hangup'); push('call_ended', a, status='missed'); touch.join(); time.sleep(gap); b = dial(); push('call', b)
        talks = lambda: state(ME).get('call') == b and phase(ME) == 'active'
        until(lambda: talks() or phone_rings() and RINGING in notes(), 20, f'the second call to ring or connect ({away.__name__}, {late}, {gap}, busy phone {busy_phone})'); time.sleep(2)
        assert not (state(ME).get('rings') == 'true' and RINGING in notes()), 'it rings in the app and outside at once'
        if not talks():  # Android shows no full-screen call over an app that is on the screen: then a card on the lock screen opens it
            for _ in range(5):  # on a slow phone the page itself is still on its way
                if page_open(): break
                time.sleep(1)
            else: tap('Rakta Bandhan voice call')
            page_up()
        assert status(b) in ('ringing', 'accepted'), f'the second call became {status(b)}'
        tell(OTHER, 'hangup'); push('call_ended', b, status='missed'); until(lambda: not page_open(), 8, 'the ringing page to close'); all_off()
        for x in calls(): delete(f'requests/{REQ}/calls/{x}')
        closed(); unlock(); opened()  # it rightly stays on "It ended before you answered"

@check
def background_then_opened():
    """Rings outside, but the person opens the app by its icon: it goes on ringing there, and nothing was declined."""
    opened(); home(); time.sleep(2); c = dial(); rings_outside(c); sh(f'am start -n {PKG}/.MainActivity'); find('Accept', 8)
    time.sleep(1); assert status(c) == 'ringing', f'opening the app made it {status(c)}'; until(lambda: RINGING not in notes(), 3, 'the banner to go')
    tap('Accept'); both_talk(); tell(ME, 'hangup'); both_ended('hungUp', 'hungUp')

@check
def shade_open():
    """The notification shade is pulled down over the open app: it must still ring."""
    opened(); sh('cmd statusbar expand-notifications'); time.sleep(1.5); dial()
    try: until(lambda: '6' in sounds() or phone_rings(), 6, 'ringing')
    finally: sh('cmd statusbar collapse')
    tap('Accept', 8); both_talk(); tell(ME, 'hangup'); both_ended()

@check
def lock_while_talking():
    """Locking the phone, and opening another app, leave the call and the microphone on."""
    opened(); dial(); tap('Accept', 10); both_talk()
    lock(); time.sleep(8); assert mic() == 'live', f'locked: mic {mic()}'; both_talk()
    unlock(); home(); time.sleep(8); assert mic() == 'live', f'another app: mic {mic()}'; both_talk(); assert ONGOING in notes(), notes()
    tap_note(); until(lambda: 'MainActivity' in top(), 5, 'the app to open'); time.sleep(2); find('End call'); tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')

@check
def hang_up_from_notification():
    """"Hang up" on the ongoing-call notification ends it for both."""
    opened(); dial(); tap('Accept', 10); both_talk(); home(); time.sleep(1); tap_note(hang_up=True)
    both_ended('hungUp', 'hungUp'); sh('cmd statusbar collapse'); until(lambda: not notes(), 4, 'the notification to go')

def task():
    """The app's place in the list of recent apps."""
    x = [l for l in sh('dumpsys activity activities').splitlines() if re.search(r'\* Task(Record)?\{.*' + re.escape(PKG), l)]
    return x and re.search(r'StackId=(\d+)' if sdk() < 30 else r'#(\d+)', x[0])[1]

@check
def swiped_away_while_talking():
    """Swiping the app away hangs up: the other person hears it end and no notification stays."""
    opened(); c = dial(); tap('Accept', 10); both_talk()
    ways = iter((150, 300, 'clear', 600, 'clear') + (0,) * 40)
    def away():  # a swipe is lost while the list still slides in, or when too quick for a slow phone
        if 'MainActivity' in top(): key('APP_SWITCH')
        time.sleep(1.5); how = next(ways)
        if how == 'clear': sh('input swipe 300 1200 950 1200 300'); time.sleep(1.5); sh('input tap 222 1158')  # "Clear all", left of the last app
        elif how: sh(f'input swipe 540 1200 540 100 {how}')
        elif x := task(): home(); time.sleep(1.5); print('    removed by command, as the swipe does it:', sh(f'am stack remove {x}'))  # home first: the open list holds on to the app
        try: until(lambda: not notes(), 2.5, ''); print('    gone after:', how or 'the command'); return True
        except AssertionError: return False
    until(away, 60, 'the app to be swiped away'); until(lambda: phase(OTHER) == 'ended', 12, 'the other person to hear it end'); print('    other side:', state(OTHER)['end'], '| document', status(c))
    until(lambda: not notes(), 6, 'the notification to go'); home()

@check
def killed_while_talking():
    """The phone dies mid-call: the other person sees "Reconnecting", then the call ends by itself."""
    opened(); dial(); tap('Accept', 10); both_talk(); sh(f'kill -9 {pid()}')
    until(lambda: phase(OTHER) == 'reconnecting', 15, 'Reconnecting'); until(lambda: phase(OTHER) == 'ended', 35, 'the call to end'); assert state(OTHER)['end'] == 'lost', state(OTHER)
    opened(); until(lambda: not notes(), 6, 'no call left on the phone')

@check
def offline_end():
    """No internet when tapping End: over on this phone at once; the other side ends by itself."""
    opened(); dial(); tap('Accept', 10); both_talk()
    try:
        online(False); time.sleep(1); t = time.time(); tap('End call'); until(lambda: mic() == 'off', 5, 'the microphone to stop'); print(f'    microphone off {time.time() - t:.1f}s after the tap')
        until(lambda: not notes(), 2, 'the notification to go'); until(lambda: phase(OTHER) == 'ended', 45, 'the other side to end')
    finally: online(True)

@check
def offline_decline():
    """No internet when tapping Decline: silent at once; the caller hears it as soon as the phone is back online."""
    opened(); dial(); find('Decline', 8)
    try:
        online(False); time.sleep(1); tap('Decline'); until(silent, 4, 'silence')
    finally: online(True)
    until(lambda: phase(OTHER) == 'ended', 30, 'the caller to be told'); print('    caller sees:', state(OTHER)['end'])

@check
def network_change():
    """The network drops for a few seconds (a lift, Wi-Fi to mobile data): Reconnecting, then sound again."""
    opened(); dial(); tap('Accept', 10); both_talk()
    try: online(False); until(lambda: phase(OTHER) == 'reconnecting', 15, 'Reconnecting')
    finally: online(True)
    both_talk(30); tell(ME, 'hangup'); both_ended()

@check
def hang_up_at_once():
    """Hung up within the first second, at any moment of it: nothing stays on the phone, and the next call just works."""
    opened()
    for ms in range(100, 700, 25):
        for c in calls(): delete(f'requests/{REQ}/calls/{c}')  # the server refuses the fifth unanswered call
        tell(ME, f'call {REQ} 0 {ms}')
    time.sleep(3); all_off()
    tell(ME, 'call'); until(lambda: state(OTHER)['rings'] == 'true', 10, 'the browser to ring'); assert 'MainActivity' in top(), f'{top()} covers the call'
    tell(OTHER, 'answer'); both_talk(); tell(ME, 'hangup'); both_ended('hungUp', 'hungUp'); all_off()

@check
def both_call_at_once():
    """Both tap Call in the same second: one call, both in it, and Android has nothing to ask ("Placing this call will end your…")."""
    opened()
    for lead in (0, 100, 200, 300, 400, 600):  # the phone's head start, in milliseconds
        adb('logcat', '-c'); at = int((time.time() + 1.5) * 1000); ts = [threading.Thread(target=tell, args=(u, f'call {REQ} {at + wait}')) for u, wait in ((ME, 0), (OTHER, lead))]
        for t in ts: t.start()
        for t in ts: t.join()
        both_talk(20); assert state(ME)['call'] == state(OTHER)['call'], 'two different calls'
        assert sum(v['status'] in ('ringing', 'accepted') for v in calls().values()) == 1, calls()
        told = adb('logcat', '-d').count('Telecom placeCall id='); assert told <= 1 and 'MainActivity' in top(), f'Android was told {told} times (phone {lead} ms earlier); on the screen: {top()}'
        tell(ME, 'hangup'); both_ended('hungUp', 'hungUp'); time.sleep(3)

@check
def answer_and_hang_up_together():
    """Answer and hang-up in the same second, either one first: both phones end up out of the call."""
    opened()
    for first in (0.6, 0.4, 0.3, 0.2, 0.1, 0, -0.2, -0.5):  # the answer's head start, in seconds
        for c in calls(): delete(f'requests/{REQ}/calls/{c}')  # the server refuses the fifth unanswered call
        c = dial(); find('Accept', 8)
        ts = [threading.Timer(max(0, wait), tell, args=(u, d)) for u, d, wait in ((ME, 'answer', -first), (OTHER, 'hangup', first))]
        for t in ts: t.start()
        for t in ts: t.join()
        until(lambda: phase(OTHER) == 'ended' and state(ME)['live'] == state(ME)['rings'] == 'false', 15, f'both to be out of it (phone {state(ME)}, browser {state(OTHER)})')
        all_off(); assert silent(), 'it still rings'; print('    answered in the app:', state(ME)['call'] == c, '| browser:', state(OTHER)['end'], '| document:', status(c)); time.sleep(2)

@check
def busy():
    """A second caller while talking: they are told so, this phone never rings, this call goes on, and their missed call shows after it."""
    person('lab_third', 'Meena Iyer', 'A+'); match('lab_req2', 'lab_third', 'Meena Iyer')
    with browser('?as=lab_third'):
        opened(); opened('lab_third'); dial(); tap('Accept', 10); both_talk()
        tell('lab_third', 'call lab_req2'); second = until(lambda: next(iter(calls('lab_req2')), None), 6, 'the second call'); push('call', second, rid='lab_req2', caller='lab_third', name='Meena Iyer')
        until(lambda: phase('lab_third') == 'ended', 8, 'the second caller to be told'); assert state('lab_third')['end'] == 'busy', state('lab_third')
        time.sleep(1); assert silent(), 'it rang during the call'; both_talk(); assert state(ME)['note'] == 'false', 'a note over the call'
        tell(ME, 'hangup'); both_ended(); until(lambda: state(ME)['note'] == 'true', 4, 'the note about the missed call'); shot('busy_note')
    for r in (f'requests/lab_req2/calls/{second}', 'requests/lab_req2'): delete(r)

@check
def match_ends():
    """The request is cancelled while they talk: the call ends for both."""
    opened(); dial(); tap('Accept', 10); both_talk(); update(f'requests/{REQ}', {'status': 'cancelled', 'cancelled_at': now()}); both_ended(secs=10)
    all_off()

@check
def blocked_while_ringing():
    """Blocked while it rings: silence, and the caller's call ends."""
    opened(); c = dial(); find('Accept', 8); update(f'requests/{REQ}', {'chat_closed_by': ME, 'chat_closed_at': now()})
    until(lambda: phase(OTHER) == 'ended', 10, 'the caller to end'); until(silent, 6, 'silence'); print('    document:', status(c))

@check
def wrong_clock():
    """The phone's clock is a day off: it still rings and answers."""
    opened(); sh('settings put global auto_time 0')
    try:
        for days in (1, -1):
            sh(f'date @{int(time.time()) + days * 86400} >/dev/null'); time.sleep(1); dial(); tap('Accept', 12); both_talk(); tell(ME, 'hangup'); both_ended()
    finally: sh(f'date @{int(time.time())} >/dev/null; settings put global auto_time 1')

@check
def normal_call_during():
    """A normal phone call comes in and is answered: ours goes on hold, never both at once. Whoever ends that call, ours is back by itself, with both voices."""
    opened(); dial(); tap('Accept', 10); both_talk()
    def normal_call():
        for again in range(4):
            adb('emu', 'gsm', 'call', '5551234'); time.sleep(3 + again); shot('sim_ringing')
            if sdk() > 29: key(5)
            else: sh('input tap %d %d' % until(lambda: shot('sim_ringing') or spot('sim_ringing', GREEN, 5000), 15, 'the banner of the normal call'))  # "Answer": the call key goes past Android 10's own rule that the other call is held first
            try: return until(lambda: sorted(on_phone()) == ['ACTIVE', 'ON_HOLD'], 6, 'one call to be on and one on hold')
            except AssertionError:
                if '5551234' in adb('emu', 'gsm', 'list'): raise
                if again == 3: raise PhoneBroken('the simulated network drops or loses every normal call')
                print('    the simulated network dropped the normal call as it was answered: once more'); until(lambda: on_phone() == ['ACTIVE'], 6, 'ours to go on')
    try:
        for who in ('they', 'we'):
            if who == 'we' and sdk() == 29:  # its phone app shows no banner for a second normal call while ours is still on
                tell(ME, 'hangup'); both_ended(); all_off(); sh('am force-stop com.android.dialer'); time.sleep(2); dial(); tap('Accept', 10); both_talk()
            normal_call(); until(lambda: state(OTHER)['hold'] == 'true', 4, 'the other person to be told of the hold'); shot('sim_answered')
            end = time.time() + 6  # the call plugin took ours back 2 seconds later, over the normal one
            while time.time() < end: assert sorted(on_phone()) == ['ACTIVE', 'ON_HOLD'] and ours_on_phone() == ['ON_HOLD'], f'our call took over the normal one: {phone_list()[:600]}'; time.sleep(0.5)
            adb('emu', 'gsm', 'cancel', '5551234') if who == 'they' else key(6)
            until(lambda: len(on_phone()) == 1, 6, 'the other call to be over')
            try: until(lambda: on_phone() == ['ACTIVE'], 5, f'our call to be back after {who} hung up')
            except AssertionError:
                if who == 'they': raise
                shot('sim_resume'); tap('Resume'); print('    back by hand')  # Android 14 neither gives it back nor tells us, nor does any version that never showed the normal call
                until(lambda: on_phone() == ['ACTIVE'], 6, 'our call to be back after "Resume"')
            until(lambda: state(OTHER)['hold'] == 'false', 6, 'the other person to be told that it goes on')
            until(lambda: mic() == 'live', 5, f'the microphone to be on again after {who} hung up'); both_talk(); shot(f'sim_after_{who}')
    finally: adb('emu', 'gsm', 'cancel', '5551234')  # else it rings through every check after this
    tell(ME, 'hangup'); both_ended()

@check
def silent_mode():
    """On vibrate the phone only vibrates, on silent it does neither, with the app open or closed. The call shows all the same, and Answer works."""
    try:
        for mode, shakes in (('VIBRATE', True), ('SILENT', False)):
            if shakes and 'mHasVibrator=false' in sh('dumpsys audio'): continue  # the simulated Android 10: such a phone has no vibrate mode
            ringer(mode); opened(); dial(); find('Accept', 8)
            assert sounds() <= {'6'} and vibrates() == shakes, f'{mode}, open: sounds {sounds()}, vibrates {vibrates()}'  # '6': Android mutes ringtones itself
            tap('Accept'); both_talk(); assert not vibrates(); tell(ME, 'hangup'); both_ended()
            closed(); c = dial(); push('call', c); until(lambda: RINGING in notes(), 12, 'the banner'); time.sleep(1)
            assert not phone_rings() and vibrates() == shakes, f'{mode}, closed: rings {phone_rings()}, vibrates {vibrates()}'
            tap('Answer'); both_talk(); assert not vibrates(); tell(ME, 'hangup'); both_ended()
    finally: ringer('NORMAL')

@check
def no_microphone():
    """Microphone refused: the call says so and offers the fix; the caller is not left waiting."""
    opened()
    try:
        refused('RECORD_AUDIO'); opened(); dial(); tap('Accept', 10); until(lambda: phase(ME) == 'ended', 10, 'the phone to stop'); assert state(ME)['end'] == 'noMic', state(ME); shot('no_mic')
        until(lambda: phase(OTHER) == 'ended', 8, 'the caller to be told'); print('    says:', ' | '.join(screen())[:200])
    finally: refused('RECORD_AUDIO', False)

@check
def two_phones():
    """One account on two phones: both ring, the first answer gets the call, and the other phone stops and stays out of it."""
    with browser(f'?as={ME}&name={SECOND}'):
        opened(); opened(SECOND)
        dial(); find('Accept', 8); until(lambda: state(SECOND)['rings'] == 'true', 6, 'the second phone to ring')
        tap('Accept'); both_talk(); until(lambda: state(SECOND)['rings'] == 'false', 4, 'the second phone to stop'); assert phase(SECOND) == 'none', state(SECOND)
        tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')
        def talking(u): return (state(u)['call'], state(u)['phase']) == (c, 'active')
        def out(u): s = state(u); return s['live'] == s['rings'] == 'false' and (s['call'] != c or s['end'] == 'elsewhere')  # another call id: it had stopped ringing before the tap
        both_ring = lambda: until(lambda: state(ME)['rings'] == state(SECOND)['rings'] == 'true', 10, 'both phones to ring')  # not read off the screen: with two browsers on one machine that froze the simulated phone
        c = dial(); both_ring(); tell(SECOND, 'answer')  # no race: only that these two can hold a call
        until(lambda: phase(OTHER) == 'active' and talking(SECOND), 15, 'the second phone to be connected'); until(lambda: out(ME), 6, 'the first phone to stop'); time.sleep(6)
        assert phase(OTHER) == 'active' and talking(SECOND), 'the second phone and the caller lose each other without any race'
        tell(OTHER, 'hangup'); until(lambda: not talking(SECOND), 8, 'the call to end')
        early, late, winners = -4, 4, set()  # below 0 the second phone goes first
        for _ in range(6):  # closes in on the head start at which both answers reach the server together
            wait = (early + late) / 2; c = dial(); both_ring()
            ts = [threading.Timer(w, tell, args=(u, 'answer')) for u, w in ((ME, max(0, -wait)), (SECOND, max(0, wait)))]
            for t in ts: t.start()
            for t in ts: t.join()
            until(lambda: phase(OTHER) == 'active' and talking(ME) != talking(SECOND), 20, 'one phone in the call and the other out of it')
            winner, loser = (ME, SECOND) if talking(ME) else (SECOND, ME); winners.add(winner); print(f'    {wait:.2f}s, answered on:', winner)
            early, late = (early, wait) if winner == ME else (wait, late)
            until(lambda: out(loser), 6, f'the slower phone to be told ({loser}: {state(loser)})'); time.sleep(1); assert talking(winner) and phase(OTHER) == 'active', f'the slower phone cut the call off: {state(winner)}'
            tell(OTHER, 'hangup'); until(lambda: not talking(ME) and not talking(SECOND), 8, 'the call to end')
        assert len(winners) == 2, f'only {winners} ever won: the two answers never came close'

@check
def notifications_refused():
    """Notifications refused: Android 14+ still shows a call's banner, but without a sound; before that, nothing until the app is opened. Answer works, and the chat says why it doesn't ring."""
    notifications(False)
    try:
        opened(); closed(); c = dial(); push('call', c)
        if sdk() < 34: time.sleep(8); shot('notifications_refused_nothing'); assert silent(), 'it rings: then the note in the chat is wrong'; sh(f'am start -n {PKG}/.MainActivity'); tap('Accept', 25)
        else:
            until(lambda: RINGING in notes(), 12, 'the banner'); time.sleep(0.7); shot('notifications_refused_banner')
            assert not phone_rings(), 'it rings: then the note in the chat is wrong'; tap('Answer')
        both_talk(20); one_app()
        home(); time.sleep(8); assert mic() == 'live', f'another app: mic {mic()}'; both_talk(); tell(OTHER, 'hangup'); both_ended('hungUp', 'hungUp')
        opened(); tell(ME, f'show chat {REQ}'); find('Notifications are off, so this phone can’t ring when Priya calls.'); shot('notifications_refused')
        tap('Turn on'); find('Notifications are still off.')
    finally: notifications(True)

@check
def log_out_while_talking():
    """Logging out during a call ends it for both."""
    opened(); dial(); tap('Accept', 10); both_talk(); tell(ME, 'logout'); tap('Log out'); both_ended('hungUp', 'hungUp'); find('Send me a code', 10); all_off()

@check
def delete_account_while_talking():
    """Deleting the account during a call ends it for both, and the request goes back to other donors."""
    opened(); dial(); tap('Accept', 10); both_talk(); tell(ME, 'delete', 40); both_ended('hungUp', 'hungUp'); all_off()
    assert get(f'donors/{ME}') is None, 'the account is still there'; r = get(f'requests/{REQ}'); assert r['status'] == 'open' and not r.get('matched_donor_id'), r
    time.sleep(5)  # the server clears up after a deleted account; the next check's person must not be caught in it

@check
def suspended_while_talking():
    """An admin suspends the account during a call: it ends for both, the app leaves for the sign-in page and says why, and the request goes back to other donors."""
    opened(); dial(); tap('Accept', 10); both_talk()
    try:
        update(f'donors/{ME}', {'is_banned': True}); both_ended(); find('This account has been suspended', 12); shot('suspended'); all_off()
        until(lambda: get(f'requests/{REQ}')['status'] == 'open', 10, 'the request to go back to other donors')
    finally: update(f'donors/{ME}', {'is_banned': False}); time.sleep(4)  # the server switches the sign-in off, and on again

# ---------------------------------------------------------------- running them

HOOK = '''<script>
const Real = RTCPeerConnection, made = [];
window.RTCPeerConnection = class extends Real { constructor(...a) { super(...a); made.push(this); } };
setInterval(async () => {
  const pc = made.at(-1); if (!pc || pc.connectionState === 'closed') return;
  const r = { state: pc.connectionState };
  (await pc.getStats()).forEach(s => {
    if (s.type === 'inbound-rtp') r.in = String(s.bytesReceived);
    if (s.type === 'outbound-rtp') r.out = String(s.bytesSent);
  });
  fetch('%s/lab_state/web_stats', { method: 'PATCH', headers: { Authorization: 'Bearer owner', 'Content-Type': 'application/json' },
    body: JSON.stringify({ fields: Object.fromEntries(Object.entries(r).map(([k, v]) => [k, { stringValue: v }])) }) });
}, 700);
</script>''' % DOCS

class Page(http.server.SimpleHTTPRequestHandler):
    """The web build, with a line added that reports the sound WebRTC really carries."""
    def do_GET(self):
        if self.path.split('?')[0] not in ('/', '/index.html'): return super().do_GET()
        body = open(os.path.join(self.directory, 'index.html'), encoding='utf-8').read().replace('<head>', '<head>' + HOOK, 1).encode()
        self.send_response(200); self.send_header('Content-Type', 'text/html'); self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

def serve():
    threading.Thread(target=http.server.ThreadingHTTPServer(('127.0.0.1', PORT), functools.partial(Page, directory=WEB)).serve_forever, daemon=True).start()

@contextlib.contextmanager
def browser(query=''):
    """A Chrome of its own (its own sign-in), with a fake microphone."""
    profile = tempfile.mkdtemp(prefix='call_lab_')
    p = subprocess.Popen([CHROME, '--headless=new', '--user-data-dir=' + profile, '--no-first-run', '--use-fake-device-for-media-stream',
        '--use-fake-ui-for-media-stream', '--autoplay-policy=no-user-gesture-required', '--disable-background-timer-throttling', '--disable-renderer-backgrounding',
        '--window-size=430,900', f'http://127.0.0.1:{PORT}/{query}'], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try: yield
    finally:
        p.kill(); p.wait(); time.sleep(0.5); shutil.rmtree(profile, ignore_errors=True)

def reset():
    """Whatever the last check left: calls, ringing, a locked or offline phone."""
    if state(OTHER).get('live') == 'true': tell(OTHER, 'hangup')
    if on_phone(): sh(f'kill -9 {pid()}'); time.sleep(2)  # force-stopped with a call on, the app can't reach Android's call list again before a restart
    if re.search('com.google.android.gms/|photopicker', top()): key('BACK'); time.sleep(1)  # Google's question, or its photos, stay on top of the closed app, and opening the app only brings that back
    sh(f'am force-stop {PKG}; cmd statusbar collapse'); online(True); unlock(); seed()

class PhoneBroken(Exception): """The simulated phone no longer does its part: start it again."""

def hangs():
    """How often Android itself stood still. The simulated phone's GPS part can lock it up when the app is killed or asks where it is; until a restart no check says anything about the app."""
    try: return -1 if 'DUMP TIMEOUT' in sh('dumpsys -t 6 location | tail -3') else int(sh("dumpsys dropbox | grep -cE 'system_server_(anr|pre_watchdog|watchdog)'")) + int(sh('logcat -d -s Watchdog:I | grep -c WAITED_'))
    except (subprocess.TimeoutExpired, ValueError): return -1

def run(words, reset):
    """The checks, one after another, each after a [reset]. Returns those that failed, and whether the phone froze."""
    unknown = [w for w in words if not any(w in name for name in CHECKS)]; assert not unknown, f'no such check: {unknown}'
    failed, before, hung = [], hangs(), False
    for name, f in CHECKS.items():
        if words and name not in words and not any(w in name for w in words if w not in CHECKS): continue  # a whole name, or a part of several
        if hung: failed.append(name); print(f'      {name}: not run, the phone froze'); continue
        t = time.time()
        try: reset(); f(); until(lambda: not on_phone(), 8, "Android's own list of calls to be empty"); print(f'PASS  {name} ({time.time() - t:.0f}s): {f.__doc__}')
        except Exception as e:
            failed.append(name)
            try: waiting('FAIL_' + name)
            except (subprocess.TimeoutExpired, OSError): pass
            hung = isinstance(e, PhoneBroken) or not 0 <= hangs() <= before; at = [s for s in traceback.extract_tb(e.__traceback__) if s.name == name][-1:]
            try: hung or (shot('FAIL_' + name), heard('FAIL_' + name))
            except subprocess.TimeoutExpired: hung = True
            print(f'{"FROZE" if hung else "FAIL "} {name} ({time.time() - t:.0f}s): {f.__doc__}\n      {type(e).__name__}: {e}', *(f'\n      line {s.lineno}: {s.line[:200]}' for s in at))
            try: print('      states:', {u: state(u) for u in (ME, OTHER, SECOND)}, 'calls:', {k: {a: v.get(a) for a in ('status', 'created_at', 'answered_at', 'ended_at')} for k, v in calls().items()})
            except Exception as x: print('      no states:', x)
            if hung: print('      THE PHONE ITSELF FROZE, not the app: start it again and run this and the rest')
        sys.stdout.flush()
    return failed, hung

def main(words):
    sys.stdout.reconfigure(encoding='utf-8')
    adb('root'); subprocess.run([ADB, '-s', SERIAL, 'wait-for-device'], timeout=60)
    sh(f'pm clear {PKG}')  # a saved sign-in is worthless once the Auth emulator has restarted
    for p in ('POST_NOTIFICATIONS', 'RECORD_AUDIO', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION'): sh(f'pm grant {PKG} android.permission.{p}')
    sh(f'svc power stayon true; locksettings set-pin {PIN}; settings put global window_animation_scale 0; settings put global transition_animation_scale 0'); adb('emu', 'geo', 'fix', '80.27', '13.08')
    for p in re.findall(r'package:(\S*camera\S*)', sh('pm list packages -d')): sh(f'pm enable {p}')  # no_camera_app puts it back, but a phone switched off within seconds of that forgets it
    sh('settings put system vibrate_when_ringing 1; settings put system ring_vibration_intensity 2')  # the person's own choice, off at first before Android 12 and on some simulated 12s
    sh('settings put global wifi_scan_always_enabled 1')  # else Google's "turn on device location" covers the app whenever Wi-Fi is off
    seed(); serve()
    try:
        with browser():
            opened(OTHER); opened(); end = time.time() + 15
            while time.time() < end and 'asked' not in google: screen()  # a new phone: before the checks, not in the middle of one
            failed, hung = run(words, reset)
            if not hung: reset()
    finally:
        try: sh(f'locksettings clear --old {PIN}')
        except subprocess.TimeoutExpired: pass
    print(f'\n{len(failed)} failed: {", ".join(failed)}' if failed else '\nAll passed')
    return 1 if failed else 0

if __name__ == '__main__': sys.exit(main(sys.argv[1:]))
