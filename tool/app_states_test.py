"""The rest of the app in the states people really put it in: two people tapping in the same second, no internet at every
button, no location. The same two real apps and local servers as call_states_test.py: read that one first, it says how to
start them. Test data only.

  python tool/app_states_test.py               every check
  python tool/app_states_test.py race offline  only the checks whose name contains one of these words
"""
import call_states_test
from call_states_test import *

CHECKS.clear()
THIRD = 'lab_third'  # one more donor, in a Chrome of their own
LEADS = (0, 200, 500, 1200, 3000)  # both get to win: the phone is slower than the browser
TAKEN = 'RequestAlreadyClaimedException'

def ask(rid, requester=OTHER, **x):
    """An open request, as the app writes it. Their earlier ones go: the server cancels a third active one, or a sixth in a day."""
    for k, v in ls('requests').items():
        if v.get('requester_uid') == requester and k != REQ: delete(f'requests/{k}')
    name = 'Arun Kumar' if requester == ME else 'Priya Sharma'
    put(f'requests/{rid}', {'requester_uid': requester, 'requester_name': name, 'requester_username': requester, 'blood_group': 'A+', 'units_needed': 1,
        'urgency': 'urgent', 'location_label': 'Test hospital', 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27, 'status': 'open',
        'created_at': now(), 'expires_at': now(21600), 'purge_at': now(3e7), **x})
    return rid

def free(*uids):
    """Ready to give again: no match, no rest period."""
    for u in uids: person(u, {ME: 'Arun Kumar', OTHER: 'Priya Sharma', THIRD: 'Meena Iyer'}[u], 'A+' if u == OTHER else 'O+')

def active(uid): return (get(f'donors/{uid}') or {}).get('active_request_id')

def race(*taps, lead=0):
    """Everybody's finger comes down at the same moment: (who, button, request[, times]). Returns what each was told.
    [lead]: the first one's head start, in milliseconds."""
    at = int((time.time() + 2) * 1000)
    ts = [threading.Thread(target=tell, args=(who, f'tap {button} {rid} {at + (i and lead)} {(more or [1])[0]}', 30)) for i, (who, button, rid, *more) in enumerate(taps)]
    for t in ts: t.start()
    for t in ts: t.join()
    return [state(who).get('result') for who, *_ in taps]

def dark_on_light(name):
    """The picture [name] with its dark bars turned light: Tesseract misses the light words of a message at the bottom."""
    from PIL import Image, ImageOps
    im = Image.open(f'{SHOTS}/{name}.png').convert('L'); w, h = im.size; edge = im.load(); light = ImageOps.invert(im); top = None
    for y in range(h + 1):
        dark = y < h and edge[6, y] < 110 and edge[w - 7, y] < 110
        if dark and top is None: top = y
        if not dark and top is not None: im.paste(light.crop((0, top, w, y)), (0, top)); top = None
    im.save(f'{SHOTS}/to_read.png'); return f'{SHOTS}/to_read.png'

def in_picture(label, name):
    """Where [label] stands in the picture [name], read by Tesseract (only on GitHub's machines), or None.
    Reading Android's own list turns the app's screen-reader mode on and off, and the page is built anew: what appeared a moment ago is then often missing from the list."""
    if not shutil.which('tesseract'): return None
    plain = lambda w: w.replace('’', "'").strip('.,:;!?“”"|'); want = [plain(w) for w in label.split()]
    for picture in (lambda: f'{SHOTS}/{name}.png', lambda: dark_on_light(name)):  # as it is, and then again for light words on a dark bar: turned round, the words on a light button are lost
        if at := in_this_picture(want, plain, picture()): return at

def in_this_picture(want, plain, path):
    rows = [r.split('\t') for r in subprocess.run(['tesseract', path, 'stdout', '--psm', '11', 'tsv'], capture_output=True, timeout=60, env={**os.environ, 'OMP_THREAD_LIMIT': '1'}).stdout.decode('utf-8', 'replace').splitlines()[1:]]
    words = [(plain(r[11]), int(r[6]) + int(r[8]) // 2, int(r[7]) + int(r[9]) // 2) for r in rows if len(r) > 11 and plain(r[11])]
    return next(((words[i + len(want) // 2][1], words[i][2]) for i in range(len(words) - len(want) + 1) if [w[0] for w in words[i:i + len(want)]] == want), None)

def says(text, wait=8):
    end = time.time() + wait
    while True:
        s = screen()
        if any(text in t for t in s): return s
        shot('read')
        if at := in_picture(text, 'read'): print(f'    "{text}" read from the picture'); return {**s, text: at}
        assert time.time() < end, f'the screen should say "{text}", it says: ' + ' | '.join(s).replace('&#10;', ' ')[:400]

def flashes(text, seconds=7):
    """A message that is gone after four seconds: one picture after another first, all of them read afterwards."""
    if not shutil.which('tesseract'): return says(text, seconds)
    end = time.time() + seconds; n = 0
    while time.time() < end: shot(f'flash_{n}'); n += 1
    if any(in_picture(text, f'flash_{i}') for i in range(n)): return
    for i in range(n): os.replace(f'{SHOTS}/flash_{i}.png', f'{SHOTS}/FAIL_flash_{i:02}.png')  # the second try would write over them
    raise AssertionError(f'"{text}" is on none of {n} pictures (FAIL_flash_00 to {n - 1:02})')

def agree():
    """The six health statements before the first "Yes, I will go"."""
    for item in ('I am 18', 'I weigh', 'I feel well', 'No tattoo', 'My last donation', 'I’m not pregnant'): tap(item)

def show(what, rid=REQ): tell(ME, f'show {what} {rid}'); time.sleep(1)

@contextlib.contextmanager
def no_internet():
    online(False); time.sleep(1)
    try: yield
    finally: online(True)

def mine():
    """Requests the phone's person has raised."""
    return {k: v for k, v in ls('requests').items() if v.get('requester_uid') == ME}

def quiet_start():
    """The usual matched pair is in the way here."""
    delete(f'requests/{REQ}'); free(ME, OTHER)
    for k in ls('requests'): delete(f'requests/{k}')
    for k in ls('donation_history'): delete(f'donation_history/{k}')

# ---------------------------------------------------------------- two people at once

@check
def race_two_donors_accept():
    """Two donors accept in the same moment: exactly one gets it, and the other is told somebody else has it."""
    quiet_start(); wins = []
    with browser(f'?as={THIRD}'):
        free(THIRD); opened(); opened(THIRD)
        for i, lead in enumerate(LEADS):
            free(ME, THIRD); rid = ask(f'race_a{i}')
            told = race((ME, 'accept', rid), (THIRD, 'accept', rid), lead=lead); r = get(f'requests/{rid}')
            assert sorted(told) == [TAKEN, 'ok'], told
            winner, loser = (ME, THIRD) if told[0] == 'ok' else (THIRD, ME); wins.append(winner)
            assert r['status'] == 'matched' and r['matched_donor_id'] == winner, r
            assert active(winner) == rid and active(loser) is None, (active(winner), active(loser))
    print('    won by:', ', '.join(wins))

@check
def race_loser_is_told_on_screen():
    """Looking at a request when somebody else accepts it: the page says so at once."""
    quiet_start()
    with browser(f'?as={THIRD}'):
        free(THIRD); opened(); opened(THIRD); rid = ask('race_b'); show('detail', rid); says('Accept')
        t = time.time(); race((THIRD, 'accept', rid)); says('This request is no longer open', 6); print(f'    told {time.time() - t - 2:.0f}s after the other tap')

@check
def race_cancel_and_accept():
    """The requester cancels while a donor accepts: cancelled for both, and the donor is free for the next one."""
    quiet_start(); opened(); told = []
    for i, lead in enumerate(LEADS):
        free(ME); rid = ask(f'race_c{i}'); a, b = race((ME, 'accept', rid), (OTHER, 'cancel', rid), lead=lead); told.append(f'{a}/{b}')
        assert b == 'ok', told[-1]; assert a in ('ok', TAKEN), told[-1]
        assert get(f'requests/{rid}')['status'] == 'cancelled', get(f'requests/{rid}')
        until(lambda: active(ME) is None, 10, 'the donor to be free again')
    print('    donor/requester told:', ', '.join(told))

@check
def race_back_out_and_confirm():
    """The donor backs out while the requester confirms the donation: one of the two counts, on both phones."""
    quiet_start(); opened(); told = []
    for i, lead in enumerate(LEADS):
        rid = f'race_d{i}'; free(ME); update(f'donors/{ME}', {'active_request_id': rid}); match(rid)
        a, b = race((ME, 'release', rid), (OTHER, 'received', rid), lead=lead); told.append(f'{a}/{b}'); time.sleep(1); r = get(f'requests/{rid}')
        if r['status'] == 'open': assert a == 'ok' and b != 'ok' and not r.get('requester_confirmed_at') and not r.get('matched_donor_id') and active(ME) is None, (told[-1], r)
        else: assert r['status'] == 'matched' and b == 'ok' and a != 'ok' and r['requester_confirmed_at'] and r['matched_donor_id'] == ME and active(ME) == rid, (told[-1], r)
    print('    donor/requester told:', ', '.join(told))

@check
def race_both_confirm():
    """Both confirm in the same moment: completed once, one record, one rest period."""
    quiet_start(); opened()
    for i, lead in enumerate(LEADS):
        rid = f'race_e{i}'; free(ME); update(f'donors/{ME}', {'active_request_id': rid}); match(rid)
        told = race((ME, 'donated', rid), (OTHER, 'received', rid), lead=lead); assert told == ['ok', 'ok'], told
        until(lambda: get(f'requests/{rid}')['status'] == 'fulfilled', 6, 'the request to be completed')
        until(lambda: (get(f'donors/{ME}') or {}).get('reactivation_scheduled_at'), 15, 'the rest period'); d = get(f'donors/{ME}')
        assert d['is_available'] is False and d.get('active_request_id') is None, d
        h = {k: v for k, v in ls('donation_history').items() if v.get('request_id') == rid}; assert len(h) == 1, f'{len(h)} records'

@check
def race_expiry_and_accept():
    """The request runs out while a donor accepts: either matched or expired, never both."""
    quiet_start(); opened(); told = []
    for i, lead in enumerate(LEADS):
        free(ME); rid = ask(f'race_f{i}', created_at=now(-7 * 3600), expires_at=now(-3600)); time.sleep(1)
        a, _ = race((ME, 'accept', rid), (OTHER, 'expire', rid), lead=lead); time.sleep(1); r = get(f'requests/{rid}'); told.append(f'{a}/{r["status"]}')
        if r['status'] == 'expired': assert a != 'ok' and active(ME) is None and not r.get('matched_donor_id'), (told[-1], r)
        else: assert r['status'] == 'matched' and a == 'ok' and active(ME) == rid, (told[-1], r)
    print('    donor told/request:', ', '.join(told))

@check
def double_taps():
    """Every button pressed twice at once does its work once."""
    def twice(who, button):
        told, = race((who, button, rid, 2)); r = get(f'requests/{rid}'); assert told == 'ok+ok', f'{button}: {told}'; return r
    quiet_start(); opened(); rid = ask('twice')
    r = twice(ME, 'accept'); assert r['matched_donor_id'] == ME and active(ME) == rid, r
    r = twice(ME, 'release'); assert r['status'] == 'open' and active(ME) is None, r
    twice(ME, 'accept'); r = twice(ME, 'donated'); assert r['status'] == 'matched', r
    twice(OTHER, 'received'); until(lambda: get(f'requests/{rid}')['status'] == 'fulfilled', 6, 'completion')
    time.sleep(3); assert len(ls('donation_history')) == 1, ls('donation_history')
    rid = ask('twice_cancel'); r = twice(OTHER, 'cancel'); assert r['status'] == 'cancelled', r

@check
def one_account_two_phones_accept():
    """The same donor accepts on two phones at once: one match, and neither phone shows an error."""
    quiet_start()
    with browser(f'?as={ME}&name={SECOND}'):
        opened(); opened(SECOND)
        for i in range(3):
            free(ME); rid = ask(f'race_g{i}'); told = race((ME, 'accept', rid), (SECOND, 'accept', rid)); assert told == ['ok', 'ok'], told
            assert get(f'requests/{rid}')['matched_donor_id'] == ME and active(ME) == rid

# ---------------------------------------------------------------- what each side is told when a match changes (tester 2, 31 December)

def past_safety(text):
    """[text] on the screen, once "Meeting safely" is closed: that sheet comes up one time on each phone."""
    until(lambda: any('Got it' in t or text in t for t in screen()), 12, f'"{text}"'); time.sleep(1)
    if 'Got it' in screen(): tap('Got it')
    return says(text)

@check
def accepted_then_cancelled_on_screen():
    """The donor accepts with real taps and stays on that page; the requester cancels: the page says so by itself, before the donor leaves home."""
    quiet_start(); opened(); rid = ask('fresh'); show('detail', rid); tap('Accept &amp; help', 12); agree()
    tap('Yes, I will go'); past_safety('expecting you'); assert get(f'requests/{rid}')['matched_donor_id'] == ME
    assert race((OTHER, 'cancel', rid)) == ['ok']; s = says('no longer needs this donation', 6); shot('accepted_cancelled'); assert not any('expecting you' in t for t in s), list(s)
    tap('Back to home'); find('My Page')

@check
def donor_backs_out_on_screen():
    """The donor gives the request back: the requester's page says so, not only a push."""
    quiet_start(); opened(); update(f'donors/{OTHER}', {'active_request_id': 'mine'})
    match('mine', requester=ME, name='Arun Kumar', matched_donor_id=OTHER, matched_donor_name='Priya Sharma', matched_donor_username=OTHER)
    show('track', 'mine'); past_safety('Priya Sharma accepted'); assert race((OTHER, 'release', 'mine')) == ['ok']; says('Your donor can’t make it', 6); shot('donor_backed_out')

@check
def resting_donor_is_told_first():
    """During the rest period the request itself says so; the health questions never come up."""
    quiet_start(); update(f'donors/{ME}', {'is_available': False, 'reactivation_scheduled_at': now(80 * 86400)}); opened(); show('detail', ask('rest')); says('You donated recently')
    tap('Accept &amp; help'); time.sleep(2); s = screen(); shot('resting'); assert not any(t.startswith('I am 18') for t in s), list(s)

@check
def urgent_alarm_stays_and_goes():
    """The full-screen alarm stays, also with animations off (as on these phones), and closes when somebody else accepts."""
    from PIL import Image
    def dark(name): im = Image.open(f'{SHOTS}/{name}.png').convert('L'); return im.getpixel((6, im.height // 2)) < 110  # the alarm is, the page under it isn't
    quiet_start(); update(f'donors/{ME}', {'urgent_alerts': True}); opened(); rid = ask(f'alarm_{int(time.time())}'); at = []; end = time.time() + 30
    while time.time() < end: at.append(time.time()); shot(f'alarm_{len(at) - 1}'); time.sleep(2)  # only looked at afterwards: the page never stands still, and reading it takes longer than it stays
    update(f'requests/{rid}', {'status': 'matched', 'matched_donor_id': THIRD, 'matched_donor_name': 'Meena Iyer', 'matched_at': now()}); time.sleep(6); shot('alarm_over')
    seen = [dark(f'alarm_{i}') for i in range(len(at))]; assert True in seen and all(seen[seen.index(True):]) and at[-1] - at[seen.index(True)] > 12, f'the alarm on the screen, every 2 seconds: {seen}'
    assert not dark('alarm_over'), 'the alarm is still there'; assert not shutil.which('tesseract') or in_picture('View request', f'alarm_{len(at) - 1}'), 'no "View request" on it'

@check
def double_tap_on_screen():
    """Two quick taps on "Contact & confirm" open the page; the second one doesn't call the other person."""
    opened()
    for _ in range(4):
        x, y = find('Contact &amp; confirm', 10); sh(f'input tap {x} {y} & sleep 0.05; input tap {x} {y}; wait'); says('I’ve donated'); time.sleep(3); assert not calls(), 'the second tap called the other person'
        key('BACK'); time.sleep(1)

# ---------------------------------------------------------------- requests that get stuck or say something wrong

@check
def match_cancelled_on_screen():
    """The requester cancels while the donor is on the match page: it says so, and its button leads somewhere."""
    opened(); show('match'); says('I’ve donated'); update(f'requests/{REQ}', {'status': 'cancelled', 'cancelled_at': now()}); says('Request cancelled', 6); shot('match_cancelled')
    tap('View conversation'); says('The request was cancelled, so this chat is closed.'); key('BACK'); time.sleep(1)
    update(f'requests/{REQ}', {'matched_donor_id': THIRD}); says('This match has ended'); tap('Go back'); says('My Page')

@check
def expired_says_so():
    """A search that ran out says so and offers to ask again with the same answers; it never keeps "searching"."""
    quiet_start(); rid = ask('mine', ME); opened(); show('searching', rid); says('Searching')
    update(f'requests/{rid}', {'status': 'expired', 'expired_at': now()}); s = says('No donor accepted in time', 6); shot('expired')
    assert not any('earching' in t for t in s), list(s); tap('Ask again'); says('Who needs blood?'); says('Test hospital')

@check
def offline_cancel():
    """Cancelling with no internet says it didn't happen, and it never happens later behind the person's back."""
    quiet_start(); rid = ask('mine', ME); opened(); show('track', rid); find('Cancel this request')
    with no_internet():
        tap('Cancel this request'); time.sleep(1); tap('Cancel request'); s = says('No connection', 16); shot('offline_cancel'); assert not any('Request cancelled' in t for t in s), list(s)
    time.sleep(10); assert get(f'requests/{rid}')['status'] == 'open', 'it was cancelled later, by itself'

@check
def offline_accept():
    """Accepting with no internet: it says so, doesn't happen later by itself, and a second try on the same page works."""
    quiet_start(); opened(); rid = ask('offline_a'); show('detail', rid); tap('Accept &amp; help', 12)
    agree()
    with no_internet(): tap('Yes, I will go'); s = says('No connection', 18); shot('offline_accept'); assert not any('expecting you' in t for t in s), list(s)
    time.sleep(12); assert get(f'requests/{rid}')['status'] == 'open', 'accepted later, by itself'
    tap('Accept &amp; help', 12); agree(); tap('Yes, I will go'); past_safety('expecting you'); assert get(f'requests/{rid}')['matched_donor_id'] == ME

@check
def offline_request():
    """A request sent with no internet is refused at once, never goes out later, and trying again with a double tap sends exactly one."""
    quiet_start(); opened(); show('ask'); find('Alert nearby donors')
    with no_internet(): tap('Alert nearby donors'); says('No connection', 16); shot('offline_request')
    time.sleep(12); assert not mine(), 'it went out by itself'
    x, y = find('Alert nearby donors'); sh(f'input tap {x} {y}; input tap {x} {y}'); until(mine, 15, 'the request to be raised'); time.sleep(3); assert len(mine()) == 1, f'{len(mine())} requests'

@check
def offline_tapped_alert():
    """A donor taps an urgent alert on a dead network: the app doesn't call the request closed, and opens it once it can."""
    quiet_start(); opened(); home(); until(lambda: state(ME)['app'] == 'paused', 10, 'the app to be in the background'); time.sleep(3); rid = ask('far_away', lat=12.97, lng=77.59, geohash='tdr1v957d')  # not in the phone's own list
    push('request', '', rid=rid, **{'gcm.n.e': '1', 'gcm.notification.title': 'Test alert', 'gcm.notification.body': 'Someone nearby needs blood', 'gcm.notification.android_channel_id': 'requests'})
    sh('cmd statusbar expand-notifications'); find('Test alert', 30)
    with no_internet(): tap('Test alert'); s = says('Check your connection', 25); shot('offline_alert'); assert not any('no longer open' in t for t in s), list(s)
    find('Accept & help'.replace('&', '&amp;'), 30)

@check
def pin_confirmed_at_once():
    """The map is moved and confirmed at once: the old address never goes with the new place."""
    def address(): s = list(screen()); return next((t for t in s[s.index('Where is the blood needed?') + 1:] if 'GPS' not in t), '')
    def settled(): a = address(); return a if a and not a.startswith(('Move the map', 'Finding', 'Search for')) else None
    quiet_start(); opened(); show('ask'); tap('Where'); tap('Pin exact spot on map'); find('Use this location', 12); before = until(settled, 15, 'the first address')
    w, h = map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1]); x, y = find('Use this location')
    sh(f'input swipe {w // 2} {int(h * .3)} {w // 2} {int(h * .6)} 200; input tap {x} {y}; input tap {x} {y}'); shot('pin_at_once'); find('Use this location', 3)
    after = until(lambda: (a := settled()) and a != before and a, 20, 'the new address'); print('    before:', before[:70], '| after:', after[:70])
    tap('Use this location'); s = says(after.split(',')[0]); assert not any(before in t for t in s), list(s)

# ---------------------------------------------------------------- find, chat, logging out

@check
def find_asks_first():
    """"Ask nearby donors" in Find opens the form; nothing is sent by that tap. With nobody around, "Request blood" does the same."""
    quiet_start(); free(THIRD); opened(); tap('Find'); tap('O+&#10;Meena', 25); tap('Ask nearby donors', 10); says('Who needs blood?'); time.sleep(2); assert not mine(), 'a request went out'
    closed(); opened(); tap('Find'); tap('B-', 25); says('No B- donors nearby'); shot('find_nobody'); tap('Request blood'); s = says('Who needs blood?'); assert any(t.startswith('B-') and 'Blood group' in t for t in s), list(s)

@check
def find_without_location():
    """Location refused for good: Find still works, by searching for a place."""
    quiet_start(); free(THIRD); fine = ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')
    for p in fine: refused(p)
    try:
        opened(); tap('Find'); time.sleep(3); shot('find_refused'); tap('Search by place instead', 15)
        s = says('in your area', 20); shot('find_no_location'); assert not any('near you' in t for t in s), 'it claims to know where they are'
        tap('(input)'); time.sleep(1); sh('input text Adyar'); time.sleep(5); shot('find_search'); s = screen()
        x, y = next(p for t, p in s.items() if 'Adyar' in t and t != 'Adyar'); sh(f'input tap {x} {y}'); s = says('Donors near', 15); shot('find_found'); assert any('Donors near' in t and 'Adyar' in t for t in s), list(s)
    finally:
        for p in fine: refused(p, False)

@check
def google_question_refused():
    """Wi-Fi off and, after a good while, "No thanks" to Google's "turn on device location": GPS alone still finds the phone, and Google doesn't ask at the next start."""
    quiet_start(); free(THIRD); update(f'donors/{ME}', {'lat': 12.97, 'lng': 77.59, 'geohash': 'tdr1v957d'})  # home is Bengaluru, the phone and the donor are in Chennai
    def asks(): return next((t for t in screen() if t.lower() == 'no thanks'), None)  # older Google services write it in capitals
    google['answer'] = False; sh('settings put global wifi_scan_always_enabled 0; svc wifi disable'); time.sleep(3)
    try:
        sh(f'am start -n {PKG}/.MainActivity'); until(asks, 40, 'the question of Google'); time.sleep(14); tap(asks()); opened(); tap('Find'); says('Meena', 30); shot('gps_alone')
        closed(); opened(); end = time.time() + 12
        while time.time() < end: assert not asks(), 'Google asks again'; time.sleep(1)
        tap('Find'); says('Meena', 15)
    finally: google['answer'] = True; sh('settings put global wifi_scan_always_enabled 1; svc wifi enable')

def write_message(text): tap('(input)'); time.sleep(0.7); sh(f'input text {text}'); time.sleep(0.5); tap('Send')

def message(text):
    """Something the other person wrote a moment ago."""
    put(f'requests/{REQ}/messages/m{time.time_ns()}', {'sender_uid': OTHER, 'kind': 'text', 'text': text, 'sent_at': now(), 'purge_at': now(9e6)})
def clear_chat():
    for m in ls(f'requests/{REQ}/messages'): delete(f'requests/{REQ}/messages/{m}')

@check
def chat_stays_when_the_match_ends():
    """The chat is open when the match ends: the messages stay, with the reason under them."""
    clear_chat(); message('See-you-at-the-gate'); opened()
    for change, why in (({'status': 'fulfilled'}, 'Donation completed'), ({'status': 'cancelled', 'cancelled_at': now()}, 'was cancelled'), ({'chat_closed_by': OTHER, 'chat_closed_at': now()}, 'closed')):
        match(); show('chat'); says('See-you-at-the-gate'); find('(input)'); update(f'requests/{REQ}', change); says(why, 6); time.sleep(1); shot('chat_closed_' + why.split()[-1]); says('See-you-at-the-gate', 3)

@check
def seen_means_seen():
    """A message counts as seen only once the chat is really in front of the person: not in a pocket, not under a call."""
    def seen(): return get(f'requests/{REQ}').get('donor_read_at')
    clear_chat(); opened(); show('chat'); find('(input)', 10); home(); time.sleep(2); early = seen()  # an older message the phone still remembered was on the screen
    message('In-a-pocket'); time.sleep(5); assert seen() == early, f"seen in a pocket ({state(ME)['app']}, {top()}): {early} -> {seen()}"
    sh(f'am start -n {PKG}/.MainActivity'); before = until(lambda: seen() not in (None, early) and seen(), 8, 'the message to count as seen')
    tell(ME, 'call'); until(lambda: phase(ME) == 'ringing', 8, 'the call page'); time.sleep(1); message('Under-a-call'); time.sleep(4); assert seen() == before, 'seen under the call page'
    tell(ME, 'hangup'); until(lambda: seen() != before, 8, 'the second message to count as seen')

@check
def offline_chat():
    """No internet in a chat: two messages wait as "Sending" with the box still usable, then arrive once each, in order."""
    clear_chat(); opened(); show('chat'); find('(input)', 10)
    with no_internet(): write_message('first'); time.sleep(2); write_message('second'); says('second'); says('Sending'); shot('offline_chat')
    until(lambda: len(ls(f'requests/{REQ}/messages')) == 2, 40, 'both messages to arrive'); time.sleep(2)
    got = sorted(ls(f'requests/{REQ}/messages').values(), key=lambda m: m['sent_at']); assert [m['text'] for m in got] == ['first', 'second'], got

@check
def offline_chat_never_opened():
    """A chat this phone has never loaded, opened with no internet: it says what is wrong, and loads by itself afterwards."""
    opened(); call_states_test._n[ME] = n = max(call_states_test._n.get(ME, 0) + 1, int(time.time())); put(f'lab/{ME}', {'n': n, 'do': f'show chat lab_new {int((time.time() + 5) * 1000)}'}); time.sleep(2)
    with no_internet(): match('lab_new'); s = says('Check your internet', 25); shot('offline_chat_new'); assert not any('no longer available' in t for t in s), list(s)
    find('(input)', 40)

@check
def offline_log_out():
    """Logging out with no internet works within seconds."""
    opened(); tell(ME, 'logout'); find('Log out?')
    with no_internet(): t = time.time(); tap('Log out'); find('Send me a code', 20); print(f'    out after {time.time() - t:.0f}s'); shot('offline_log_out')

@check
def old_phone_logs_out():
    """Logging out on an old phone leaves the person's new phone alone: alerts and calls keep reaching it."""
    opened(); time.sleep(3); update(f'donors/{ME}', {'fcm_token': 'the-new-phone'}); tell(ME, 'logout'); find('Log out?'); tap('Log out'); find('Send me a code', 20)
    assert get(f'donors/{ME}').get('fcm_token') == 'the-new-phone', get(f'donors/{ME}').get('fcm_token')

if __name__ == '__main__': sys.exit(call_states_test.main(sys.argv[1:]))
