"""Builds the .xls fixtures for party_import_formats_test.dart.

tally_creditors.xls   — written by xlwt (a real BIFF8 writer): a Tally-style
                         "Ledger Monthly Summary" with a letterhead above the
                         header, a continuation "Works:" row, numbers as
                         numbers, Devanagari text.
mini_stream.xls        — a hand-built BIFF8 workbook small enough to live in
                         the OLE2 mini stream, with BIFF8 LABEL, formula
                         results (text, number, boolean) and BOOLERR cells.
"""
import struct, sys, xlwt, os

out = sys.argv[1]

# ---- 1. xlwt, Tally layout --------------------------------------------------
wb = xlwt.Workbook(encoding='utf-8')
ws = wb.add_sheet('Ledger Monthly Summary')
letterhead = ['S.K.Assembling', '205,Shreepal Indl Estate,', 'Oshiwara Bridge. S.V.Road,',
              'Jogeshwari (W) Mumbai-400102', 'Mobile No.9870594205', 'UDYAM-MH-18-0312195',
              'E-Mail : skassembling@gmail.com', 'Ledger Monthly Summary',
              '1-Apr-20 to 5-Dec-26', 'All Parties under: Sundry Creditors']
for i, t in enumerate(letterhead):
    ws.write(i, 0, t)
header = ['Sl No.', 'Particulars', 'Address', 'State', 'Country',
          'Registration Type', 'GSTIN/UIN', 'PAN/IT No.']
for c, h in enumerate(header):
    ws.write(10, c, h)
rows = [
    [1, '3D PRINT WORLD PVT LTD', '423,GUNDECHA INDL ESTATE, KANDIVALI EAST, MUMBAI-',
     'Maharashtra', 'India', 'Regular', '27AAACZ8624J1ZW', 'AAACZ8624J'],
    [2, 'Bartech Data Systems Pvt Ltd', 'G-30,Apollo Ind Premises, Andheri East Mumbai-400 093',
     'Maharashtra', 'India', 'Regular', '27AADCB0944J1ZQ', 'AADCB0944J'],
    ['', 'Works:', 'Smita-4,Survey No.50, Sativali,Vasai East-401208',
     'Maharashtra', 'India', 'Regular', '27AADCB0944J1ZQ', ''],
    [3, 'श्री गणेश स्टील', 'Gat 22, Chakan, Pune, Maharashtra',
     'Maharashtra', 'India', 'Regular', '27AABCS9876B1Z3', 'AABCS9876B'],
    [4, 'G.H.INDUSTRIES', '26/2-3,G.I.D.C.Phase-III NARODA, AHMEDABAD-382330',
     'Gujarat', 'India', 'Regular', '24AATFG8222D1ZF', 'AATFG8222D'],
]
for r, row in enumerate(rows, start=11):
    for c, v in enumerate(row):
        if v != '':
            ws.write(r, c, v)
wb.save(os.path.join(out, 'tally_creditors.xls'))

# ---- 2. hand-built BIFF8 in the mini stream ---------------------------------
def rec(rid, data=b''):
    return struct.pack('<HH', rid, len(data)) + data

def u16(s):
    return s.encode('utf-16-le')

def bof(kind):
    return rec(0x0809, struct.pack('<HHHHII', 0x0600, kind, 0x0DBB, 0x07CC, 0, 6))

sst_strings = ['Name *', 'Alias', 'GST Number', 'Address', 'Acme Industries']
def sst():
    body = struct.pack('<II', len(sst_strings), len(sst_strings))
    for s in sst_strings:
        body += struct.pack('<HB', len(s), 0) + s.encode('latin-1')
    return rec(0x00FC, body)

sheet_name = 'Clients'
def boundsheet(offset):
    return rec(0x0085, struct.pack('<IBB', offset, 0, 0) +
               struct.pack('<BB', len(sheet_name), 0) + sheet_name.encode('latin-1'))

def globals_(offset):
    return bof(0x0005) + boundsheet(offset) + sst() + rec(0x000A)

XF = 15
def labelsst(r, c, i): return rec(0x00FD, struct.pack('<HHHI', r, c, XF, i))
def label(r, c, s):    return rec(0x0204, struct.pack('<HHHH', r, c, XF, len(s)) + b'\x01' + u16(s))
def number(r, c, v):   return rec(0x0203, struct.pack('<HHHd', r, c, XF, v))
def rk_int(r, c, n):   return rec(0x027E, struct.pack('<HHHI', r, c, XF, ((n << 2) | 2) & 0xFFFFFFFF))
def boolerr(r, c, v, err=0): return rec(0x0205, struct.pack('<HHHBB', r, c, XF, v, err))
def formula(r, c, result8):
    rgce = b'\x1e' + struct.pack('<H', 1)  # ptgInt 1 — the expression is not read
    return rec(0x0006, struct.pack('<HHH', r, c, XF) + result8 +
               struct.pack('<HIH', 0, 0, len(rgce)) + rgce)
def string_(s): return rec(0x0207, struct.pack('<H', len(s)) + b'\x01' + u16(s))

text_result = b'\x00' + b'\x00' * 5 + b'\xff\xff'
bool_result = b'\x01\x00' + b'\x01' + b'\x00' * 3 + b'\xff\xff'
error_result = b'\x02\x00' + b'\x07' + b'\x00' * 3 + b'\xff\xff'

sheet = (bof(0x0010) +
         labelsst(0, 0, 0) + labelsst(0, 1, 1) + labelsst(0, 2, 2) + labelsst(0, 3, 3) +
         # row 1: SST name, unicode LABEL alias, formula text GST, number address
         labelsst(1, 0, 4) + label(1, 1, 'एक्मे') +
         formula(1, 2, text_result) + string_('27AAACF1234A1ZV') +
         number(1, 3, 0.1 + 0.2) +
         # row 2: LABEL name, RK alias, numeric formula, boolean
         label(2, 0, 'Borewell Co') + rk_int(2, 1, 9870594205 % (1 << 29)) +
         formula(2, 2, struct.pack('<d', 42.5)) + boolerr(2, 3, 1) +
         # row 3: formula-boolean name? no: name text, error formula, error cell
         label(3, 0, 'Chakan Tools') + formula(3, 1, bool_result) +
         formula(3, 2, error_result) + boolerr(3, 3, 0x2A, 1) +
         rec(0x000A))
g_len = len(globals_(0))
workbook = globals_(g_len) + sheet
assert len(workbook) < 4096, len(workbook)

SEC, MINI = 512, 64
END, FREE, FATS, NOS = 0xFFFFFFFE, 0xFFFFFFFF, 0xFFFFFFFD, 0xFFFFFFFF
ministream = workbook + b'\x00' * (-len(workbook) % MINI)
n_mini = len(ministream) // MINI
container = ministream + b'\x00' * (-len(ministream) % SEC)
n_cont = len(container) // SEC

fat = [FATS, END, END] + [3 + i + 1 for i in range(n_cont - 1)] + [END]
fat += [FREE] * (SEC // 4 - len(fat))
minifat = [i + 1 for i in range(n_mini - 1)] + [END]
minifat += [FREE] * (SEC // 4 - len(minifat))

def dirent(name, typ, start, size, child=NOS):
    n = u16(name) + b'\x00\x00' if name else b''
    return (n.ljust(64, b'\x00') + struct.pack('<HBB', len(n), typ, 1) +
            struct.pack('<III', NOS, NOS, child) + b'\x00' * 16 + b'\x00' * 4 +
            b'\x00' * 16 + struct.pack('<III', start, size, 0))
directory = (dirent('Root Entry', 5, 3, len(ministream), child=1) +
             dirent('Workbook', 2, 0, len(workbook)) +
             dirent('', 0, 0, 0) + dirent('', 0, 0, 0))
assert len(directory) == SEC

header = (bytes([0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) + b'\x00' * 16 +
          struct.pack('<HHHHH', 0x3E, 3, 0xFFFE, 9, 6) + b'\x00' * 6 +
          struct.pack('<IIIIIIIII', 0, 1, 1, 0, 4096, 2, 1, END, 0) +
          struct.pack('<I', 0) + struct.pack('<I', FREE) * 108)
assert len(header) == SEC
blob = (header + struct.pack('<%dI' % len(fat), *fat) + directory +
        struct.pack('<%dI' % len(minifat), *minifat) + container)
open(os.path.join(out, 'mini_stream.xls'), 'wb').write(blob)
