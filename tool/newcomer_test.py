"""Somebody new, with their own fingers only: signing in with the emailed code, registering, refusing every question, closing the app
on every page. The app without the test buttons (lab/plain.apk), on local Firebase emulators. EDGE_CASES.md sections 1, 2, 3, 18 and 19.

  python tool/newcomer_test.py                  every check
  python tool/newcomer_test.py code register    only the checks whose name contains one of these words

No email is sent here: the code is read from the local database.
"""
import hashlib
import edge_cases_test
from edge_cases_test import *

CHECKS.clear()
ALL = ('POST_NOTIFICATIONS', 'RECORD_AUDIO', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')

def start(): sh(f'am start -n {PKG}/.MainActivity')
def killed(): home(); time.sleep(1); sh(f'am force-stop {PKG}'); time.sleep(2); start()

def fresh(allowed=()):
    """A phone that has never seen the app, with these permissions already given."""
    online(True); sh(f'am force-stop {PKG}; pm clear {PKG}; input keyevent 224; wm dismiss-keyguard')
    for p in allowed: sh(f'pm grant {PKG} android.permission.{p}')
    time.sleep(2); start(); find('Send me a code', 40)  # at once, and Android's own clean-up takes the new one with it

def letter(mail):
    """What the server keeps about this address's code."""
    return 'login_codes/' + hashlib.sha256(f'email:{mail}'.encode()).hexdigest()[:40]
def code_of(mail): return until(lambda: (get(letter(mail)) or {}).get('dev_code'), 15, 'the code')
def later(mail): update(letter(mail), {'last_sent_ms': int(time.time() * 1000) - 60000})  # as if the half minute were over

def uid_of(mail):
    q = urllib.request.Request('http://127.0.0.1:9099/identitytoolkit.googleapis.com/v1/projects/rakta-bandhan-india/accounts:lookup', headers={'Authorization': 'Bearer owner', 'Content-Type': 'application/json'}, data=json.dumps({'email': [mail]}).encode())
    return (json.loads(urllib.request.urlopen(q, timeout=10).read()).get('users') or [{}])[0].get('localId')

def nobody_yet():
    """The people of the check before, or of a first try, are gone from the server: each check registers its own."""
    urllib.request.urlopen(urllib.request.Request('http://127.0.0.1:9099/emulator/v1/projects/rakta-bandhan-india/accounts', headers={'Authorization': 'Bearer owner'}, method='DELETE'), timeout=10).read()
    for c in ('usernames', 'donors', 'donors_public', 'login_codes'):
        for k in ls(c): delete(f'{c}/{k}')

def ask_code(mail, clear=False): write(mail, clear=clear); tap('Send me a code'); says('Enter your code', 20); time.sleep(1); return code_of(mail)
def enter(code): sh(f'input text {code}')  # the boxes have the keyboard from the start
def sign_in(mail): enter(ask_code(mail)); says('Your data, handled carefully', 30)
def agree(): press('I am 18 or older'); press('I agree, continue')

def button(label):
    """The button, not a headline with the same words."""
    for _ in range(9):
        n = next((n for n in nodes() if n['name'].startswith(label) and n['clickable'] == 'true' and n['y'] < size()[1] * .96), None)
        if n: return n
        swipe()
    raise AssertionError(f'no button "{label}"')

def fill(name, username, phone, group):
    """The form, from its top; the place comes from GPS."""
    says('Complete registration', 20); time.sleep(2); write(name); write(username, box=1); write(phone, box=2); press(group)

def sign_up(mail, name='Kavitha Raman', username='kavitha_r', group='O+'):
    """All the way into the app. Returns who they are now."""
    sign_in(mail); agree(); fill(name, username, '9123456780', group); touch(button('Complete registration')); s = says('Turn on alerts', 30); tap('Not now' if 'Not now' in s else 'Continue'); says('You’re registered', 15); tap('Continue to Rakta Bandhan'); find('My Page', 30); return uid_of(mail)

def papers(uid): return [get(f'{c}/{uid}') for c in ('donors', 'donors_public')]

# ---------------------------------------------------------------- the code (1)

@check
def bad_email():
    """No address, or half of one: told so, and no code is made."""
    wipe('login_codes'); fresh(); shot('new_login'); tap('Send me a code'); says('Enter a valid email address.')
    for bad in ('hello', 'hello@', 'me@example', 'me@example,com', 'a b@example.com'): write(bad, clear=True); tap('Send me a code'); says('Enter a valid email address.')
    shot('bad_email'); assert not ls('login_codes'), ls('login_codes')

@check
def wrong_code():
    """Five wrong tries, each with the tries left and empty boxes; then even the right code no longer works."""
    mail = 'wrong@example.com'; fresh(); right = ask_code(mail); shot('code_page'); wrong = '000000' if right != '000000' else '111111'
    for left in ('4 tries', '3 tries', '2 tries', '1 try'): enter(wrong); s = says(f'{left} left', 15); assert not any(n['text'] for n in nodes() if n.get('class') == 'android.widget.EditText'), 'the boxes are not empty'
    shot('wrong_code'); enter(wrong); says('Too many wrong tries. Ask for a new code.', 15); enter(right); says('Too many wrong tries', 15); shot('no_tries_left'); assert not uid_of(mail), 'they are signed in'

@check
def old_code():
    """After "Resend" the first code is refused; ten minutes later the second one too, with what to do."""
    mail = 'old@example.com'; fresh(); first = ask_code(mail); says('Resend code in'); shot('resend_wait'); until(lambda: 'Resend code' in screen(), 45, 'the button to ask again'); tap('Resend code'); says('A new code is on its way', 15); shot('resent'); second = code_of(mail); assert second != first or first is None
    enter(first); says('That code isn’t right', 15); update(letter(mail), {'expires_ms': int(time.time() * 1000) - 1000}); enter(second); says('This code has expired. Ask for a new one.', 15); shot('expired_code')

@check
def code_limits():
    """Again within half a minute: how long to wait. The ninth on one day: tomorrow. Twice tapped: one code."""
    mail = 'limits@example.com'; wipe('login_codes'); fresh(); write(mail); x, y = find('Send me a code'); sh(f'input tap {x} {y} & sleep 0.05; input tap {x} {y}; wait'); says('Enter your code', 20); time.sleep(2); assert get(letter(mail))['sends_today'] == 1, get(letter(mail))
    keyboard_off(); key('BACK'); says('Send me a code'); tap('Send me a code'); says('Please wait', 15); shot('too_soon'); later(mail); update(letter(mail), {'sends_today': 8}); tap('Send me a code'); says('Too many codes for this email today. Try again tomorrow.', 15); shot('eight_a_day')

@check
def pasted_code():
    """The whole code pasted: fills the six boxes and signs in."""
    mail, code = 'paste@example.com', '135790'; fresh(); write(code); held(place(), 'Select all'); pick('Cut'); time.sleep(9); ask_code(mail)
    update(letter(mail), {'code_hash': hashlib.sha256(f'rakta-bandhan-login-v1|{mail}|{code}'.encode()).hexdigest()}); shot('before_paste'); held(place(), 'Paste'); says('Your data, handled carefully', 30)

@check
def sign_in_offline():
    """No internet when asking for the code, and again when entering it: said so within seconds, and the same button works afterwards. The code stays in its boxes."""
    mail = 'offline@example.com'; fresh(); write(mail); told = ('onnection', 'internet')
    with no_internet(): t = time.time(); tap('Send me a code'); until(lambda: any(w in x for x in screen() for w in told), 40, 'the reason'); print(f'    told after {time.time() - t:.0f}s'); shot('offline_ask'); assert can_press('Send me a code')
    time.sleep(3); tap('Send me a code'); says('Enter your code', 30); code = code_of(mail)
    with no_internet(): t = time.time(); enter(code); until(lambda: any(w in x for x in screen() for w in told), 40, 'the reason'); print(f'    told after {time.time() - t:.0f}s'); shot('offline_code')
    time.sleep(4); tap('Verify and continue'); says('Your data, handled carefully', 30)

@check
def closed_on_the_code_page():
    """The app closed while they look for the email: the sign-in page again, and a new code works."""
    mail = 'closed@example.com'; fresh(); ask_code(mail); killed(); find('Send me a code', 30); later(mail); enter(ask_code(mail)); says('Your data, handled carefully', 30)

# ---------------------------------------------------------------- registering (2, 19)

@check
def consent_first():
    """Nothing about the person is kept before "I agree", also when the app is closed on either page; Back signs out and leaves nothing."""
    mail = 'consent@example.com'; fresh(ALL); sign_in(mail); uid = uid_of(mail); shot('consent'); assert not can_press('I agree, continue'), 'it goes on without a yes'; assert papers(uid) == [None, None]
    tap('Terms of use'); time.sleep(2); shot('consent_terms'); key('BACK'); killed(); says('Your data, handled carefully', 40); agree(); says('Complete registration', 20); write('Half a name'); assert papers(uid) == [None, None]; killed(); says('Your data, handled carefully', 40); assert papers(uid) == [None, None]
    key('BACK'); find('Send me a code', 15); killed(); find('Send me a code', 40); assert papers(uid) == [None, None]

@check
def registration_mistakes():
    """Nothing filled in, an impossible number, a bad or taken username: each said at its place, and nothing is saved."""
    mail = 'mistakes@example.com'; put('usernames/taken_name', {'uid': 'somebody', 'created_at': now()}); fresh(ALL); sign_in(mail); agree(); says('Complete registration', 20); touch(button('Complete registration')); s = says('Name is required'); shot('nothing_filled_top'); seen = set(s); swipe(); swipe(); seen |= set(screen()); shot('nothing_filled_bottom'); swipe(up=False); swipe(up=False)
    for word in ('Name is required', 'Mobile number is required', 'Please select a blood group'): assert any(word in t for t in seen), f'{word}: {seen}'
    for bad, why in (('ab', 'Use 3–20'), ('9lives', 'Use 3–20'), ('taken_name', 'Already taken')): write(bad, box=1, clear=True); says(why, 8)
    shot('taken_username'); write('Kavitha Raman'); write('1234567890', box=2, clear=True); press('O+'); shot('all_filled'); touch(button('Complete registration')); says('Enter a valid 10-digit Indian mobile number'); shot('impossible_number'); assert papers(uid_of(mail)) == [None, None]

@check
def refuses_everything():
    """"Don't allow" to every question: the place is found by typing, nothing is made up, and the app is open to them all the same."""
    def no(): x = until(lambda: next((p for t, p in screen().items() if t in ('Don’t allow', "Don't allow", 'Deny')), None), 12, 'the question of Android'); shot('android_asks'); sh(f'input tap {x[0]} {x[1]}'); time.sleep(1.5)
    mail = 'refuses@example.com'; fresh(); sign_in(mail); agree(); says('Allow location access', 20); shot('location_asks'); tap('Continue'); no(); time.sleep(1)
    if any(t.startswith('Not now') for t in screen()): tap('Not now')
    write('Kavitha Raman'); write('kavitha_no', box=1); write('9123456780', box=2); told = 'Location is off for Rakta Bandhan'; press('Use current location'); tap('Continue'); no(); says(told); until(lambda: not any(told in x for x in screen()), 20, 'the message to go')
    press('Use current location'); time.sleep(1.5)
    if 'Continue' in screen(): tap('Continue'); time.sleep(1.5)  # Android asks a second time, or not at all
    if any(t.startswith('Deny') for t in screen()): no()  # Android 10 does
    says(told); shot('location_refused'); time.sleep(4); keyboard_off(); write('Adyar', box=3, keep=True); x, y = until(lambda: next((p for t, p in screen().items() if 'Adyar' in t and t != 'Adyar'), None), 20, 'the found places'); sh(f'input tap {x} {y}'); time.sleep(1); keyboard_off(); press('A+'); touch(button('Complete registration')); says('Turn on alerts', 30); shot('turn_on_alerts')
    d, p = papers(uid_of(mail)); print('    stored:', d['location_label'], d['lat'], d['lng']); assert 'Adyar' in d['location_label'] and abs(d['lat'] - 13.0) < .05 and abs(d['lng'] - 80.25) < .05, d
    tap('Allow'); no(); shot('alerts_refused'); tap('Not now'); says('You’re registered'); shot('registered'); tap('Continue to Rakta Bandhan'); find('My Page', 20)
    for page_ in ('Find', 'Community', 'My Page', 'Request'): tap(page_); time.sleep(3); shot('refused_' + page_.replace(' ', '_'))
    tap('Find'); s = says('in your area', 20) if any('in your area' in t for t in screen()) else says('Search'); never('near you', where=[t for t in s if 'donor' in t.lower()])

@check
def one_location_question():
    """"Not now" on the app's page about location, and no place given: Android asks once, on the map, not twice in a row."""
    fresh(); sign_in('onequestion@example.com'); agree(); says('Allow location access', 20); tap('Not now'); write('Kavitha Raman'); write('kavitha_one', box=1); write('9123456780', box=2); press('A+'); touch(button('Complete registration'))
    def no(): return next((p for t, p in screen().items() if t in ('Don’t allow', "Don't allow", 'Deny')), None)
    x = until(no, 15, 'the question of Android'); sh(f'input tap {x[0]} {x[1]}'); end = time.time() + 6
    while time.time() < end: assert not no(), 'Android asks again'; time.sleep(.5)
    says('Where do you usually live or work?'); says('Search for the place above'); shot('asked_once'); assert not can_press('Use this area'), 'a place nobody chose can be confirmed'
    w, h = size(); sh(f'input swipe {w // 2} {h // 2} {w // 2 - w // 4} {h // 2 - h // 8} 400'); until(lambda: can_press('Use this area'), 15, 'the button, once the map was moved'); shot('moved_by_hand')

@check
def register_without_internet():
    """Registering on a phone that loses the internet: it says so; back online the name is checked by itself, the same button works, and the place gets its real name."""
    mail = 'lost@example.com'; fresh(('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')); sign_in(mail)
    with no_internet():
        agree(); says('Complete registration', 20); says('Current location', 30); write('Kavitha Raman'); write('kavitha_lost', box=1); says('Trying again', 20); write('9123456780', box=2); press('A+'); touch(button('Complete registration')); says('No connection', 30); shot('register_offline')
    until(lambda: any(t == 'Available' for t in screen()), 30, 'the name to be checked again') if any('Trying again' in t for t in screen()) else None
    time.sleep(3); touch(button('Complete registration')); says('Turn on alerts', 40); d, p = papers(uid_of(mail)); print('    stored:', d['location_label'], '|', p['area']); assert d['username'] == 'kavitha_lost' and d['location_label'] not in ('Current location', 'Pinned location', ''), d

@check
def register_once():
    """A double tap on the last button: one profile, the public one with the first name only. Nowhere is the number called verified."""
    mail = 'once@example.com'; fresh(ALL); sign_in(mail); agree(); fill('Kavitha Raman', 'kavitha_once', '9123456780', 'B+'); shot('registration'); n = button('Complete registration'); sh(f'input tap {n["x"]} {n["y"]}; input tap {n["x"]} {n["y"]}'); s = says('Turn on alerts', 30); d, p = papers(uid_of(mail))
    assert (d['name'], d['username'], d['phone'], d['blood_group']) == ('Kavitha Raman', 'kavitha_once', '9123456780', 'B+') and (p['name'], p['username'], p['blood_group']) == ('Kavitha', 'kavitha_once', 'B+') and 'phone' not in p and p['lat'] != d['lat'], (d, p); assert sum(v.get('email') == mail for v in ls('donors').values()) == 1
    tap('Not now' if 'Not now' in s else 'Continue'); says('You’re registered'); shot('registered_once'); tap('Continue to Rakta Bandhan'); find('My Page', 30); tap('My Page'); time.sleep(2); shot('new_my_page'); never('erified', '9123456780'); press('Personal information'); time.sleep(1); never('erified', '9123456780'); shot('new_personal')

# ---------------------------------------------------------------- leaving and coming back (1, 3, 16, 18, 19)

@check
def delete_and_come_back():
    """The account deleted by hand; the same email starts from nothing, as somebody new."""
    mail = 'again@example.com'; fresh(ALL); uid = sign_up(mail, username='again_one'); tap('My Page'); time.sleep(1); press('Settings, your data &amp; account'); press('Delete my account'); says('Delete your account permanently?'); tap('Delete my account'); find('Send me a code', 60); assert papers(uid) == [None, None] and not get('usernames/again_one')
    later(mail) if get(letter(mail)) else None; time.sleep(5); sign_in(mail); assert uid_of(mail) != uid, 'the old account came back'; assert papers(uid_of(mail)) == [None, None]

@check
def next_person_on_this_phone():
    """One person logs out without internet, the next one signs up: the first one's alerts no longer come here. Needs Google's push service."""
    address = lambda uid: (get(f'donors/{uid}') or {}).get('fcm_token'); fresh(ALL); a = sign_up('first@example.com', username='first_one'); mine_ = until(lambda: address(a), 60, 'the address of this phone'); tap('My Page'); time.sleep(1); reach('Log out')
    with no_internet(): tap('Log out'); says('Log out?'); t = time.time(); tap('Log out'); find('Send me a code', 25); print(f'    out after {time.time() - t:.0f}s')
    time.sleep(5); b = sign_up('second@example.com', name='Meena Das', username='second_one'); new = until(lambda: address(b), 60, 'the address for the next person'); assert new != mine_, 'both get their alerts on this phone'

@check
def nothing_invented():
    """The app as people get it, on an empty server: no sample people, stories, numbers or sponsors anywhere."""
    wipe('community_stories', 'testimonials', 'announcements', 'public_stats', 'requests', 'donors_public', 'usernames'); fresh(ALL); sign_up('empty@example.com', username='empty_one')
    for page_, words in (('Request', 'No requests near you right now'), ('Find', None), ('Community', 'No stories yet'), ('My Page', 'Kavitha')):
        tap(page_); time.sleep(4); s = says(words, 10) if words else screen(); shot('empty_' + page_.replace(' ', '_')); others = [t for t in s if re.search(r'@(?!empty_one)\w', t)]; assert not others, others
    killed(); t = time.time(); find('My Page', 40); print(f'    open again after {time.time() - t:.0f}s')

@check
def store_permissions():
    """What the installed app may ask Android for: nothing Google Play refuses, and the full-screen page for calls."""
    x = sh(f'dumpsys package {PKG}'); asked = set(re.findall(r'^\s+((?:android|com)\.[\w.]+)', x[x.index('requested permissions:'):x.index('install permissions:')], re.M)); print('    asks for:', ', '.join(sorted(p.split('.')[-1] for p in asked)))
    assert not [p for p in asked if re.search(r'CALL_LOG|CALL_PHONE|CAMERA|AD_ID|ADSERVICES|NOTIFICATION_POLICY|READ_MEDIA|QUERY_ALL|READ_CONTACTS|SMS', p)], asked; assert 'android.permission.USE_FULL_SCREEN_INTENT' in asked

def main(words):
    sys.stdout.reconfigure(encoding='utf-8'); adb('root'); subprocess.run([ADB, '-s', SERIAL, 'wait-for-device'], timeout=60)
    sh('svc power stayon true; settings put global window_animation_scale 0; settings put global transition_animation_scale 0; settings put global wifi_scan_always_enabled 1'); adb('emu', 'geo', 'fix', '80.2754', '13.0836')
    failed, _ = run(words, nobody_yet); print(f'\n{len(failed)} failed: {", ".join(failed)}' if failed else '\nAll passed'); return 1 if failed else 0

if __name__ == '__main__': sys.exit(main(sys.argv[1:]))
