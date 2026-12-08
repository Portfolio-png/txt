"""Tally party list (Sundry Debtors / Creditors) -> Paper import sheet with the
address in the form's six parts (owner, 2026-12-08: "dissect those address
column into such columns so that the import will be plausibly possible").

usage: python3 scripts/tally-addresses-to-import.py <tally.xls> <out.xlsx> <Clients|Vendors>
needs openpyxl (pip install openpyxl). Tally's ".xls" is an .xlsx inside, which
openpyxl reads as it is.

Rules, not a model: the PIN is the last six-digit number (checked against the
state's postal range), phones and e-mails go to their columns, the city and
district come from known place names and the PIN, and the rest splits into the
building line and the street line. Anything unsure is said in "Check".
"""
import re
import sys

import openpyxl
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter

GST_STATE = {
    '01': 'Jammu and Kashmir', '02': 'Himachal Pradesh', '03': 'Punjab', '04': 'Chandigarh',
    '05': 'Uttarakhand', '06': 'Haryana', '07': 'Delhi', '08': 'Rajasthan', '09': 'Uttar Pradesh',
    '10': 'Bihar', '18': 'Assam', '19': 'West Bengal', '20': 'Jharkhand', '21': 'Odisha',
    '22': 'Chhattisgarh', '23': 'Madhya Pradesh', '24': 'Gujarat', '26': 'Dadra and Nagar Haveli and Daman and Diu',
    '27': 'Maharashtra', '29': 'Karnataka', '30': 'Goa', '32': 'Kerala', '33': 'Tamil Nadu',
    '36': 'Telangana', '37': 'Andhra Pradesh',
}
# Delhi is a city as much as a state: it is a place, not stripped as a state.
STATES = sorted(set(GST_STATE.values()) - {'Delhi'} | {'Gujrat', 'Uttrakhand', 'Uttaranchal', 'Maharastra'}, key=len, reverse=True)

# Localities -> (city, district). Longest names first when matching.
PLACES = {
    # Mumbai suburban
    **{p: ('Mumbai', 'Mumbai Suburban') for p in [
        'Goregaon', 'Jogeshwari', 'Andheri', 'Malad', 'Kandivali', 'Kandivli', 'Borivali', 'Dahisar',
        'Santacruz', 'Vile Parle', 'Bandra', 'Kurla', 'Saki Naka', 'Sakinaka', 'Powai', 'Ghatkopar',
        'Vikhroli', 'Bhandup', 'Mulund', 'Chembur', 'Marol', 'Oshiwara', 'Charkop', 'Chandivali',
        'Khar', 'Kanjurmarg', 'Mahakali', 'Amboli', 'Motilal Nagar', 'Aarey', 'Dindoshi', 'Poisar',
    ]},
    # Mumbai city
    **{p: ('Mumbai', 'Mumbai City') for p in [
        'Mahim', 'Dadar', 'Byculla', 'Masjid Bunder', 'Lohar Chawl', 'Nagdevi', 'Kalbadevi',
        'Girgaon', 'Lower Parel', 'Worli', 'Parel', 'Sewri', 'Wadala', 'Matunga', 'Grant Road',
        'Mumbai Central', 'Bhuleshwar', 'Princess Street', 'Abdul Rehman Street', 'Null Bazar',
        'Kamathipura', 'Tardeo', 'Prabhadevi', 'Dharavi', 'Sion', 'Lalbaug', 'Fort',
    ]},
    'Vasai': ('Vasai', 'Palghar'), 'Nalasopara': ('Nalasopara', 'Palghar'),
    'Nallasopara': ('Nalasopara', 'Palghar'), 'Virar': ('Virar', 'Palghar'),
    'Naigaon': ('Naigaon', 'Palghar'), 'Boisar': ('Boisar', 'Palghar'), 'Palghar': ('Palghar', 'Palghar'),
    'Sativali': ('Vasai', 'Palghar'), 'Waliv': ('Vasai', 'Palghar'), 'Valiv': ('Vasai', 'Palghar'),
    'Navghar': ('Vasai', 'Palghar'), 'Gokhivare': ('Vasai', 'Palghar'), 'Bilalpada': ('Nalasopara', 'Palghar'),
    'Chinchpada': ('Vasai', 'Palghar'), 'Wada': ('Wada', 'Palghar'), 'Manor': ('Manor', 'Palghar'),
    'Thane': ('Thane', 'Thane'), 'Bhiwandi': ('Bhiwandi', 'Thane'), 'Kalyan': ('Kalyan', 'Thane'),
    'Ulhasnagar': ('Ulhasnagar', 'Thane'), 'Dombivli': ('Dombivli', 'Thane'), 'Ambernath': ('Ambernath', 'Thane'),
    'Bhayandar': ('Bhayandar', 'Thane'), 'Mira Road': ('Mira Road', 'Thane'), 'Asangaon': ('Asangaon', 'Thane'),
    'Shahapur': ('Shahapur', 'Thane'), 'Navi Mumbai': ('Navi Mumbai', 'Thane'), 'Vashi': ('Navi Mumbai', 'Thane'),
    'Turbhe': ('Navi Mumbai', 'Thane'), 'Rabale': ('Navi Mumbai', 'Thane'), 'Mahape': ('Navi Mumbai', 'Thane'),
    'Taloja': ('Navi Mumbai', 'Raigad'), 'Panvel': ('Panvel', 'Raigad'),
    'Pune': ('Pune', 'Pune'), 'Chakan': ('Chakan', 'Pune'), 'Bhosari': ('Pune', 'Pune'), 'Pimpri': ('Pimpri-Chinchwad', 'Pune'),
    'Chinchwad': ('Pimpri-Chinchwad', 'Pune'), 'Nashik': ('Nashik', 'Nashik'), 'Satpur': ('Nashik', 'Nashik'),
    'Aurangabad': ('Aurangabad', 'Aurangabad'), 'Nagpur': ('Nagpur', 'Nagpur'), 'Kolhapur': ('Kolhapur', 'Kolhapur'),
    'Surat': ('Surat', 'Surat'), 'Kamrej': ('Kamrej', 'Surat'), 'Rajkot': ('Rajkot', 'Rajkot'),
    'Metoda': ('Metoda', 'Rajkot'), 'Shapar': ('Shapar', 'Rajkot'), 'Jamnagar': ('Jamnagar', 'Jamnagar'),
    'Ahmedabad': ('Ahmedabad', 'Ahmedabad'), 'Vadodara': ('Vadodara', 'Vadodara'), 'Baroda': ('Vadodara', 'Vadodara'),
    'Vapi': ('Vapi', 'Valsad'), 'Valsad': ('Valsad', 'Valsad'), 'Umbergaon': ('Umbergaon', 'Valsad'),
    'Silvassa': ('Silvassa', 'Dadra and Nagar Haveli'), 'Daman': ('Daman', 'Daman'),
    'Kolkata': ('Kolkata', 'Kolkata'), 'Howrah': ('Howrah', 'Howrah'), 'Haridwar': ('Haridwar', 'Haridwar'),
    'Rohtak': ('Rohtak', 'Rohtak'), 'Faridabad': ('Faridabad', 'Faridabad'), 'Gurgaon': ('Gurugram', 'Gurugram'),
    'Gurugram': ('Gurugram', 'Gurugram'), 'Noida': ('Noida', 'Gautam Buddh Nagar'), 'Ghaziabad': ('Ghaziabad', 'Ghaziabad'),
    'Delhi': ('Delhi', ''), 'New Delhi': ('New Delhi', ''), 'Bengaluru': ('Bengaluru', 'Bengaluru Urban'),
    'Bangalore': ('Bengaluru', 'Bengaluru Urban'), 'Chennai': ('Chennai', 'Chennai'), 'Hyderabad': ('Hyderabad', 'Hyderabad'),
    'Jaipur': ('Jaipur', 'Jaipur'), 'Ludhiana': ('Ludhiana', 'Ludhiana'), 'Indore': ('Indore', 'Indore'),
    'Mumbai': ('Mumbai', ''), 'Bombay': ('Mumbai', ''), 'Mumbau': ('Mumbai', ''), 'Mumba': ('Mumbai', ''),
    'Masjid': ('Mumbai', 'Mumbai City'), 'Bangur Nagar': ('Mumbai', 'Mumbai Suburban'),
    'Kandiwali': ('Mumbai', 'Mumbai Suburban'), 'Kandovali': ('Mumbai', 'Mumbai Suburban'),
    'Santacurze': ('Mumbai', 'Mumbai Suburban'), 'Vileparle': ('Mumbai', 'Mumbai Suburban'),
    'Versova': ('Mumbai', 'Mumbai Suburban'), 'Akurli': ('Mumbai', 'Mumbai Suburban'),
    'Palgahr': ('Palghar', 'Palghar'), 'Vsai': ('Vasai', 'Palghar'), 'Nalla Sopara': ('Nalasopara', 'Palghar'),
    'Dahanu': ('Dahanu', 'Palghar'), 'Ulhasnagr': ('Ulhasnagar', 'Thane'), 'Bhayander': ('Bhayandar', 'Thane'),
    'Meera Road': ('Mira Road', 'Thane'), 'Banglore': ('Bengaluru', 'Bengaluru Urban'),
    'Navsari': ('Navsari', 'Navsari'), 'Gandhinagar': ('Gandhinagar', 'Gandhinagar'),
    'Gandhidham': ('Gandhidham', 'Kutch'), 'Junagadh': ('Junagadh', 'Junagadh'), 'Bhav Nagar': ('Bhavnagar', 'Bhavnagar'),
    'Bhavnagar': ('Bhavnagar', 'Bhavnagar'), 'Surendranagar': ('Surendranagar', 'Surendranagar'),
    'Udaipur': ('Udaipur', 'Udaipur'), 'Raipur': ('Raipur', 'Raipur'), 'Panipat': ('Panipat', 'Panipat'),
    'Jammu': ('Jammu', 'Jammu'), 'Ambala': ('Ambala', 'Ambala'), 'Baddi': ('Baddi', 'Solan'),
    'Hathras': ('Hathras', 'Hathras'), 'Ballabgarh': ('Faridabad', 'Faridabad'), 'Ballabgargh': ('Faridabad', 'Faridabad'),
    'Sahibabad': ('Ghaziabad', 'Ghaziabad'), 'Solapur': ('Solapur', 'Solapur'), 'Phagwara': ('Phagwara', 'Kapurthala'),
    'Khanna': ('Khanna', 'Ludhiana'), 'Sarigam': ('Sarigam', 'Valsad'), 'Umargam': ('Umbergaon', 'Valsad'),
    'Domjur': ('Domjur', 'Howrah'), 'Sidcul': ('Haridwar', 'Haridwar'),
    'New Delhi': ('New Delhi', ''),
    **{p: ('Delhi', '') for p in [
        'Mangolpuri', 'Mangol Puri', 'Okhla', 'Bawana', 'Narela', 'Shahdara', 'Shahadara', 'Sahadra',
        'Patparganj', 'Mayapuri', 'Rani Bagh', 'Shakur Basti', 'Haiderpur', 'Adarsh Nagar', 'Ashok Vihar',
        'Govind Puri', 'Vishnu Garden', 'Narsingh Garden', 'Narsing Garden', 'Tringar', 'Tri Nagar',
        'Swaroop Nagar', 'Vishwas Nagar', 'Lawrence Road', 'Wazirpur', 'Naraina', 'Kirti Nagar',
    ]},
}
PLACE_KEYS = sorted(PLACES, key=len, reverse=True)


# The first two digits of a PIN, by state (India Post's circles).
PIN_PREFIX = {
    'Delhi': ['11'], 'Haryana': ['12', '13'], 'Punjab': ['14', '15', '16'], 'Chandigarh': ['16'],
    'Himachal Pradesh': ['17'], 'Jammu and Kashmir': ['18', '19'], 'Uttar Pradesh': ['20', '21', '22', '23', '24', '25', '26', '27', '28'],
    'Uttarakhand': ['24', '26'], 'Rajasthan': ['30', '31', '32', '33', '34'], 'Gujarat': ['36', '37', '38', '39'],
    'Dadra & Nagar Haveli and Daman & Diu': ['39'], 'Maharashtra': ['40', '41', '42', '43', '44'], 'Goa': ['40'],
    'Madhya Pradesh': ['45', '46', '47', '48'], 'Chhattisgarh': ['49'], 'Telangana': ['50'], 'Andhra Pradesh': ['51', '52', '53'],
    'Karnataka': ['56', '57', '58', '59'], 'Tamil Nadu': ['60', '61', '62', '63', '64'], 'Kerala': ['67', '68', '69'],
    'West Bengal': ['70', '71', '72', '73', '74'], 'Odisha': ['75', '76', '77'], 'Assam': ['78'],
    'Bihar': ['80', '81', '82', '83', '84', '85'], 'Jharkhand': ['81', '82', '83'],
}


def pin_fits(pin, state):
    for name, prefixes in PIN_PREFIX.items():
        if name.lower().replace('&', 'and') == (state or '').lower().replace('&', 'and'):
            return pin[:2] in prefixes
    return True  # a state we have no range for: trust the PIN


def district_for_pin(pin):
    if not pin:
        return '', ''
    n = int(pin)
    if 400001 <= n <= 400039:
        return 'Mumbai', 'Mumbai City'
    if 400042 <= n <= 400104:
        return 'Mumbai', 'Mumbai Suburban'
    if 400601 <= n <= 400615:
        return 'Thane', 'Thane'
    if 400701 <= n <= 400710:
        return 'Navi Mumbai', 'Thane'
    if 401101 <= n <= 401107:
        return 'Bhayandar', 'Thane'
    if 401201 <= n <= 401209 or 401301 <= n <= 401305 or 401401 <= n <= 401610:
        return '', 'Palghar'
    if 421001 <= n <= 421605:
        return '', 'Thane'
    if 410501 <= n <= 410507 or 411001 <= n <= 412216:
        return '', 'Pune'
    prefixes = {'394': 'Surat', '395': 'Surat', '360': 'Rajkot', '361': 'Jamnagar', '380': 'Ahmedabad',
                '390': 'Vadodara', '391': 'Vadodara', '396': 'Valsad', '700': 'Kolkata', '249': 'Haridwar',
                '124': 'Rohtak', '121': 'Faridabad', '560': 'Bengaluru Urban', '600': 'Chennai'}
    return '', prefixes.get(pin[:3], '')


PREMISE = re.compile(
    r'\b(gala|shop|plot|unit|flat|room|office|floor|flr|bldg|building|wing|estate|est\b|indl|industrial|'
    r'complex|compound|chs|society|house|apartment|apt|tower|plaza|centre|center|chawl|survey|s\.?\s?no|'
    r'gat|no\.|bhavan|premises|niwas|sadan|villa|kila|khasra|block|sheet)', re.I)
PIN_RE = re.compile(r'(?<!\d)([1-9]\d{2})\s?(\d{3})(?!\d)')
MOBILE_RE = re.compile(r'(?<!\d)(?:\+?91[\s-]?)?([6-9]\d{4}\s?\d{5})(?!\d)')
LANDLINE_RE = re.compile(r'(?<!\d)(0\d{2,4}[\s-]\d{6,8})(?!\d)')
EMAIL_RE = re.compile(r'[\w.+-]+@[\w-]+\.[\w.]+')
LABEL_RE = re.compile(r'^\s*(factory|shipping|ship\b|ship to|delivery|dispatch|add\b|works|shilp|gala\b|'
                      r'godown|branch|warehouse|office)', re.I)


def tidy(text):
    text = (text or '').replace('\n', ', ').replace('\r', ' ')
    text = re.sub(r'\s+', ' ', text)
    text = re.sub(r'\s*,\s*', ', ', text)
    text = re.sub(r'(,\s*)+', ', ', text)
    return text.strip(' ,.-')


def strip_seg(s):
    return s.strip(' ,.-:;')


def split_address(raw, state_col, country, gst):
    notes = []
    text = tidy(raw)
    phones, emails = [], []
    for m in EMAIL_RE.findall(text):
        emails.append(m)
    text = EMAIL_RE.sub('', text)
    for rx in (MOBILE_RE, LANDLINE_RE):
        for m in rx.finditer(text):
            phones.append(re.sub(r'\s', '', m.group(1) if rx is MOBILE_RE else m.group(1)))
        text = rx.sub('', text)
    text = re.sub(r'\b(off|mob(?:ile)?|tel|ph(?:one)?|cell|e-?\s*mail|pin)\.?\s*(?:no\.?)?\s*[-:.]*\s*(?=,|$)',
                  '', text, flags=re.I)
    # "(UP)", "(Guj)", "(UT)", "(C.G.)" — a state's short form.
    text = re.sub(r'\(\s*[A-Za-z.]{2,5}\s*\)\s*(?=,|$)', '', text)

    pin = ''
    matches = list(PIN_RE.finditer(text))
    if matches:
        m = matches[-1]
        pin = m.group(1) + m.group(2)
        text = (text[:m.start()].rstrip(' -–,.:') + ' ' + text[m.end():]).strip()
        if pin[0] == '0':
            pin = ''
        # "Pin-401 602": the label is left once the number has gone.
        text = re.sub(r'\bpin\s*(?:code)?\s*[-:.]*\s*(?=,|$)', '', text, flags=re.I)

    state = state_col
    if not state and gst and gst[:2] in GST_STATE:
        state = GST_STATE[gst[:2]]
    foreign = bool(country and country.lower() != 'india')
    if foreign:
        notes.append(f'outside India ({country}) — fill the address by hand')
        state = ''
        text = re.sub(r'(?<![A-Za-z])' + re.escape(country) + r'(?![A-Za-z])', '', text, flags=re.I)

    if pin and state and not pin_fits(pin, state):
        notes.append(f'PIN {pin} does not belong to {state}; left out')
        pin = ''

    district = ''
    m = re.search(r'\bdist(?:rict)?\.?\s*[-:.]?\s*([A-Za-z ]+?)\s*(?:\([A-Za-z.]{2,5}\))?\s*(?=,|$|-)', text, re.I)
    if m:
        district = m.group(1).strip().title()
        text = (text[:m.start()] + text[m.end():])
    if re.search(r'mumbai suburban', text, re.I):
        district = 'Mumbai Suburban'
        text = re.sub(r'mumbai suburban', '', text, flags=re.I)

    segs = [strip_seg(s) for s in re.split(r',', text)]
    # A lone letter is what an "E Mail-…" label leaves.
    segs = [s for s in segs if len(s) > 1]
    # Drop the state (and India) where it ends the address — only there, so
    # "Daman Industrial Estate" keeps its Daman.
    for _ in range(2):
        if not segs:
            break
        last = segs[-1]
        for st in [*STATES, 'India']:
            last = strip_seg(re.sub(r'(?<![A-Za-z])' + re.escape(st) + r'\s*$', '', last, flags=re.I))
        if last:
            segs[-1] = last
            break
        segs.pop()
    # A bare number ("21/170", "2", "D-44/A") belongs with what follows it.
    merged = []
    i = 0
    while i < len(segs):
        seg = segs[i]
        floor_only = re.fullmatch(
            r'(\d+\s*(st|nd|rd|th)?|ground|gr\.?|first|second|third|top)\s*(floor|flr)\.?', seg, re.I)
        if i + 1 < len(segs) and (floor_only or (len(seg) <= 10 and re.search(r'\d', seg)
                                                and len(re.findall(r'[A-Za-z]', seg)) <= 2)):
            merged.append(seg + ', ' + segs[i + 1])
            i += 2
        else:
            merged.append(seg)
            i += 1
    segs = merged

    city = ''
    city_from_pin, district_from_pin = district_for_pin(pin)

    def places_in(seg):
        return [k for k in PLACE_KEYS
                if re.search(r'(?<![A-Za-z])' + re.escape(k) + r'(?![A-Za-z])', seg, re.I)]

    DISTRICT_ONLY = {'palghar', 'mumbai', 'bombay'}
    chosen = None
    # 1. A known place in the last segment (nearest the PIN).
    tail = list(range(len(segs) - 1, max(-1, len(segs) - 4), -1))
    if segs:
        found = places_in(segs[-1])
        specific = [k for k in found if k.lower() not in DISTRICT_ONLY]
        if specific:
            chosen = specific[0]
        elif found:
            # "…, Vasai East, Palghar": the district names the area; a town
            # just before it is the city.
            for i in tail[1:]:
                sp = [k for k in places_in(segs[i]) if k.lower() not in DISTRICT_ONLY]
                if sp:
                    chosen = sp[0]
                    break
            chosen = chosen or found[0]
    # 2. An earlier segment that is just a place ("…, Mumbai, Shinya Mahadev
    #    Mandir" — the landmark is not the city).
    def bare(seg):
        return re.sub(r'\s*(\((?:e|w)\)|\b(east|west)\b)\s*$', '', seg, flags=re.I).strip(' .-').lower()
    if not chosen:
        for i in tail[1:]:
            if bare(segs[i]) in {k.lower() for k in PLACE_KEYS}:
                chosen = next(k for k in PLACE_KEYS if k.lower() == bare(segs[i]))
                break
    # 3. The last segment itself, when it reads like a town name.
    plain = ''
    if not chosen and segs:
        last = segs[-1]
        if (not re.search(r'\d', last) and len(last.split()) <= 3 and not PREMISE.search(last)
                and not re.match(r'(near|nr|opp|behind|beside|next|off|at|post|po|tal|taluka|tehsil|teshil|tahsil|dist|village)\b', last, re.I)):
            plain = last
    # 3. A known place a little further up.
    if not chosen and not plain:
        for i in tail[1:]:
            sp = places_in(segs[i])
            if sp:
                chosen = sp[0]
                break
    if foreign:
        chosen, plain = None, ''
    if chosen:
        city, d = PLACES[chosen]
        if not district:
            district = d
        if city == 'Mumbai' and not d:
            for seg in segs:
                for k2 in places_in(seg):
                    if PLACES[k2][0] == 'Mumbai' and PLACES[k2][1]:
                        district = district or PLACES[k2][1]
    elif plain and not city_from_pin:
        city = re.sub(r'\s*\((?:e|w)\)|\s+(east|west)$', '', plain, flags=re.I).strip().title()
        notes.append('city taken from the end of the address')
    if not city:
        city = city_from_pin
    if not district:
        district = district_from_pin
    # Mumbai's district from the PIN beats a guess from the words.
    if district_from_pin in ('Mumbai City', 'Mumbai Suburban'):
        district = district_from_pin

    # The city written at the end of a segment ("Jogeshwari West Mumbai",
    # "Sector-53 Gurgaon", a lone "Khanna") is the City field, not the street.
    aliases = {k for k, v in PLACES.items() if v[0] == city and k.lower() == v[0].lower()} | {city}
    aliases |= {k for k, v in PLACES.items() if v[0] == city and k in ('Bombay', 'Gurgaon', 'Baroda', 'Bangalore')}
    if plain and city and city.lower() in plain.lower():
        aliases.add(plain)
    for i in range(len(segs) - 1, -1, -1):
        seg = segs[i]
        for a in sorted(aliases, key=len, reverse=True):
            if not a:
                continue
            seg = re.sub(r'(?<![A-Za-z])' + re.escape(a) + r'\s*$', '', seg, flags=re.I).strip(' ,.-')
        if seg != segs[i]:
            if seg:
                segs[i] = seg
            else:
                segs.pop(i)

    segs = [re.sub(r'\s+', ' ', s).strip() for s in segs if s and s.strip(' -')]
    # line 1 = the premises: up to the last segment naming a building, among
    # the first ones; line 2 = street and area.
    cut = 0
    for idx, s in enumerate(segs):
        if PREMISE.search(s) and idx <= max(2, len(segs) // 2):
            cut = idx + 1
    if cut == 0:
        cut = 1 if segs else 0
    line1 = ', '.join(segs[:cut])
    line2 = ', '.join(segs[cut:])
    if len(line1) > 160:
        parts = segs[:cut]
        while len(', '.join(parts)) > 160 and len(parts) > 1:
            parts.pop()
            cut -= 1
        line1 = ', '.join(parts)
        line2 = ', '.join(segs[cut:])
    if len(line2) > 160:
        notes.append('street line was longer than 160 characters and was shortened')
        line2 = line2[:157].rsplit(', ', 1)[0]

    if not pin:
        notes.append('no PIN code in the address')
    if not city:
        notes.append('city not recognised')
    if not text.strip(' ,') and not raw:
        notes = ['no address']
    return {
        'line1': line1, 'line2': line2, 'city': city, 'district': district,
        'state': state, 'pin': pin, 'phones': phones, 'emails': emails, 'notes': notes,
    }


HEADERS_COMMON = ['Name', 'Alias', 'GST Number', 'Address', 'House / Flat No., Building',
                  'Street, Area / Locality', 'City / Town / Village', 'District', 'State', 'PIN Code',
                  'Contact Name', 'Phone', 'Email']
EXTRA = ['Check', 'Tally Address (as exported)', 'Other Addresses (not imported)', 'PAN']


def main(src, dst, sheet_name):
    ws = openpyxl.load_workbook(src).active
    rows = [tuple('' if c is None else str(c) for c in r) for r in ws.iter_rows(values_only=True)]
    head = next(i for i, r in enumerate(rows) if r and r[0].strip().lower().startswith('sl no'))
    cols = {name.strip().lower(): i for i, name in enumerate(rows[head]) if name}
    out = []
    by_name = {}
    stats = {'parties': 0, 'extra_addresses': 0, 'unnumbered_parties': 0}
    for r in rows[head + 1:]:
        sl = r[cols['sl no.']].strip()
        name = r[cols['particulars']].strip().rstrip(',').strip()
        addr = r[cols['address']]
        if not name and not addr.strip():
            continue
        if not sl:
            is_label = bool(LABEL_RE.match(name)) or not addr.strip()
            if is_label or name.lower() in by_name:
                # Another address of the party above.
                if out:
                    extra = f'{strip_seg(name)}: {tidy(addr)}' if addr.strip() else strip_seg(name)
                    out[-1]['other'].append(extra)
                stats['extra_addresses'] += 1
                continue
            stats['unnumbered_parties'] += 1
        if name.lower() in by_name:
            # The same party again (Tally lists some twice): one record, and
            # this address beside it.
            by_name[name.lower()]['other'].append(f'(listed again) {tidy(addr)}')
            stats['extra_addresses'] += 1
            continue
        state_col = re.sub(r'_x[0-9A-Fa-f]{4}_', '', r[cols['state']]).strip()
        if state_col.lower() in ('not applicable', ''):
            state_col = ''
        country = r[cols.get('country', -1)] if 'country' in cols else 'India'
        gst = r[cols['gstin/uin']].strip()
        pan = r[cols['pan/it no.']].strip() if 'pan/it no.' in cols else ''
        parts = split_address(addr, state_col, country.strip(), gst)
        if not sl:
            parts['notes'].insert(0, 'no serial number in Tally — check it is its own party')
        if gst and len(gst) != 15:
            parts['notes'].append(f'GST "{gst}" is not 15 characters; left out')
            gst = ''
        entry = {'name': name, 'gst': gst, 'parts': parts, 'raw': tidy(addr), 'other': [], 'pan': pan}
        by_name[name.lower()] = entry
        out.append(entry)
        stats['parties'] += 1

    wb = openpyxl.Workbook()
    sh = wb.active
    sh.title = sheet_name
    headers = HEADERS_COMMON + EXTRA
    sh.append(headers)
    bold = Font(bold=True)
    for i, h in enumerate(headers, 1):
        cell = sh.cell(row=1, column=i)
        cell.font = bold
        cell.fill = PatternFill('solid', fgColor='FFF4CC' if h in EXTRA else 'E8E5FB')
    flagged = 0
    for e in out:
        p = e['parts']
        if p['notes']:
            flagged += 1
        # None, not '': an empty string is written as an empty inline-string
        # cell, which some readers (Dart's excel package) cannot parse.
        sh.append([v if v else None for v in [
            e['name'], '', e['gst'], '', p['line1'], p['line2'], p['city'], p['district'], p['state'],
            p['pin'], '', ', '.join(dict.fromkeys(p['phones'])), (p['emails'] or [''])[0],
            '; '.join(p['notes']), e['raw'], ' | '.join(e['other']), e['pan'],
        ]])
    widths = [38, 10, 18, 8, 40, 44, 18, 18, 16, 10, 14, 26, 28, 44, 70, 60, 14]
    for i, w in enumerate(widths, 1):
        sh.column_dimensions[get_column_letter(i)].width = w
    sh.freeze_panes = 'B2'
    for row in sh.iter_rows(min_row=2):
        for c in row:
            c.alignment = Alignment(vertical='top', wrap_text=c.column in (5, 6, 14, 15, 16))
    sh.auto_filter.ref = sh.dimensions

    notes = wb.create_sheet('Read me')
    for line in [
        f'{sheet_name} from Tally, with each address split into the parts Paper\'s form asks for.',
        '',
        'Import: open ' + sheet_name + ' in Paper, click Import from Excel and choose this file.',
        'Paper reads the purple columns. The yellow ones are for you to check and are not imported.',
        '',
        f'Parties: {stats["parties"]}  (of which {stats["unnumbered_parties"]} had no serial number in Tally).',
        f'Factory / shipping / other addresses moved into "Other Addresses (not imported)": {stats["extra_addresses"]}.',
        f'Rows with something to check (column "Check"): {flagged}. Filter on it, fix, then import.',
        '',
        'The split was done by rules, not by hand: the PIN is the six-digit number, the city and district come',
        'from the place names and PIN, phone numbers and e-mails found in the address went to Phone / Email,',
        'and the rest was split into building (House / Flat No., Building) and street (Street, Area / Locality).',
        'The original Tally address is kept beside each row to compare.',
    ]:
        notes.append([line])
    notes.column_dimensions['A'].width = 110
    wb.move_sheet('Read me', offset=1)
    wb.save(dst)
    print(sheet_name, stats, 'flagged', flagged)


if __name__ == '__main__':
    main(*sys.argv[1:4])
