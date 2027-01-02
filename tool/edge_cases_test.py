"""The cases of EDGE_CASES.md that no other check drives on a phone, with real touches where a person would touch. The numbers are
its sections. Same two real apps and local servers as call_states_test.py: read that one first. Test data only.

  python tool/edge_cases_test.py                    every check
  python tool/edge_cases_test.py settings history   only the checks whose name contains one of these words

Sign-up and the phone of somebody new: newcomer_test.py. Every check leaves pictures: a cut-off word is for a person to see.
"""
import app_states_test
from app_states_test import *

CHECKS.clear()
RULES = 'http://127.0.0.1:8080/emulator/v1/projects/rakta-bandhan-india:securityRules'

# ---------------------------------------------------------------- the screen, closer

def size(): return tuple(map(int, re.findall(r'(\d+)x(\d+)', sh('wm size'))[-1]))

def nodes():
    """Everything on the screen now, with its middle and whether it can be pressed."""
    screen(); out = []
    for n in re.findall(r'<node [^>]*>', sh('cat /sdcard/u.xml')):
        a = dict(re.findall(r'([\w-]+)="([^"]*)"', n)); b = [int(v) for v in re.findall(r'\d+', a.get('bounds', ''))]
        if len(b) == 4: out.append({**a, 'name': a.get('text') or a.get('content-desc') or '', 'x': (b[0] + b[2]) // 2, 'y': (b[1] + b[3]) // 2})
    return out

def touch(n): sh(f'input tap {n["x"]} {n["y"]}'); time.sleep(0.6)

def can_press(label):
    find(label); hit = [n for n in nodes() if n['name'].startswith(label)]
    return any(n['enabled'] == 'true' and n['clickable'] == 'true' for n in hit)

def keyboard(): return 'mInputShown=true' in sh('dumpsys input_method')

def swipe(up=True):
    """A slow finger on the middle of the page, above the keyboard if it is open; then until nothing moves any more."""
    w, h = size(); low, high = (.42, .2) if keyboard() else (.7, .4)
    if not up: low, high = high, low
    sh(f'input swipe {w // 2} {int(h * low)} {w // 2} {int(h * high)} 700'); time.sleep(1)

def seen(s, label): return s.get(label) or next((p for t, p in s.items() if t.startswith(label)), None) or next((p for t, p in s.items() if label in t), None)

def reach(label, tries=12):
    """Scrolls down until [label] is on the screen, clear of the bar at the bottom, or until the page goes no further."""
    before = None
    for i in range(tries):
        s = screen(); hit = seen(s, label)
        if hit and (hit[1] < size()[1] * (0.45 if keyboard() else 0.88) or hit == before): return hit
        before = hit; swipe()
    raise AssertionError(f'"{label}" is nowhere on this page: ' + ' | '.join(s).replace('&#10;', ' ')[:900])

def press(label): x, y = reach(label); sh(f'input tap {x} {y}'); time.sleep(0.6)

HEADER = {'More': -1, 'Notifications': -2, 'Voice call': -2, 'Messages': -3}
def icon(label, card=None):
    """A button that is only a picture. Android's list doesn't always tell its name: then by its place at the top right, or on the [card]th story."""
    w, h = size(); all_ = nodes(); inside = (lambda n: n['y'] > h * 0.15) if card is not None else (lambda n: n['y'] < h * 0.15)
    if label == 'Notifications' and any(n['name'] == 'Requests' for n in all_): tap('Community'); time.sleep(1); all_ = nodes()  # on Requests its place is taken by Messages
    named = [n for n in all_ if n['name'].startswith(label) and inside(n)]
    if not named:
        blank = sorted((n for n in all_ if n['clickable'] == 'true' and not n['name'] and inside(n) and n['x'] > w * (0.8 if card is not None else 0.3)), key=lambda n: (n['y'], n['x']) if card is not None else n['x'])
        named = blank if card is not None else blank[HEADER[label]:][:1]
    assert named, f'no button "{label}": ' + ' | '.join(n['name'] for n in all_ if n['name'])[:300]
    touch(named[card or 0])

def switch(label):
    """The switch itself, not the words beside it."""
    reach(label); touch(next(n for n in nodes() if n['checkable'] == 'true' and n['name'].startswith(label)))

def keyboard_off():
    if keyboard(): key('BACK'); time.sleep(0.6)

def place(box=0):
    """The [box]th place to type, scrolling back up to it if needed."""
    for _ in range(5):
        found = [n for n in nodes() if n.get('class') == 'android.widget.EditText']
        if len(found) > box: return found[box]
        swipe(up=False)
    raise AssertionError(f'no place to type number {box + 1}')

def empty(n):
    """Takes out what stands there, from the end and from the front."""
    long = len(n.get('text', '')) + 3; sh('input keyevent 123 ' + '67 ' * long); sh('input keyevent ' + '112 ' * long)

def finger(x, y, to_y=None, ms=900):
    """A finger put down there, moved up to [to_y] or held still, and lifted.
    Before Android 12 `input` doesn't say that it is a finger. Flutter then shows no small menu, and closes the keyboard at a touch beside the text: there the simulated phone's own glass is used."""
    to_y = y if to_y is None else to_y
    if sdk() >= 31: sh(f'input swipe {x} {y} {x} {to_y} {ms}'); return
    (pw, ph), (w, h) = [tuple(map(int, s)) for s in re.findall(r'(\d+)x(\d+)', sh('wm size'))][0], size(); k = min(pw / w, ph / h)  # a smaller page stands in the middle of the glass
    at = lambda v, down: adb('emu', 'event', 'mouse', str(round((pw - w * k) / 2 + x * k)), str(round((ph - h * k) / 2 + v * k)), '0', str(down))
    end = time.time() + ms / 1000; at(y, 1)
    for i in range(1, 9):
        if to_y != y: at(round(y + (to_y - y) * i / 8), 1)
        time.sleep(max(0, end - time.time()) / (9 - i))
    at(to_y, 0)

def pick(what):
    """Presses [what] in the small menu of a text box: by the picture, or else by Android's list."""
    name = 'menu_' + what.replace(' ', '_'); shot(name); at = in_picture(what, name)
    if at: sh(f'input tap {at[0]} {at[1]}')
    else: tap(what, 6)

def held(n, what):
    """A long press there, then [what] in the small menu: how a person cuts and pastes."""
    if not keyboard(): touch(n); until(keyboard, 8, 'the keyboard'); time.sleep(1.2); n = place()  # first, for it moves the page
    for again in (False, True):
        finger(n['x'], n['y']); time.sleep(0.8)
        try: pick(what); break
        except AssertionError:
            if again: raise
            print(f'    "{what}" came with the second long press'); n = place()
    time.sleep(0.8)

def write(text, box=0, clear=False, keep=False):
    """Types into the [box]th place to type; the keyboard goes away again unless [keep]."""
    n = place(box); touch(n)
    if clear: empty(n)
    sh("input text '" + text.replace(' ', '%s') + "'"); time.sleep(0.6)
    if not keep: keyboard_off()

def never(*words, where=None):
    """None of [words] is on the screen (or in [where])."""
    s = screen() if where is None else where; bad = [(w, t) for w in words for t in s if w in t]; assert not bad, f'"{bad[0][0]}" must not be here: {bad[0][1][:200]}'
    return s

# ---------------------------------------------------------------- the people and their papers

def wipe(*names):
    for c in names:
        for k in ls(c): delete(f'{c}/{k}')

def raised(rid, status='open', group='A+', **x):
    """A request of the phone's own person."""
    put(f'requests/{rid}', {'requester_uid': ME, 'requester_name': 'Arun Kumar', 'requester_username': ME, 'blood_group': group, 'units_needed': 1, 'urgency': 'urgent',
        'location_label': 'Test hospital', 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27, 'status': status, 'created_at': now(), 'expires_at': now(21600), 'purge_at': now(3e7), **x})
    return rid

def helped(rid='mine', **x):
    """The phone's person asked, Priya accepted."""
    update(f'donors/{OTHER}', {'active_request_id': rid})
    match(rid, requester=ME, name='Arun Kumar', matched_donor_id=OTHER, matched_donor_name='Priya Sharma', matched_donor_username=OTHER, **x); return rid

def donation(i, days, uid=ME, **x):
    put(f'donation_history/h{i}', {'donor_id': uid, 'request_id': f'h{i}', 'donation_date': now(-days * 86400), 'confirmed_by': 'self', 'hospital': f'Hospital {i}, Chennai', 'blood_group': 'A+', **x})

def story(sid, uid=OTHER, **x):
    put(f'community_stories/{sid}', {'author_uid': uid, 'author_username': uid, 'topic': 'Gratitude', 'body': f'Story {sid}', 'created_at': now(-3600), **x})

def _set_rules(text):
    q = urllib.request.Request(RULES, method='PUT', headers={'Content-Type': 'application/json'}, data=json.dumps({'rules': {'files': [{'name': 'firestore.rules', 'content': text}]}}).encode())
    urllib.request.urlopen(q, timeout=20).read()

@contextlib.contextmanager
def refuses(*collections):
    """The server refuses to show these collections to anybody, as with a broken sign-in."""
    with open('backend/firestore.rules', encoding='utf-8') as f: rules = f.read()
    broken = rules
    for c in collections:
        broken, n = re.subn(r'(match /%s/\{\w+\} \{.*?allow read: if).*?;' % c, r'\1 false;', broken, count=1, flags=re.S); assert n == 1, c
    _set_rules(broken); time.sleep(1)
    try: yield lambda: (_set_rules(rules), time.sleep(1))
    finally: _set_rules(rules)

def message_bar(name):
    """Whether the picture [name] has the dark bar of a message at the bottom."""
    from PIL import Image
    im = Image.open(f'{SHOTS}/{name}.png').convert('L'); return im.getpixel((20, int(im.height * .93))) < 110

def open_my_page(row): tap('My Page'); time.sleep(1); press(row); time.sleep(1)

# ---------------------------------------------------------------- nothing there yet (4, 9, 12, 16)

@check
def nothing_yet():
    """A member with nothing: every list says so in a few true words, and nobody is invented."""
    quiet_start(); wipe('community_stories', 'testimonials', 'announcements', 'public_stats'); opened()
    says('No requests near you right now'); says('Need blood yourself?'); shot('none_requests'); tap('Yours'); says('No requests yet'); shot('none_yours')
    icon('Messages'); says('No conversations yet'); find('Request blood'); find('Find donors'); shot('none_messages'); key('BACK'); time.sleep(1)
    icon('Notifications'); says('You’re all caught up'); shot('none_notifications'); key('BACK'); time.sleep(1)
    tap('Community'); says('No stories yet'); says('Share your story'); shot('none_stories'); press('Testimonials'); says('No testimonials yet'); shot('none_testimonials'); key('BACK'); time.sleep(1)
    tap("What's new"); says('No announcements yet'); shot('none_news'); tap('Impact'); says('No donations recorded this month yet'); shot('none_impact')
    tap('My Page'); time.sleep(1); reach('Your impact'); says('Your first donation starts your journey'); never('lives', 'people helped', 'units'); shot('none_my_page')
    press('Donation history &amp; certificates'); says('No donations recorded yet'); find('See who needs help'); never('people helped', ' units'); shot('none_history'); tap('See who needs help'); says('No requests near you right now')

@check
def own_requests():
    """One open request, then two, then only old ones: Requests and Messages say what is true, and their buttons lead there. Closing the app loses nothing."""
    quiet_start(); raised('one'); opened(); tap('Yours'); says('Searching for a donor'); find('Track request'); shot('one_request')
    icon('Messages'); says('Your request is active'); shot('one_messages'); tap('View my request'); says('Searching for a donor'); says('Test hospital'); closed(False)
    raised('two', location_label='Second hospital'); opened(); tap('Yours'); says('Test hospital'); says('Second hospital'); shot('two_requests')
    icon('Messages'); says('Your requests are active'); tap('View my requests'); says('Second hospital'); shot('view_my_requests')
    icon('Messages'); tap('Find donors'); time.sleep(3); shot('messages_find'); assert any('Search' in t or 'near you' in t or 'O+' in t for t in screen()), list(screen())
    for r in ('one', 'two'): update(f'requests/{r}', {'status': 'cancelled', 'cancelled_at': now()})
    closed(); opened(); icon('Messages'); says('No conversations yet'); find('Request blood')

@check
def finished_requests():
    """A completed and a run-out request: said so, and nothing to track any more."""
    quiet_start(); raised('done', 'fulfilled', matched_donor_id=OTHER, matched_donor_name='Priya Sharma', matched_donor_username=OTHER, matched_at=now(-7200), fulfilled_at=now(-3600), donor_confirmed_at=now(-3700), requester_confirmed_at=now(-3600))
    raised('late', created_at=now(-7 * 3600), expires_at=now(-3600), location_label='Late hospital'); opened(); tap('Yours'); says('Completed'); says('Expired — no donor in time', 12); s = never('Track request'); shot('finished_requests')
    until(lambda: get('requests/late')['status'] == 'expired', 8, 'the old request to run out')
    press('View details'); time.sleep(2); shot('finished_details'); never('Cancel this request')

# ---------------------------------------------------------------- asking for blood by hand (4, 19)

@check
def request_by_hand():
    """Every question answered with a finger: the button works only then, and the request says exactly that."""
    quiet_start(); opened(); tap('Need blood yourself?'); says('Who needs blood?'); says('Answer every question to continue'); assert not can_press('Alert nearby donors'), 'it can be sent without answers'; shot('form_empty')
    tap('One unit more'); tap('One unit more'); tap('B+'); time.sleep(0.6); assert not can_press('Alert nearby donors'), 'it can be sent without how urgent'; tap('Critical'); says('Your number stays private'); shot('form_critical')
    until(lambda: can_press('Alert nearby donors'), 30, 'the place to be found'); shot('form_full'); tap('Alert nearby donors'); until(mine, 15, 'the request'); (rid, r), = mine().items()
    assert (r['blood_group'], r['units_needed'], r['urgency'], r['status']) == ('B+', 2, 'critical', 'open') and abs(r['lat'] - 13.08) < .02 and abs(r['lng'] - 80.27) < .02 and not any('phone' in k for k in r), r
    says('earching', 10); shot('form_sent'); key('BACK'); time.sleep(2); shot('form_back')

@check
def request_without_location():
    """Location refused for good: the place is found by typing, and that place is what gets stored."""
    quiet_start(); fine = ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION')
    for p in fine: refused(p)
    try:
        opened(); tap('Need blood yourself?'); says('Who needs blood?'); tap('AB+'); time.sleep(0.6); tap('Normal'); assert not can_press('Alert nearby donors'), 'sent without a place'; tap('Use current location'); says('Open settings', 12); says('We can', 12); shot('no_location_form')
        write('Zzqxv', keep=True); says('No place found', 20); shot('no_place_found'); empty(place(0)); time.sleep(1); write('Adyar', keep=True); x, y = until(lambda: next((p for t, p in screen().items() if 'Adyar' in t and t != 'Adyar'), None), 20, 'the found places'); time.sleep(1); shot('places_above_keyboard'); assert keyboard(), 'the keyboard is gone'
        n = [p for t, p in screen().items() if 'Adyar' in t and t != 'Adyar']; print('    places above the keyboard:', len(n)); assert n[0][1] < size()[1] * .55, n; never('Alert nearby donors'); sh(f'input tap {int(size()[0] * .865)} {place(0)["y"]}'); time.sleep(1); never('Adyar'); shot('place_cleared')
        write('Adyar', keep=True); x, y = until(lambda: next((p for t, p in screen().items() if 'Adyar' in t and t != 'Adyar'), None), 20, 'the found places'); sh(f'input tap {x} {y}'); time.sleep(1); keyboard_off(); shot('no_location_found')
        until(lambda: can_press('Alert nearby donors'), 8, 'the button'); tap('Alert nearby donors'); until(mine, 15, 'the request'); (_, r), = mine().items(); print('    stored:', r['location_label'], r['lat'], r['lng'])
        assert 'Adyar' in r['location_label'] and abs(r['lat'] - 13.0) < .05 and abs(r['lng'] - 80.25) < .05, r
    finally:
        for p in fine: refused(p, False)

@check
def cancel_by_hand():
    """Cancelling asks first; "Keep it" keeps it; then it is over for both."""
    quiet_start(); rid = helped(); opened(); show('track', rid); past_safety('Priya Sharma'); press('Cancel this request'); says('Cancel this request?'); shot('cancel_asks'); tap('Keep it'); time.sleep(1.5); assert get(f'requests/{rid}')['status'] == 'matched'
    press('Cancel this request'); time.sleep(0.6); tap('Cancel request'); until(lambda: get(f'requests/{rid}')['status'] == 'cancelled', 8, 'the request to be cancelled'); says('ancelled', 6); shot('cancelled')
    until(lambda: active(OTHER) is None, 15, 'the donor to be free')

@check
def request_not_there():
    """A link to a request that is gone: every page says something true and has a way back."""
    opened()
    for page_ in ('track', 'detail', 'match', 'chat', 'searching'):
        show(page_, 'not_there'); time.sleep(4); s = screen(); shot('gone_' + page_); print(f'    {page_}:', ' | '.join(t for t in s if len(t) > 12)[:220].replace('&#10;', ' ')); never('null', 'Exception', 'permission-denied', where=s); assert pid(), 'the app crashed'
        if page_ == 'track': assert 'Request not found' in ' '.join(s), 'a request that is gone is called a bad connection'

@check
def nobody_to_help():
    """Searching when no donor is around: the person asking is not counted as one (tester 2, 31 December)."""
    quiet_start()
    for u in (OTHER, THIRD): update(f'donors_public/{u}', {'is_available': False})
    opened(); show('searching', raised('alone', group='O+')); says('earching'); time.sleep(8); s = screen(); shot('nobody_to_help'); print('    it says:', ' | '.join(t for t in s if 'donor' in t.lower())[:300]); never('1 compatible', '2 compatible', where=s)

# ---------------------------------------------------------------- papers with holes in them (4, 9, 10, 12, 15)

@check
def broken_requests():
    """Requests with most fields missing: shown with sensible words, never "null", and the good ones beside them stay."""
    quiet_start(); raised('good'); put('requests/bare', {'requester_uid': ME, 'status': 'open', 'created_at': now(-60), 'expires_at': now(20000)}); put('requests/bare_match', {'requester_uid': ME, 'status': 'matched', 'matched_donor_id': OTHER, 'created_at': now(-60), 'matched_at': now(-30)})
    put('requests/near', {'requester_uid': OTHER, 'status': 'open', 'blood_group': 'A+', 'geohash': 'tf346t4ud', 'lat': 13.08, 'lng': 80.27, 'created_at': now(-60), 'expires_at': now(20000)})
    opened(); time.sleep(2); s = never('null'); shot('broken_near'); assert any('Location not given' in t for t in s), list(s); tap('Yours'); says('Test hospital'); never('null'); shot('broken_yours')
    for page_, rid in (('track', 'bare'), ('track', 'bare_match'), ('detail', 'near'), ('chat', 'bare_match')):
        show(page_, rid); time.sleep(3); s = never('null'); shot(f'broken_{page_}_{rid}'); print(f'    {page_} {rid}:', ' | '.join(s)[:200].replace('&#10;', ' '))
        if 'Got it' in s: tap('Got it'); never('null')
    closed(False); opened(); icon('Messages'); says('onor'); s = never('null'); shot('broken_messages'); print('    messages:', ' | '.join(s)[:200].replace('&#10;', ' '))

@check
def broken_stories():
    """One broken story, as a tampered app could post it, never takes the good ones away."""
    quiet_start(); wipe('community_stories'); story('good'); put('community_stories/bare', {'author_uid': OTHER, 'created_at': now(-60)}); story('aspect', image_aspect='wide', image_url='x'); story('odd', topic=5, blood_group=7)
    opened(); tap('Community'); says('Story good', 10); reach('Story good'); never('null'); shot('broken_stories')

@check
def broken_history():
    """Donation records with holes, and one the list can't place: rows and certificate still come, with sensible words."""
    quiet_start(); donation(1, 200); put('donation_history/h2', {'donor_id': ME, 'donation_date': now(-100 * 86400)}); put('donation_history/h3', {'donor_id': ME, 'hospital': 'No date hospital'}); update(f'donors/{ME}', {'name': None})
    opened(); time.sleep(1); open_my_page('Donation history &amp; certificates'); says('Hospital 1'); says('Blood donation'); s = never('null'); shot('broken_history'); tap('View certificate, donation at Blood donation'); says('A Rakta Bandhan donor'); never('null'); shot('broken_certificate')

# ---------------------------------------------------------------- the donation happened (7, 8)

def impact(): return int((get('public_stats/impact') or {}).get('donations_this_month', 0))

@check
def donor_confirms_first():
    """The donor presses three times: one line in Notifications, without a name; then the requester confirms by hand and it is completed once."""
    quiet_start(); before = impact(); rid = helped(); opened(); race((OTHER, 'donated', rid, 3)); icon('Notifications'); s = says('Donation confirmed'); never('Priya', where=s); shot('feed_donor_confirmed')
    assert sum('A donor has confirmed the donation for your blood request.' in t for t in s) == 1, list(s); tap('View request'); past_safety('says they donated'); shot('please_confirm'); press('Confirm donation received'); says('Did Priya Sharma donate?'); shot('did_they_donate'); tap('Yes, donation received')
    until(lambda: get(f'requests/{rid}')['status'] == 'fulfilled', 8, 'completion'); says('Donation received', 8); shot('completed_requester'); time.sleep(3); key('BACK'); time.sleep(1); s = says('Donation completed', 8); never('Donation confirmed', where=s); shot('feed_completed')
    assert impact() == before + 1, f'the impact counter went from {before} to {impact()}'; assert len(ls('donation_history')) == 1, ls('donation_history')

@check
def requester_confirms_first():
    """The requester confirms first: still matched, "waiting" on every page; the donor confirms: completed once, also after a second press."""
    quiet_start(); before = impact(); rid = helped(); opened(); show('track', rid); past_safety('Mark donation received'); press('Mark donation received'); tap('Yes, donation received'); until(lambda: get(f'requests/{rid}').get('requester_confirmed_at'), 8, 'the confirmation')
    assert get(f'requests/{rid}')['status'] == 'matched'; says('waiting for Priya Sharma'); never('Mark donation received', 'Cancel this request'); shot('waiting_for_donor'); key('BACK'); time.sleep(1); tap('Yours'); says('Waiting for the donor to confirm'); shot('waiting_in_list')
    icon('Notifications'); s = says('accepted your request'); never('Donation confirmed', where=s); shot('feed_requester_first'); race((OTHER, 'donated', rid)); until(lambda: get(f'requests/{rid}')['status'] == 'fulfilled', 8, 'completion'); says('Donation completed', 8)
    race((ME, 'received', rid, 2)); time.sleep(3); assert impact() == before + 1 and len(ls('donation_history')) == 1, (before, impact(), ls('donation_history'))

@check
def donor_sees_completion():
    """The donor confirmed and still looks at the page when the requester confirms too: it says so by itself, and the rest period starts."""
    quiet_start(); update(f'donors/{ME}', {'active_request_id': REQ}); match(); opened(); show('match'); press('I’ve donated'); says('Did you donate for this request?'); shot('did_you_donate'); tap('Yes, I donated'); until(lambda: get(f'requests/{REQ}').get('donor_confirmed_at'), 8, 'the confirmation'); says('Waiting for Priya'); shot('donor_waits')
    race((OTHER, 'received', REQ)); time.sleep(4); s = screen(); shot('donor_completed'); print('    the donor sees:', ' | '.join(s)[:300].replace('&#10;', ' ')); assert any('onation' in t for t in s) and not any('Waiting for Priya' in t for t in s), list(s)
    until(lambda: get(f'donors/{ME}').get('reactivation_scheduled_at'), 15, 'the rest period'); g = until(lambda: get(f'donation_history/{REQ}'), 10, 'the record')['blood_group']; assert g == 'O+', f'the record says {g}: the group of the patient, not of the donor'

@check
def donor_confirms_second():
    """The requester has confirmed; the donor's press completes it, so their own app writes the record: with their own blood group, on the certificate too."""
    quiet_start(); update(f'donors/{ME}', {'active_request_id': REQ}); match(); opened(); race((OTHER, 'received', REQ)); until(lambda: get(f'requests/{REQ}').get('requester_confirmed_at'), 8, "the requester's confirmation")
    show('match'); press('Confirm my donation'); tap('Yes, I donated'); until(lambda: get(f'requests/{REQ}')['status'] == 'fulfilled', 10, 'completion'); g = until(lambda: get(f'donation_history/{REQ}'), 10, 'the record')['blood_group']; shot('donor_completes'); assert g == 'O+', f'the record says {g}'
    closed(); opened(); open_my_page('Donation history &amp; certificates'); tap('View certificate, donation at'); s = says('O+ blood', 10); never('A+ blood', where=s); shot('certificate_own_group')

@check
def both_flags_but_still_matched():
    """Both confirmations saved but the request not closed (a phone died in between): no page asks for either again."""
    quiet_start(); both = {'donor_confirmed_at': now(-60), 'requester_confirmed_at': now(-30)}; rid = helped(**both); opened(); show('track', rid); time.sleep(3)
    if 'Got it' in screen(): tap('Got it')
    s = never('Confirm donation received', 'Mark donation received', 'Cancel this request'); shot('flags_requester'); print('    requester sees:', ' | '.join(s)[:300].replace('&#10;', ' '))
    delete('requests/mine'); update(f'donors/{ME}', {'active_request_id': REQ}); match(**both); show('match'); time.sleep(3); s = never('I’ve donated', 'I can’t make it'); shot('flags_donor'); print('    donor sees:', ' | '.join(s)[:300].replace('&#10;', ' '))

# ---------------------------------------------------------------- messages (7, 8, 9)

def wrote(text, by=OTHER, rid=REQ): message(text); update(f'requests/{rid}', {'last_message': {'text': text, 'sender_uid': by, 'sent_at': now()}})

@check
def conversation_row():
    """A conversation: name, what it is about, the last message; a new one is marked until it is opened; after the donation it moves to "Earlier" and is closed."""
    clear_chat(); opened(); wrote('On my way down'); s = until(lambda: any('unread' in t for t in screen()) and screen(), 10, 'the unread mark'); shot('unread_badge')
    icon('Messages'); s = says('Priya Sharma'); assert any('On my way down' in t for t in s) and any('Their A+ request' in t for t in s) and any('unread' in t for t in s), list(s); shot('unread_row')
    tap('Conversation with Priya Sharma'); says('On my way down'); find('(input)'); time.sleep(2); key('BACK'); time.sleep(1.5); never('unread'); shot('read_row')
    update(f'requests/{REQ}', {'status': 'fulfilled', 'fulfilled_at': now(), 'donor_confirmed_at': now(), 'requester_confirmed_at': now()}); says('Earlier', 8); says('Priya Sharma'); shot('earlier_row'); tap('Conversation with Priya Sharma'); says('Donation completed'); never('(input)'); shot('closed_chat')

@check
def block_and_report():
    """Report from the chat's menu reaches the team; "Block and close" asks first, then the match is over, the request goes to others, and the team can still read the chat."""
    clear_chat(); wipe('reports'); message('Send-me-money'); opened(); show('chat'); find('(input)', 10); icon('More'); shot('chat_menu'); tap('Report'); says('Report Priya'); shot('report_reasons'); tap('Asked for or offered money'); says('Report sent'); r = until(lambda: ls('reports'), 6, 'the report'); assert OTHER in str(r) and ME in str(r), r
    time.sleep(4); icon('More'); tap('Block and close chat'); says('Block Priya and close this chat?'); shot('block_asks'); tap('Not now'); time.sleep(1); find('(input)'); icon('More'); tap('Block and close chat'); tap('Block and close'); flashes('open to other donors'); never('(input)'); shot('blocked')
    r = get(f'requests/{REQ}'); assert r['status'] == 'open' and not r.get('matched_donor_id') and active(ME) is None and OTHER in ls(f'donors/{ME}/blocked'), r
    chat = until(lambda: next(iter(ls('reports').values())).get('chat'), 20, "the team's copy of the chat"); assert 'Send-me-money' in str(chat), chat
    until(lambda: not ls(f'requests/{REQ}/messages'), 10, 'the messages to be gone for the next donor')

@check
def blocked_donor_stays_away():
    """The requester blocks the donor: the request goes to others, that donor is free, and can't accept this request or the next one. Somebody else can."""
    quiet_start(); rid = helped()
    with browser(f'?as={THIRD}'):
        free(THIRD); opened(); opened(THIRD); show('chat', rid); find('(input)', 10); icon('More'); tap('Block and close chat'); s = says('can’t accept your requests any more'); says('goes back to other donors'); shot('block_donor_asks')
        tap('Block and close'); says('Your request is open to other donors again', 10); shot('block_donor_done'); r = get(f'requests/{rid}'); assert r['status'] == 'open' and not r.get('matched_donor_id'), r
        until(lambda: active(OTHER) is None, 15, 'the blocked donor to be free'); assert race((OTHER, 'accept', rid)) == ['InvalidRequestException']
        raised('second'); assert race((OTHER, 'accept', 'second')) == ['InvalidRequestException']
        assert race((THIRD, 'accept', rid)) == ['ok']; assert get(f'requests/{rid}')['matched_donor_id'] == THIRD

@check
def find_another_donor():
    """The donor doesn't come: "Find another donor" asks first, then the same request is open to everybody else, the donor is free and told, and can't take it again."""
    quiet_start(); rid = helped(); opened(); show('track', rid); past_safety('Priya Sharma'); press('Find another donor'); says('can’t accept your requests again'); shot('another_donor_asks'); tap('Not now'); time.sleep(1); assert get(f'requests/{rid}')['status'] == 'matched'
    press('Find another donor'); time.sleep(.6); tap('Ask other donors'); says('Your request is open to other donors again', 12); never('Priya', 'Find another donor'); shot('another_donor_done'); r = get(f'requests/{rid}'); assert r['status'] == 'open' and not r.get('matched_donor_id') and r.get('released_by') == 'requester', r
    until(lambda: active(OTHER) is None, 15, 'the donor to be free'); assert race((OTHER, 'accept', rid)) == ['InvalidRequestException']; find('Cancel this request')

@check
def blocked_donor_is_told():
    """A donor who was blocked presses Accept on that person's next request: it says they can't, and they stay free."""
    quiet_start(); put(f'donors/{OTHER}/blocked/{ME}', {'created_at': now(-600)}); rid = ask('not_for_me'); opened(); show('detail', rid); tap('Accept &amp; help', 12); agree(); tap('Yes, I will go'); flashes('accept this request'); shot('blocked_accepts')
    assert get(f'requests/{rid}')['status'] == 'open' and active(ME) is None

@check
def block_after_confirming():
    """Blocked after one of the two confirmed the donation: the chat closes, the match stays, and the donation can still be completed."""
    clear_chat(); update(f'requests/{REQ}', {'donor_confirmed_at': now()}); opened(); show('chat'); find('(input)', 10); icon('More'); tap('Block and close chat'); s = says('Block Priya and close this chat?'); never('other donors', where=s); tap('Block and close'); says('You closed this chat.', 8); never('(input)'); shot('block_confirmed')
    r = get(f'requests/{REQ}'); assert r['status'] == 'matched' and r['matched_donor_id'] == ME and r['chat_closed_by'] == ME, r

@check
def one_broken_entry():
    """Somebody's tampered app wrote nonsense: that one entry is missing, and the rest of Find, Notifications, Messages and the chat is there."""
    clear_chat(); free(THIRD); person('broken_one', 'Brokenname', 'O+'); update('donors_public/broken_one', {'lat': 'abc'})
    raised('bad_note', 'expired', expired_at='x'); raised('good_note', 'expired', expired_at=now(-60)); match('bad_talk', last_message={'text': 'Broken-line', 'sender_uid': OTHER, 'sent_at': now()}, requester_read_at='x', donor_read_at='x')
    message('Before-it'); put(f'requests/{REQ}/messages/bad', {'sender_uid': OTHER, 'kind': 'location', 'text': 'Broken-place', 'lat': 'x', 'lng': 'x', 'sent_at': now(), 'purge_at': now(1e6)}); message('After-it')
    try:
        opened(); tap('Find'); find('O+&#10;Meena', 25); never('Brokenname'); shot('broken_find'); tap('Community'); time.sleep(1)
        icon('Notifications'); says('No donor'); shot('broken_notifications'); key('BACK'); time.sleep(1)
        tap('Request'); icon('Messages'); s = says('Priya Sharma'); never('Broken-line', where=s); shot('broken_messages'); key('BACK'); time.sleep(1)
        show('chat'); says('Before-it', 10); s = says('After-it'); never('Broken-place', where=s); find('(input)'); shot('broken_chat')
    finally:
        for p in ('donors/broken_one', 'donors_public/broken_one', 'usernames/broken_one', 'requests/bad_note', 'requests/good_note', 'requests/bad_talk'): delete(p)

@check
def share_number():
    """The number goes out only after asking, and as a message."""
    clear_chat(); opened(); show('chat'); find('(input)', 10); never('98765'); icon('More'); tap('Share my number'); says('Share your number with Priya?'); says('••••• ••210'); shot('share_number_asks'); tap('Not now'); time.sleep(1); assert not ls(f'requests/{REQ}/messages')
    icon('More'); tap('Share my number'); time.sleep(0.6); tap('Share my number'); m = until(lambda: ls(f'requests/{REQ}/messages'), 8, 'the message'); assert '9876543210' in str(m).replace(' ', ''), m; shot('number_shared')

@check
def long_message():
    """1200 letters of Tamil pasted: the box stops at 1000 letters, not in the middle of one, and what fits arrives whole."""
    word = 'அம்மா '; clear_chat(); opened(); tell(ME, 'copy ' + word * 300); time.sleep(9); show('chat'); find('(input)', 10); held(place(), 'Paste'); shot('long_message'); tap('Send'); m = until(lambda: ls(f'requests/{REQ}/messages'), 15, 'the message')
    text, = [v['text'] for v in m.values()]; print(f'    {len(text)} signs sent of {len(word) * 300}'); assert text.strip() == (word * 250).strip(), f'{len(text)} signs: …{text[-20:]!r}'

def away(): home(); until(lambda: PKG not in top() and state(ME)['app'] == 'paused', 10, 'the app to be in the background'); time.sleep(3)

@check
def pushes_lead_there():
    """A tap on a message or on "please confirm" opens that chat or request, once."""
    def note(kind, title, rid): push(kind, '', rid=rid, **{'gcm.n.e': '1', 'gcm.notification.title': title, 'gcm.notification.body': 'Test', 'gcm.notification.android_channel_id': 'requests'}); sh('cmd statusbar expand-notifications'); tap(title, 10)
    clear_chat(); message('Hello-from-Priya'); opened(); away(); note('chat', 'New message', REQ); says('Hello-from-Priya', 15); find('(input)'); shot('push_chat'); one_app()
    helped('mine', donor_confirmed_at=now(-5)); away(); note('request', 'Please confirm', 'mine'); past_safety('says they donated'); shot('push_confirm'); one_app()
    closed(); note('chat', 'Message while closed', REQ); says('Hello-from-Priya', 40); shot('push_chat_closed')

@check
def without_notifications():
    """Notifications refused: the app works, its own list still fills, and the chat says why the phone won't ring."""
    quiet_start(); rid = helped(); notifications(False)
    try: opened(); icon('Notifications'); says('accepted your request'); shot('refused_feed'); key('BACK'); time.sleep(1); show('chat', rid); past_safety('Notifications are off'); shot('refused_chat')
    finally: notifications(True)

@check
def alert_topic():
    """The phone listens for its own blood group; when the group is corrected, for the new one. Needs Google's push service, not the live server."""
    def topic(): return (re.findall(r'rb_push_topic">([^<]*)', sh(f'cat /data/data/{PKG}/shared_prefs/FlutterSharedPreferences.xml')) or [None])[0]
    opened(); until(lambda: topic() == 'bg_Opos', 40, 'the alerts for O+'); update(f'donors/{ME}', {'blood_group': 'B-'}); update(f'donors_public/{ME}', {'blood_group': 'B-'}); closed(); opened(); until(lambda: topic() == 'bg_Bneg', 40, f'the alerts for B-, it has {topic()}')

# ---------------------------------------------------------------- the server refuses, the network fails (9, 10, 12, 15)

@check
def refused_reads():
    """The server refuses: friendly words with a way on, never a code; and once it works again, "Retry" is enough."""
    quiet_start(); wipe('community_stories'); story('good'); donation(1, 200); RAW = ('permission-denied', 'PERMISSION', 'cloud_firestore', 'Exception')
    with refuses('community_stories', 'donation_history') as back:
        opened(); tap('Community'); s = says("Couldn't load stories", 12); never(*RAW, where=s); assert any('Sign out and back in' in t for t in s), list(s); shot('refused_stories'); open_my_page('Donation history &amp; certificates'); s = says("Couldn't load donation history", 12); never(*RAW, where=s); shot('refused_history')
        back(); tap('Retry'); says('Hospital 1', 12); key('BACK'); time.sleep(1); tap('Community'); press('Retry' if any(t.startswith('Retry') for t in screen()) else 'Try again'); says('Story good', 12); shot('stories_back')

@check
def refused_requests():
    """The same for requests, messages and notifications."""
    RAW = ('permission-denied', 'PERMISSION', 'cloud_firestore', 'Exception'); closed(False) if pid() else None; sh(f'pm clear {PKG}')
    for p in ('POST_NOTIFICATIONS', 'RECORD_AUDIO', 'ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION'): sh(f'pm grant {PKG} android.permission.{p}')
    for k in ls('requests'): k == REQ or delete(f'requests/{k}')  # with one of their own the app opens on that
    with refuses('requests') as back:
        opened(); s = says('Couldn’t load requests', 12); never(*RAW, where=s); shot('refused_requests'); icon('Messages'); s = says('Couldn’t load your messages', 12); never(*RAW, where=s); shot('refused_messages'); key('BACK'); time.sleep(1)
        icon('Notifications'); time.sleep(4); s = never(*RAW); shot('refused_notifications'); print('    notifications:', ' | '.join(s)[:200]); key('BACK'); time.sleep(1); tap('Request'); back(); tap('Retry' if any(t.startswith('Retry') for t in screen()) else 'Try again'); says('You accepted', 12)

@check
def start_without_internet():
    """No internet at the start: the app opens from what the phone has, within seconds, and never calls something it hasn't loaded empty."""
    wipe('community_stories'); story('unseen'); opened(); says('Test hospital'); closed()
    with no_internet():
        t = time.time(); sh(f'am start -n {PKG}/.MainActivity'); until(lambda: 'My Page' in screen(), 30, 'the app to open'); print(f'    open after {time.time() - t:.0f}s'); says('Test hospital', 10); shot('offline_start')
        tap('Community'); time.sleep(6); s = screen(); shot('offline_community'); print('    community:', ' | '.join(s)[:200].replace('&#10;', ' ')); never('No stories yet', where=s); tap('My Page'); time.sleep(2); never('Couldn’t load your profile', 'Your first donation starts your journey'); shot('offline_my_page')
    tap('Community'); says('Story unseen', 60)

@check
def nothing_is_said_without_internet():
    """Nothing in the phone's memory, no internet, and meanwhile a request nearby and a donor for one's own: no list may say that there is nothing; online again they fill by themselves."""
    quiet_start(); opened(); says('No requests near you right now'); tap('Yours'); says('No requests yet'); icon('Messages'); says('No conversations yet'); closed()
    with no_internet():
        helped(); ask('near', location_label='Near hospital'); sh(f'am start -n {PKG}/.MainActivity'); until(lambda: 'My Page' in screen(), 30, 'the app to open')
        s = says('Couldn’t load requests', 15); never('No requests near you', where=s); shot('offline_near'); tap('Yours'); s = says('Couldn’t load requests', 15); never('No requests yet', where=s); shot('offline_yours')
        icon('Messages'); s = says('Couldn’t load your messages', 15); never('No conversations yet', where=s); shot('offline_messages'); key('BACK'); time.sleep(1)
    says('Priya Sharma accepted', 60); shot('online_yours'); tap('Near you'); says('Near hospital', 30); icon('Messages'); says('Priya', 20); shot('online_messages')

@check
def own_request_first():
    """A donor accepted while the app was closed: it opens on one's own request. Without one of one's own it opens on "Near you"."""
    quiet_start(); helped(); opened(); says('Priya Sharma accepted'); find('Track request'); shot('own_request_first')
    delete('requests/mine'); update(f'donors/{OTHER}', {'active_request_id': None}); closed(); opened(); says('No requests near you right now'); shot('near_you_first')

@check
def back_online_by_itself():
    """The internet goes and comes while a list is open: the new request appears without touching anything."""
    quiet_start(); opened(); tap('Near you'); says('No requests near you right now')  # it opens on "Yours" when the phone remembers a match
    with no_internet(): ask('later', location_label='Later hospital'); time.sleep(5)
    t = time.time(); says('Later hospital', 60); print(f'    there {time.time() - t:.0f}s after the internet came back')

def weak_send():
    """Sent within ten seconds, or told that it wasn't: then once more, as a person would."""
    for n in range(1, 6):
        tap('Alert nearby donors'); r = until(lambda: mine() or [t for t in screen() if 'onnection' in t], 20, 'the request, or the reason'); time.sleep(3)
        if mine(): return print(f'    sent at press {n}')
        print('    ', r[0]); time.sleep(3)
    raise AssertionError('five times "no connection"')

@check
def weak_signal():
    """A very weak signal: something moves or is said while it loads, and it does load."""
    quiet_start(); wipe('community_stories'); story('slow'); opened()
    for what, value in (('speed', 'gsm'), ('delay', '1500:3000')): adb('emu', 'network', what, value)
    try: t = time.time(); tap('Community'); shot('weak_first'); s = screen(); never('No stories yet', where=s); says('Story slow', 60); print(f'    loaded after {time.time() - t:.0f}s'); tap('Request'); show('ask'); says('Who needs blood?'); weak_send(); time.sleep(6); assert len(mine()) == 1, mine(); shot('weak_sent')
    finally:
        for what, value in (('speed', 'full'), ('delay', 'none')): adb('emu', 'network', what, value)

# ---------------------------------------------------------------- community and testimonials (10, 11)

@check
def other_peoples_stories():
    """Others' stories: only @username, or "A donor"; hidden ones not at all; report and hide work, and hiding lasts after a restart."""
    quiet_start(); wipe('community_stories', 'reports'); story('first', created_at=now(-60)); story('older', uid=THIRD, author_username=None, body='Without a username'); story('hidden', is_hidden=True)
    opened(); tap('Community'); s = says('Story first', 10); assert any('@lab_other' in t for t in s) and not any('Priya' in t or 'Story hidden' in t for t in s), list(s); shot('stories'); reach('Without a username'); s = says('A donor'); never('Meena', where=s); shot('story_no_username')
    swipe(up=False); swipe(up=False); icon('More', card=0); s = says('Report post'); never('Edit story', 'Delete story', where=s); assert any('Hide posts from @lab_other' in t for t in s), list(s); shot('story_menu'); tap('Report post'); says('Why are you reporting this post?'); tap('Spam or advertising'); says('our team will review', 8); assert ls('reports'), 'no report'
    time.sleep(4); icon('More', card=0); tap('Hide posts from @lab_other'); says('You won’t see posts from this person.'); never('Story first'); closed(); opened(); tap('Community'); says('Without a username', 10); never('Story first'); shot('story_hidden'); press('Show the posts you hid'); time.sleep(1); swipe(up=False); says('Story first', 8)

@check
def story_by_hand():
    """Write, change and delete a story by hand. Deleting without internet says so, and the story stays."""
    quiet_start(); wipe('community_stories'); opened(); tap('Community'); press('Share your donation story'); says('Share an experience'); shot('story_form'); write('I gave blood for the first time'); press('Gratitude'); shot('story_filled'); press('Share experience'); says('Shared with the community.', 10); (sid, d), = ls('community_stories').items()
    assert (d['author_username'], d['topic'], d['body']) == (ME, 'Gratitude', 'I gave blood for the first time') and 'Arun' not in str(d), d; says('@lab_me'); shot('story_posted'); reach('I gave blood')
    icon('Story options', card=0); tap('Edit story'); says('Your story'); write('It was easy', clear=True); press('Save changes'); says('Story updated.', 10); says('edited'); says('It was easy'); shot('story_edited'); assert get(f'community_stories/{sid}')['body'] == 'It was easy'
    time.sleep(4)
    with no_internet(): icon('Story options', card=0); tap('Delete story'); says('Delete this story?'); tap('Delete'); says('No connection', 18); says('It was easy'); shot('story_delete_offline')
    time.sleep(10); assert ls('community_stories'), 'deleted later by itself'; says('It was easy')
    icon('Story options', card=0); tap('Delete story'); says('Delete this story?'); shot('story_delete_asks'); tap('Delete'); until(lambda: not ls('community_stories'), 8, 'the story to go'); t = time.time(); says('No stories yet', 30); print(f'    gone from the list {time.time() - t:.0f}s later')  # the lists take a moment to follow again after the minute without internet

def testimonial_sheet(): tap('Community'); press('Testimonials'); tap('Add a testimonial', 10); return says('Your testimonial')

@check
def testimonial_by_hand():
    """One short sentence is enough, with consent; blanks are not; without internet the text stays and sending again works, once."""
    quiet_start(); wipe('testimonials', 'testimonial_submissions'); opened(); testimonial_sheet(); s = never('10 words', 'inimum'); shot('testimonial_form'); send = lambda: can_press('Send for review')
    consent = lambda: press('I agree to Rakta Bandhan'); reach('Send for review'); assert not send(), 'an empty one can be sent'; consent(); reach('Send for review'); assert not send(), 'an empty one with consent can be sent'
    write('   '); reach('Send for review'); assert not send(), 'blanks can be sent'; write('Rakta Bandhan helped me find a donor.', clear=True); reach('Send for review'); assert send(), 'a short sentence with consent is refused'
    consent(); reach('Send for review'); assert not send(), 'it can be sent without consent'; consent(); reach('Send for review'); shot('testimonial_filled')
    with no_internet(): tap('Send for review'); time.sleep(0.5); shot('testimonial_sending'); s = says('Could not send it', 40); shot('testimonial_offline')
    time.sleep(8); assert not ls('testimonial_submissions'), 'it went out by itself'; says('Rakta Bandhan helped me'); reach('Send for review'); x, y = find('Send for review'); sh(f'input tap {x} {y}; input tap {x} {y}'); says('Thank you!', 12); time.sleep(2)
    (_, d), = ls('testimonial_submissions').items(); assert d['consent_to_publish'] is True and d['username'] == ME and d['quote'] == 'Rakta Bandhan helped me find a donor.', d

@check
def testimonial_600_letters():
    """600 letters fit, the 601st doesn't go in; and on a small phone with the keyboard open the button can still be reached."""
    quiet_start(); wipe('testimonial_submissions'); sh('wm size 1080x1920; wm density 540'); time.sleep(3)
    try:
        opened(); testimonial_sheet(); touch(place()); until(keyboard, 8, 'the keyboard')
        for part in ['a' * 50] * 6 + ['b' * 50] * 5 + ['b' * 49, 'cd']: sh('input text ' + part)
        time.sleep(1); shot('testimonial_keyboard'); w, h = size()
        def up(label):
            """With the keyboard open: a finger on the sheet's edge, beside the text box, for inside it only the text would move."""
            for _ in range(10):
                hit = seen(screen(), label)
                if hit and hit[1] < h * .48: return hit  # the keyboard covers the lower half
                finger(int(w * .96), int(h * .46), int(h * .3), 700); time.sleep(1)
            raise AssertionError(f'"{label}" can\'t be reached with the keyboard open')
        x, y = up('I agree to Rakta Bandhan'); finger(x, y, ms=80); x, y = up('Send for review'); assert keyboard(), 'the keyboard is gone'; shot('testimonial_small_phone'); finger(x, y, ms=80); says('Thank you!', 12)
        (_, d), = ls('testimonial_submissions').items(); assert d['quote'] == 'a' * 300 + 'b' * 299 + 'c', f'{len(d["quote"])} letters: …{d["quote"][-5:]}'
    finally: sh('wm size reset; wm density reset'); time.sleep(3)

@check
def published_testimonials():
    """In quotation marks with @username; without one "Rakta Bandhan community"; never the real name."""
    quiet_start(); wipe('testimonials'); put('testimonials/a', {'quote': 'They came within an hour', 'username': 'lab_other', 'name': 'Priya Sharma', 'created_at': now(-86400 * 40)}); put('testimonials/b', {'quote': 'Thank you all', 'name': 'Meena Iyer', 'created_at': now(-60)})
    opened(); tap('Community'); press('Testimonials'); says('They came within an hour', 10); says('— @lab_other'); s = says('— Rakta Bandhan community'); never('Priya', 'Meena', 'null', where=s); shot('testimonials')

# ---------------------------------------------------------------- history and certificates (12, 13)

@check
def history_and_certificate():
    """Three donations, newest first; the certificate of the newest is the 3rd; Save puts it in the gallery, Share opens the phone's own sheet."""
    quiet_start(); donation(1, 400); opened(); tap('My Page'); time.sleep(1); reach('Your impact'); s = says('Confirmed donations recorded'); shot('impact_one'); press('Donation history &amp; certificates'); s = says('Hospital 1'); assert any(t == 'donation' or '1 donation' in t.replace('&#10;', ' ') for t in s) and not any('donations' in t for t in s if len(t) < 14), list(s); shot('history_one')
    donation(2, 250); donation(3, 100); closed(); opened(); open_my_page('Donation history &amp; certificates'); says('Hospital 3'); s = screen(); shot('history_three'); y = [next(p[1] for t, p in s.items() if f'at Hospital {i}' in t) for i in (3, 2, 1)]; assert y == sorted(y), y
    tap('View certificate, donation at Hospital 3'); says('Arun Kumar'); s = says('3rd donation'); assert any('Thank you for donating' in t for t in s), list(s); shot('certificate'); tap('Save'); says('Certificate saved to your photos.', 15); g = sh('content query --uri content://media/external/images/media --projection _display_name:_size'); assert 'rakta-bandhan-certificate-3' in g, g[-300:]
    time.sleep(4); tap('Share'); until(lambda: PKG not in top() or any('hooser' in w for w in top().split('/')), 12, 'the sharing sheet'); time.sleep(2); shot('certificate_share'); print('    sharing:', top()); key('BACK'); time.sleep(1.5); says('Thank you for donating', 8)

@check
def long_names_on_certificate():
    """A very long name and hospital, on a small phone: nothing runs out of the certificate."""
    quiet_start(); donation(1, 100, hospital='Rajiv Gandhi Government General Hospital and Madras Medical College Blood Bank, Park Town, Chennai'); update(f'donors/{ME}', {'name': 'Venkatanarasimharajuvaripeta Subramaniya Krishnamoorthy Iyer'}); sh('wm size 1080x1920; wm density 540'); time.sleep(3)
    try: opened(); open_my_page('Donation history &amp; certificates'); shot('long_history'); tap('View certificate, donation at', 10); says('Venkatanarasimharajuvaripeta'); find('Save'); find('Share'); shot('long_certificate')
    finally: sh('wm size reset; wm density reset'); time.sleep(3)

# ---------------------------------------------------------------- my page, settings, privacy (2, 3, 14, 19)

@check
def settings_page():
    """What others see and don't, in that order; the switch for urgent alerts; the phone's own settings; the legal pages."""
    opened(); open_my_page('Settings, your data &amp; account'); says('Settings &amp; privacy'); shot('settings'); switch('Ring me for urgent requests'); says('Turn on alerts'); shot('urgent_sheet'); tap('Turn on alerts'); until(lambda: get(f'donors/{ME}').get('urgent_alerts') is True, 8, 'the switch to be saved'); time.sleep(4)
    switch('Ring me for urgent requests'); until(lambda: get(f'donors/{ME}').get('urgent_alerts') is False, 8, 'the switch to be off again'); press('Request alerts'); shot('request_alerts'); tap('Urgent and critical only'); until(lambda: get(f'donors/{ME}').get('request_alerts') == 'urgent', 8, 'the choice to be saved'); time.sleep(1)
    press('Phone notifications'); until(lambda: 'settings' in top().lower(), 10, 'the phone’s settings'); shot('phone_settings'); key('BACK'); time.sleep(2); a = reach('What others can see'); shot('others_can'); reach('Chats and calls'); s = screen(); reach('What others cannot see'); reach('Your ID proof'); s = screen(); shot('others_cannot')
    hidden = ' '.join(s).split('What others cannot see')[-1]; assert all(w in hidden for w in ('Your phone number', 'Your exact location', 'Your profile photo', 'Your ID proof')), list(s)
    for row, word in (('Privacy policy', '@username'), ('Terms of use', None), ('Community guidelines', None)): press(row); time.sleep(2); s = screen(); shot('legal_' + row.split()[0]); assert len(' '.join(s)) > 400, list(s); print(f'    {row}: {len(" ".join(s))} letters on the first page'); key('BACK'); time.sleep(1)

@check
def my_data():
    """Everything about me as text, to copy. Without internet it says so instead of giving half of it."""
    donation(1, 200); opened(); open_my_page('Settings, your data &amp; account'); press('Download my data'); says('Copy all', 15); shot('my_data'); tap('Copy all'); says('Copied to clipboard.'); time.sleep(9); reach('Download my data')
    with no_internet(): t = time.time(); tap('Download my data'); s = says('ould not prepare your data', 40); print(f'    told after {time.time() - t:.0f}s'); never('Copy all', where=s); shot('my_data_offline')
    time.sleep(6); press('Download my data'); says('Copy all', 20)

@check
def nothing_private_on_screen():
    """Another person's phone number, exact place or full name shows up nowhere; my own number only as its last digits."""
    seen = {}
    def read(where): time.sleep(1.5); s = screen(); shot('private_' + where.replace(' ', '_')); seen[where] = ' | '.join(s)
    clear_chat(); free(THIRD); ask('near', requester=OTHER); match(); wipe('community_stories'); story('good'); opened(); read('requests'); show('detail', 'near'); read('detail'); show('match'); read('match'); show('chat'); read('chat'); key('BACK'); time.sleep(1); icon('Messages'); read('messages'); key('BACK'); time.sleep(1); icon('Notifications'); read('notifications'); key('BACK'); time.sleep(1)
    tap('Find'); time.sleep(5); read('find'); tap('O+&#10;Meena', 25); read('donor'); tap('View profile'); says('Donor profile'); read('donor profile'); key('BACK'); time.sleep(1); tap('Community'); read('community'); tap('My Page'); read('my page'); press('Personal information'); read('personal information')
    for where, text in seen.items():
        assert '98765' not in text.replace(' ', ''), f'a phone number on {where}: {text[:300]}'; assert not re.search(r'\b(13|80)\.\d{3,}', text), f'coordinates on {where}: {text[:300]}'
    assert 'Iyer' not in seen['find'] + seen['donor'] + seen['donor profile'] and 'Meena' in seen['donor profile'], seen['donor profile'][:300]; assert '0.0' not in seen['donor profile'], seen['donor profile'][:300]; print('    a donor as others see them:', seen['donor profile'][:300].replace('&#10;', ' ')); assert '210' in seen['personal information'], seen['personal information'][:300]

@check
def edit_details():
    """An impossible number is refused; a new name and number are saved at once, and others see the new first name only."""
    opened(); open_my_page('Personal information'); press('Edit name'); says('Edit your details'); write('Arun Prakash', clear=True); write('1234567890', box=1); shot('edit_details'); press('Save changes'); says('Enter a valid 10-digit mobile number'); shot('bad_number'); assert get(f'donors/{ME}')['name'] == 'Arun Kumar'
    write('9123456780', box=1, clear=True); press('Save changes'); says('Profile updated.', 10); d, p = get(f'donors/{ME}'), get(f'donors_public/{ME}'); assert (d['name'], d['phone'], p['name']) == ('Arun Prakash', '9123456780', 'Arun') and 'phone' not in p, (d, p); shot('details_saved')

@check
def available_switch():
    """Off and on: saved for me and for those who search; while helping someone and during the rest period it says why others can't find me."""
    both = lambda want: (get(f'donors/{ME}')['is_available'], get(f'donors_public/{ME}')['is_available']) == (want, want)
    opened(); tap('My Page'); says('others can’t find you while you’re helping someone', 8); shot('on_while_helping'); update(f'donors/{ME}', {'active_request_id': None}); says('people nearby who need blood can find you', 8)
    switch('Available to donate'); until(lambda: both(False), 8, 'the switch to be saved'); says('hidden from the donor map'); shot('not_available'); switch('Available to donate'); until(lambda: both(True), 8, 'the switch to be on again'); says('people nearby who need blood can find you'); shot('available')
    for c in ('donors', 'donors_public'): update(f'{c}/{ME}', {'is_available': False})
    update(f'donors/{ME}', {'reactivation_scheduled_at': now(60 * 86400), 'active_request_id': None}); says('Paused during your recovery', 8); shot('resting_my_page'); n = next(n for n in nodes() if n['checkable'] == 'true'); assert n['enabled'] == 'false', n; touch(n); time.sleep(2); assert both(False)

@check
def username_rules():
    """Too short, wrong letters or taken: refused with the reason. Changed ten days ago: not yet, with the date."""
    delete('usernames/arun_gives'); opened(); open_my_page('@lab_me'); says('Your username'); shot('username')
    for bad, why in (('ab', 'Use 3–20'), ('9lives', 'Use 3–20'), ('Lab_Me', 'Use 3–20'), ('lab_other', 'Already taken')): write(bad, clear=True); says(why, 8); shot('username_' + bad)
    write('arun_gives', clear=True); says('Available', 8); tap('Save username'); until(lambda: get(f'donors/{ME}')['username'] == 'arun_gives' and get(f'donors_public/{ME}')['username'] == 'arun_gives', 10, 'the new name'); assert get('usernames/arun_gives')['uid'] == ME and not get(f'usernames/{ME}'), 'the old name is still held'
    time.sleep(2); closed(); opened(); open_my_page('@arun_gives'); says('You can change it again on'); assert not can_press('Save username'); shot('username_wait'); delete('usernames/arun_gives')

@check
def id_photo():
    """No photo server here: choosing a picture ends in a clear message and the profile stays as it was. The camera can be left again."""
    from PIL import Image
    os.makedirs(SHOTS, exist_ok=True); path = f'{SHOTS}/id_card.png'; Image.new('RGB', (800, 500), (200, 220, 240)).save(path); adb('push', path, '/sdcard/Pictures/id_card.png'); 
    for _ in range(8):  # until the gallery knows it: a phone that has just started takes a while
        sh('am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d file:///storage/emulated/0/Pictures/id_card.png; content call --uri content://media --method scan_volume --arg external_primary'); time.sleep(3)
        if 'id_card' in sh('content query --uri content://media/external/images/media --projection _display_name'): break
    else: print('    the picture is not in the gallery')
    if sdk() < 30:  # Android 10 remembers "no pictures here" until one is added or removed the way a camera does it
        adb('push', path, '/sdcard/Download/id_card.png'); at = '--uri content://media/external/images/media'
        sh(f'content insert {at} --bind _display_name:s:wake.png --bind mime_type:s:image/png; content delete {at} --where "_display_name=\'wake.png\'"'); time.sleep(2)
    before = get(f'donors/{ME}'); opened(); open_my_page('Personal information'); press('Upload'); shot('id_choice'); tap('Take a photo'); until(lambda: PKG not in top(), 12, 'the camera'); time.sleep(2); shot('id_camera'); print('    camera:', top())
    for _ in range(6):
        s = screen()
        if PKG in top() and 'Personal information' in ' '.join(s): shot('camera_left'); assert not message_bar('camera_left'), 'a message after leaving the camera'; break
        if 'Deny' in s: tap('Deny')  # the camera's own question about the place, on Android 10
        else: key('BACK')
        time.sleep(1.5)
    if PKG not in top(): opened(); open_my_page('Personal information')  # the camera of the simulated Android 10 crashes and takes the page under it along
    says('Personal information'); s = screen()
    if not any(t.startswith('Choose from gallery') for t in s): press('Upload')
    for again in range(3):
        tap('Choose from gallery'); until(lambda: PKG not in top(), 12, 'the gallery'); time.sleep(3); shot('id_gallery'); w, h = size(); all_ = nodes()
        pic = next((n for n in all_ if n['name'].startswith('Photo taken')), None) or next((n for n in all_ if n['clickable'] == 'true' and n['y'] > h * .3 and n['x'] < w * .4 and not n['name']), None)
        if not pic and 'Show roots' in screen():  # by hand then: the menu, Downloads, the file
            tap('Show roots'); time.sleep(1); shot('id_roots')
            if 'Downloads' in screen(): tap('Downloads'); time.sleep(2); shot('id_downloads'); pic = next((n for n in nodes() if n['name'].startswith('id_card')), None)
        if pic or again == 2: break
        print('    the gallery opened empty: once more'); key('BACK'); time.sleep(1.5); press('Upload')
    assert pic, [n['name'] for n in nodes()]; touch(pic); time.sleep(1)
    if PKG not in top(): (tap('Add') if any(t.startswith('Add') for t in screen()) else tap('Done'))
    for _ in range(12):  # the message stays 4 seconds: pictures first, they are quicker than Android's list
        shot('id_refused')
        if in_picture('Could not upload ID proof', 'id_refused'): break
    else: says('Could not upload ID proof', 40)
    after = get(f'donors/{ME}'); assert after['name'] == before['name'] and not after.get('has_id_proof') and get(f'donors_public/{ME}'), after

@check
def location_switched_off():
    """The phone's location is off: Find still opens, says where it looks and offers to search."""
    quiet_start(); free(THIRD); google['answer'] = False; sh('settings put secure location_mode 0; cmd location set-location-enabled false')
    try:
        opened(); tap('Find'); time.sleep(12); s = screen(); shot('location_off'); no = next((t for t in s if t.lower() == 'no thanks'), None)
        if no: tap(no); time.sleep(8); s = screen(); shot('location_off_refused')
        print('    find:', ' | '.join(s)[:300].replace('&#10;', ' ')); assert any('earch' in t or 'in your area' in t for t in s), list(s); never('near you', where=[t for t in s if 'donor' in t.lower()])
    finally: google['answer'] = True; sh('settings put secure location_mode 3; cmd location set-location-enabled true')

# ---------------------------------------------------------------- leaving, coming back, restarting (1, 3, 18)

@check
def log_out_by_hand():
    """Logging out asks first; Back never leads into the app again."""
    opened(); open_my_page('Log out'); says('Log out?'); shot('log_out_asks'); tap('Cancel'); time.sleep(1); reach('Log out'); press('Log out'); says('Log out?'); tap('Log out'); find('Send me a code', 20); shot('logged_out'); key('BACK'); time.sleep(2); assert PKG not in top() or 'Send me a code' in screen(), list(screen())

@check
def suspended_at_the_start():
    """Suspended while the app was closed: the sign-in page, with the reason."""
    opened(); closed(); update(f'donors/{ME}', {'is_banned': True}); sh(f'am start -n {PKG}/.MainActivity'); says('This account has been suspended', 40); find('Send me a code', 10); shot('suspended')

@check
def deleted_on_the_other_phone():
    """The account is deleted on another phone: this one leaves and says why."""
    with browser(f'?as={ME}&name={SECOND}'):
        opened(); opened(SECOND); put(f'lab/{SECOND}', {'n': int(time.time()) + 5, 'do': 'delete'}); s = says('This account was deleted', 40); shot('deleted_elsewhere'); find('Send me a code', 10)

@check
def profile_goes_first():
    """The same, caught halfway: the profile is gone and the sign-in not yet. The sign-in page with the reason, not the questions for a newcomer."""
    opened(); delete(f'donors/{ME}'); s = says('This account was deleted', 20); never('Your data, handled carefully', where=s); shot('deleted_halfway'); find('Send me a code', 10)

@check
def delete_by_hand():
    """Delete my account, with one request open and one accepted: it asks, then everything of mine is gone, and the other request looks for a donor again."""
    raised('mine_open'); wipe('community_stories'); story('my_own', uid=ME); opened(); open_my_page('Settings, your data &amp; account'); press('Delete my account'); says('Delete your account permanently?'); shot('delete_asks'); tap('Keep my account'); time.sleep(1.5); assert get(f'donors/{ME}'), 'deleted without a yes'
    press('Delete my account'); time.sleep(1); tap('Delete my account'); find('Send me a code', 60); shot('deleted'); assert not get(f'donors/{ME}') and not get(f'donors_public/{ME}') and not get(f'usernames/{ME}') and not get('community_stories/my_own'), 'something of theirs is left'
    assert get('requests/mine_open')['status'] == 'cancelled', get('requests/mine_open'); until(lambda: get(f'requests/{REQ}')['status'] == 'open', 15, 'the accepted request to be open again'); assert not get(f'requests/{REQ}').get('matched_donor_id')

@check
def delete_without_internet():
    """Delete my account without internet: it says so within seconds, and nothing happens by itself once the phone is online again."""
    quiet_start(); opened(); open_my_page('Settings, your data &amp; account')
    with no_internet(): press('Delete my account'); time.sleep(1); tap('Delete my account'); says('Could not finish deleting your account', 15); shot('delete_offline')
    time.sleep(12); assert get(f'donors/{ME}') and get(f'usernames/{ME}'), 'deleted by itself after all'; find('Delete my account')

@contextlib.contextmanager
def dead_line():
    """The bars show a signal, but nothing gets through: a lift, or a hospital's Wi-Fi before its sign-in page."""
    sh('iptables -I OUTPUT -d 10.0.2.2 -j DROP')
    try: yield
    finally: sh('iptables -D OUTPUT -d 10.0.2.2 -j DROP')

@check
def delete_on_a_dead_line():
    """Delete my account while nothing gets through: said within seconds, and nothing happens by itself later. Then once more, and it works."""
    quiet_start(); opened(); open_my_page('Settings, your data &amp; account')
    with dead_line(): press('Delete my account'); time.sleep(1); tap('Delete my account'); says('Could not finish deleting your account', 16); shot('delete_dead_line')
    time.sleep(15); assert get(f'donors/{ME}') and get(f'donors_public/{ME}') and get(f'usernames/{ME}'), 'deleted by itself after all'
    press('Delete my account'); time.sleep(1); tap('Delete my account'); find('Send me a code', 60); shot('delete_second_try'); assert not get(f'donors/{ME}') and not get(f'usernames/{ME}')

@check
def delete_cut_halfway():
    """The line dies a moment after the yes, three different moments: over within half a minute, one way or the other, and never an app that stays open without an account."""
    # The circle on the button is over, or they are signed out. The words about it stay for 4 seconds only (delete_on_a_dead_line reads them).
    def over(): return [n['name'] for n in nodes() if n['name'].startswith(('Delete my account', 'Send me a code')) and n['clickable'] == 'true']
    for wait in (.2, .8, 1.6):
        closed(); seed(); quiet_start(); ask('mine_open', requester=ME); opened(); open_my_page('Settings, your data &amp; account'); press('Delete my account'); time.sleep(1); tap('Delete my account'); time.sleep(wait)
        with dead_line(): t = time.time(); time.sleep(3); r = until(over, 40, 'the deletion to end'); took = time.time() - t; shot(f'delete_cut_{wait}')
        time.sleep(12); there = bool(get(f'donors/{ME}')); print(f'    cut after {wait} s: {r[0][:17]!r} after {took:.0f} s, profile {"still there" if there else "gone"}')
        assert there == bool(get(f'usernames/{ME}')) == bool(get(f'donors_public/{ME}')), 'half deleted'
        find('Delete my account' if there else 'Send me a code', 20)

@check
def story_on_a_dead_line():
    """Change and delete a story while nothing gets through: said within seconds, and the story stays as it was."""
    quiet_start(); wipe('community_stories'); story('mine', uid=ME, author_username=ME, body='As it was'); opened(); tap('Community'); says('As it was', 10)
    with dead_line():
        icon('Story options', card=0); tap('Delete story'); says('Delete this story?'); tap('Delete'); says('No connection', 18); shot('story_delete_dead'); time.sleep(5)
        icon('Story options', card=0); tap('Edit story'); says('Your story'); write('Something else', clear=True); press('Save changes'); says('No connection', 18); shot('story_edit_dead')
    time.sleep(12); assert get('community_stories/mine')['body'] == 'As it was', 'changed by itself later'

@check
def deleted_and_back():
    """Delete my account, and Back while it works: the sign-in page comes all the same, not an app without an account."""
    quiet_start(); opened(); open_my_page('Settings, your data &amp; account'); press('Delete my account'); time.sleep(1); tap('Delete my account'); time.sleep(.5); sh('input keyevent 4')
    find('Send me a code', 60); shot('deleted_and_back'); assert not get(f'donors/{ME}')

@check
def alerts_are_not_messages():
    """An alert that arrives with the app open looks like an alert: "View", never "Reply", which is for people. A message to everyone can be read whole, from there and from the phone's list."""
    quiet_start(); opened()
    TEXT = 'Rotary hall, 9 am. Bring a friend, drink water before, and eat something light. We end at 2 pm.'
    def seen(kind, title, rid):
        for last in (False, True):  # it stays 4 seconds, one look at a busy phone can take 9
            push(kind, '', rid=rid, **{'gcm.n.e': '1', 'gcm.notification.title': title, 'gcm.notification.body': TEXT, 'title': title, 'body': TEXT, 'gcm.notification.android_channel_id': 'general'})
            try: return says(title, 6)
            except AssertionError:
                if last: raise
    s = seen('request', 'Please confirm the donation', REQ); never('Reply', where=s); assert any('View' in t for t in s), list(s); shot('alert_view'); time.sleep(5)
    s = seen('broadcast', 'Blood camp on Sunday', ''); never('Reply', where=s); shot('alert_news'); time.sleep(5)
    away(); push('broadcast', '', rid='', **{'gcm.n.e': '1', 'gcm.notification.title': 'Camp moved', 'gcm.notification.body': TEXT, 'title': 'Camp moved', 'body': TEXT, 'gcm.notification.android_channel_id': 'general'})
    sh('cmd statusbar expand-notifications'); find('Camp moved', 30); tap('Camp moved'); says('We end at 2 pm', 15); find('Close'); shot('alert_news_read'); tap('Close'); find('My Page', 8)

@check
def chat_without_internet():
    """Report, and block, without internet: it says so, nobody is told "closed" before it is, and neither goes out later by itself."""
    clear_chat(); wipe('reports'); opened(); show('chat'); find('(input)', 10)
    with no_internet():
        icon('More'); tap('Report'); says('Report Priya'); tap('Something else'); says('Sending the report', 8); says('No connection', 15); shot('report_offline'); time.sleep(5)
        icon('More'); tap('Block and close chat'); time.sleep(.7); tap('Block and close'); flashes('No connection', 14); never('You closed this chat'); find('(input)'); shot('block_offline')
    time.sleep(12); r = get(f'requests/{REQ}'); assert not ls('reports') and not ls(f'donors/{ME}/blocked') and r['status'] == 'matched' and not r.get('chat_closed_by'), 'it went out later by itself'; never('You closed this chat')

@check
def ages_move_on():
    """A request card left open: "2 min ago" becomes "3 min ago" without a touch."""
    quiet_start(); ask('aging', location_label='Aging hospital'); opened(); says('Aging hospital', 20)
    def age(): return next((int(m[1]) for t in screen() if (m := re.search(r'(\d+) min ago', t))), 0)
    was = age(); until(lambda: age() > was, 130, 'the age to move on'); shot('age_moved'); print('    from', was, 'to', age(), 'min ago')

@check
def emergency_contact():
    """A relative's number, typed with +91: kept as ten digits on this phone only. Call opens the phone's own dialler with it. Gone for the next person after logging out."""
    quiet_start(); opened(); open_my_page('Emergency contact'); never('backend'); says('Saved on this phone only'); shot('emergency_empty'); write('Meera Sharma'); write('+91 98765 43211', box=2); press('Save contact')
    says('Edit contact', 8); says('Meera Sharma'); says('••••• ••211'); shot('emergency_saved')
    press('Call Meera'); until(lambda: PKG not in top(), 12, 'the dialler'); until(lambda: any('9876543211' in re.sub(r'\D', '', t) for t in screen()), 12, 'the number in the dialler'); shot('emergency_dialler')
    for _ in range(4):
        if PKG in top(): break
        key('BACK'); time.sleep(1.5)
    says('Edit contact', 8); tell(ME, 'logout'); find('Log out?'); tap('Log out'); find('Send me a code', 20); closed(False); opened(); open_my_page('Emergency contact'); never('Meera'); says('No emergency contact yet'); shot('emergency_gone')

@check
def helping_donor_not_in_find():
    """A donor who is helping somebody isn't offered to others: gone from Find while they help, back when it falls through, and away again once they rest."""
    quiet_start(); free(THIRD); opened(); tap('Find'); find('O+&#10;Meena', 25); listed = lambda: get(f'donors_public/{THIRD}')['is_available']
    def gone(): return not any(t.startswith('O+&#10;Meena') for t in screen())
    update(f'donors/{THIRD}', {'active_request_id': 'somebody'}); until(lambda: listed() is False, 20, 'the listing to say busy'); until(gone, 15, 'Meena to leave Find'); shot('find_busy')
    update(f'donors/{THIRD}', {'active_request_id': None}); until(lambda: listed() is True, 20, 'the listing to say free'); find('O+&#10;Meena', 20); shot('find_free')
    update(f'donors/{THIRD}', {'is_available': False}); until(lambda: listed() is False, 20, 'the listing to say resting'); until(gone, 15, 'Meena to leave Find')

@check
def no_camera_app():
    """A phone without a camera: "Take a photo" says so, for the ID and for the profile picture."""
    cams = set(re.findall(r'packageName=([\w.]+)', sh('cmd package query-activities -a android.media.action.IMAGE_CAPTURE'))); print('    cameras:', cams); assert cams
    try:
        for c in cams: sh(f'pm disable-user --user 0 {c}')
        opened(); open_my_page('Personal information'); press('Upload'); tap('Take a photo'); flashes('open the camera'); silent = []
        for i in range(8):  # the plugin kept it to itself one time in ten
            time.sleep(3); press('Upload'); tap('Take a photo')
            for k in range(5): shot(f'no_camera_{k}')
            if not any(message_bar(f'no_camera_{k}') for k in range(5)): silent.append(i)
        assert not silent, f'no message on tries {silent} of 8'
    finally:
        for c in cams: sh(f'pm enable {c}')

@check
def typed_place_is_not_the_pin():
    """A place typed but not chosen: the map doesn't offer the spot it opened on. Chosen from the list, or the map moved by hand, it does."""
    quiet_start()
    for p in ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION'): refused(p)
    try:
        opened(); tap('Need blood yourself?'); says('Who needs blood?'); tap('AB+'); time.sleep(0.6); tap('Normal'); write('Coimbatore'); tap('Alert nearby donors'); says('Choose “Coimbatore” from the list above', 15); shot('typed_only')
        assert not can_press('Use this location'), 'the spot the map opened on can be taken'; x, y = until(lambda: next((p for t, p in screen().items() if 'Coimbatore' in t and t != 'Coimbatore' and 'Choose' not in t), None), 20, 'the places found'); sh(f'input tap {x} {y}')
        time.sleep(3); never('from the list above'); shot('typed_chosen'); tap('Use this location'); says('Who needs blood?', 8); s = says('Coimbatore'); shot('typed_in_form')
    finally:
        for p in ('ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION'): refused(p, False)

@check
def area_changed():
    """Change my area: the neighbourhood others see changes with it on the same page, not only after coming back. Without internet it says what it is doing, and then that it couldn't."""
    quiet_start(); opened(); open_my_page('Personal information'); says('Approx. area: Chennai'); press('Change my area'); says('Where do you usually live or work?', 12); write('Coimbatore')
    x, y = until(lambda: next((p for t, p in screen().items() if 'Coimbatore' in t and t != 'Coimbatore' and 'Choose' not in t), None), 20, 'the places found'); sh(f'input tap {x} {y}'); until(lambda: can_press('Use this area'), 20, 'the button')
    with no_internet(): tap('Use this area'); says('Saving your area', 8); says('No connection', 25); shot('area_offline')
    time.sleep(10); assert get(f'donors/{ME}')['location_label'] == 'Chennai Central', 'saved later by itself'
    press('Change my area'); write('Coimbatore'); x, y = until(lambda: next((p for t, p in screen().items() if 'Coimbatore' in t and t != 'Coimbatore' and 'Choose' not in t), None), 20, 'the places found'); sh(f'input tap {x} {y}'); until(lambda: can_press('Use this area'), 20, 'the button'); tap('Use this area')
    says('Your area is updated', 25); s = says('Approx. area:', 10); never('Approx. area: Chennai', where=s); shot('area_changed'); print('    now:', get(f'donors_public/{ME}')['area'])

@check
def location_note_on_find():
    """Location allowed, but switched off on the phone: nothing about it on the Request tab, and on Find it says what is shown instead. A request still tells how far away it is."""
    quiet_start(); ask('near', location_label='Near hospital'); google['answer'] = False; sh('settings put secure location_mode 0; cmd location set-location-enabled false')
    try:
        opened(); time.sleep(8); s = screen(); no = next((t for t in s if t.lower() == 'no thanks'), None)
        if no: tap(no); time.sleep(3); s = screen()
        never('Couldn’t get your location', where=s); shot('off_requests'); tap('Find'); says('Couldn’t get your location', 20); says('in your area'); shot('off_find')
        show('detail', 'near'); s = says('Near hospital', 10); assert any('away' in t for t in s), list(s); never('—', where=[t for t in s if len(t) < 3]); shot('off_distance')
    finally: google['answer'] = True; sh('settings put secure location_mode 3; cmd location set-location-enabled true')

@check
def find_map_stays():
    """Find: the map moved by hand stays there when a blood group is chosen."""
    quiet_start(); free(THIRD); opened(); tap('Find'); pin = 'M&#10;O+'; find(pin, 25); w, h = size(); sh(f'input swipe {w // 2} {h * 45 // 100} {w // 2 - w // 6} {h * 38 // 100} 600'); time.sleep(3)
    x, y = find(pin, 10); shot('find_moved'); tap('O+'); time.sleep(3); a, b = find(pin, 10); shot('find_filtered'); print(f'    the pin: {x},{y} -> {a},{b}'); assert abs(a - x) < 25 and abs(b - y) < 25, 'the map jumped back'

@check
def donor_list_pulled_up():
    """Find with the list pulled up: the round button is gone from the search box, and a donor's page shows their @username."""
    quiet_start(); free(THIRD); opened(); tap('Find'); says('near you', 20); find('Go to my location', 8); w, h = size(); sh(f'input swipe {w // 2} {int(h * .62)} {w // 2} {int(h * .1)} 500'); time.sleep(1.5); never('Go to my location'); shot('list_up')
    press('Meena'); time.sleep(1); tap('View profile') if 'View profile' in screen() else None; says('@lab_third', 10); shot('donor_username')

@check
def closed_and_opened():
    """Closed by Android and opened again: the main page within seconds, no advertisement, no page in between."""
    opened(); closed(); t = time.time(); sh(f'am start -n {PKG}/.MainActivity'); pages = []
    while time.time() < t + 40:
        s = screen(); pages.append(' | '.join(x for x in s if len(x) > 6)[:80])
        if 'My Page' in s: break
    print(f'    open after {time.time() - t:.0f}s'); assert 'My Page' in s, pages; never('ponsor', 'Skip', where=pages); shot('opened_again')

@check
def half_a_screen():
    """Turned on its side and squeezed to half the screen: it stays upright, nothing written is lost, nothing runs out of the page."""
    opened(); tap('Community'); press('Share your donation story'); says('Share an experience'); write('Half written'); sh('settings put system accelerometer_rotation 0; settings put system user_rotation 1'); time.sleep(3)
    try:
        shot('turned'); assert 'mCurrentRotation=ROTATION_0' in sh('dumpsys window displays') or 'ROTATION_0' in sh('dumpsys window | grep -i mRotation'), 'the page turned'; says('Half written'); sh('settings put system user_rotation 0; wm size 1080x1150'); time.sleep(4); says('Half written', 10); shot('half_form'); reach('Share experience')
        if 'Got it' in screen(): tap('Got it'); time.sleep(1)  # Android explains its black bars
        key('BACK'); tap('Leave'); time.sleep(1)
        for tab in ('Request', 'Find', 'Community', 'My Page'): tap(tab); time.sleep(2); shot('half_' + tab.replace(' ', '_'))
    finally: sh('wm size reset; settings put system user_rotation 0'); time.sleep(3)

if __name__ == '__main__': sys.exit(call_states_test.main(sys.argv[1:]))
