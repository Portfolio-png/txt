import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:core_erp/core/services/party_import_service.dart';
import 'package:core_erp/core/services/xls_workbook_reader.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

// Owner, 2026-12-04: "add the functionality in import from excel to handle
// .xls files too" — the vendors were Tally's "Purchase Creditors.xls", which
// is an .xlsx inside, with a letterhead above the header and "Particulars"
// for the name. Paper chose the reader by the name and refused it. Every
// format here arrives named .xls.
//
// test/fixtures/xls/*.xls are made by test/fixtures/xls/gen_xls_fixtures.py
// (xlwt for the Tally layout; a hand-built workbook for the mini stream).

Uint8List _fixture(String name) =>
    File('test/fixtures/xls/$name').readAsBytesSync();

PartyImportResult _read(
  Uint8List bytes,
  PartyKind kind, {
  String fileName = 'Purchase Creditors.xls',
}) => PartyImportService.parseFile(
  fileName: fileName,
  bytes: bytes,
  kind: kind,
  existingNames: const [],
);

const _letterhead = [
  ['S.K.Assembling'],
  ['205,Shreepal Indl Estate,'],
  ['Jogeshwari (W) Mumbai-400102'],
  ['Mobile No.9870594205'],
  ['E-Mail : skassembling@gmail.com'],
  ['Ledger Monthly Summary'],
  ['1-Apr-20 to 5-Dec-26'],
  ['All Parties under: Sundry Creditors'],
];
const _tallyHeader = [
  'Sl No.',
  'Particulars',
  'Address',
  'State',
  'Country',
  'Registration Type',
  'GSTIN/UIN',
  'PAN/IT No.',
];
const _tallyRows = [
  [
    '1',
    '3D PRINT WORLD PVT LTD',
    '423,GUNDECHA INDL ESTATE, KANDIVALI EAST, MUMBAI-',
    'Maharashtra',
    'India',
    'Regular',
    '27AAACZ8624J1ZW',
    'AAACZ8624J',
  ],
  [
    '',
    'Works:',
    'Smita-4,Survey No.50, Sativali,Vasai East-401208',
    'Maharashtra',
    'India',
    'Regular',
    '27AAACZ8624J1ZW',
    '',
  ],
  [
    '2',
    'G.H.INDUSTRIES',
    '26/2-3,G.I.D.C.Phase-III NARODA, AHMEDABAD-382330',
    'Gujarat',
    'India',
    'Regular',
    '24AATFG8222D1ZF',
    'AATFG8222D',
  ],
];

void _expectTallyVendors(PartyImportResult r) {
  expect(r.headerProblems, isEmpty);
  expect(r.importable.map((row) => row.name), [
    '3D PRINT WORLD PVT LTD',
    'G.H.INDUSTRIES',
  ]);
  expect(r.extraAddressRowsSkipped, 1, reason: '"Works:" is not a vendor');
  final first = r.importable.first.values;
  expect(first['gstNumber'], '27AAACZ8624J1ZW');
  expect(
    first['address'],
    '423,GUNDECHA INDL ESTATE, KANDIVALI EAST, MUMBAI, Maharashtra',
  );
  expect(
    r.importable.last.values['address'],
    '26/2-3,G.I.D.C.Phase-III NARODA, AHMEDABAD-382330, Gujarat',
  );
}

void main() {
  test('an .xlsx named .xls (Tally\'s export) reads as the .xlsx it is', () {
    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];
    for (final row in [..._letterhead, [], _tallyHeader, ..._tallyRows]) {
      sheet.appendRow([for (final c in row) TextCellValue(c)]);
    }
    final bytes = Uint8List.fromList(excel.encode()!);
    _expectTallyVendors(_read(bytes, PartyKind.vendor));
  });

  test('a binary .xls in Tally\'s layout (written by xlwt)', () {
    final r = _read(_fixture('tally_creditors.xls'), PartyKind.vendor);
    expect(r.headerProblems, isEmpty);
    expect(r.importable.map((row) => row.name), [
      '3D PRINT WORLD PVT LTD',
      'Bartech Data Systems Pvt Ltd',
      'श्री गणेश स्टील',
      'G.H.INDUSTRIES',
    ]);
    expect(r.extraAddressRowsSkipped, 1);
    expect(
      r.importable[2].values['address'],
      'Gat 22, Chakan, Pune, Maharashtra',
      reason: 'the state is already in it',
    );
  });

  test('a small .xls kept in the OLE2 mini stream: text, unicode, formula '
      'results, booleans', () {
    final sheets = XlsWorkbookReader.read(_fixture('mini_stream.xls'));
    expect(sheets.keys, ['Clients']);
    final grid = sheets['Clients']!;
    expect(grid[0], ['Name *', 'Alias', 'GST Number', 'Address']);
    expect(grid[1], ['Acme Industries', 'एक्मे', '27AAACF1234A1ZV', '0.3']);
    expect(grid[2], ['Borewell Co', '206917789', '42.5', 'true']);
    expect(grid[3], ['Chakan Tools', 'true', '', ''], reason: 'errors blank');

    final r = _read(_fixture('mini_stream.xls'), PartyKind.client);
    expect(r.headerProblems, isEmpty);
    expect(r.rows.map((row) => row.name), [
      'Acme Industries',
      'Borewell Co',
      'Chakan Tools',
    ]);
    expect(r.importable.first.values['gstNumber'], '27AAACF1234A1ZV');
    // A formula's number in the GST column is checked like a typed one.
    expect(r.rows[1].errors.single, contains('15 characters'));
  });

  test('an HTML table named .xls (portal and accounting exports)', () {
    final html = StringBuffer(
      '<html><head><style>td{}</style></head><body><table>'
      '<tr><td colspan="8"><b>S.K.Assembling</b></td></tr>'
      '<tr><td colspan="8">Ledger Monthly Summary</td></tr>',
    );
    html.write('<tr>${_tallyHeader.map((h) => '<th>$h</th>').join()}</tr>');
    for (final row in _tallyRows) {
      html.write(
        '<tr>${row.map((c) => '<td>${const HtmlEscape().convert(c)}</td>').join()}</tr>',
      );
    }
    html.write('</table></body></html>');
    final r = _read(
      Uint8List.fromList(utf8.encode(html.toString())),
      PartyKind.vendor,
    );
    _expectTallyVendors(r);
  });

  test('HTML cells: entities, <br>, and unclosed <td>', () {
    const html =
        '<table><tr><td>Name<td>Address</tr>'
        '<tr><td>Shree &amp; Sons<td>Gat 22,<br>Chakan&nbsp;Pune</tr></table>';
    final r = _read(Uint8List.fromList(utf8.encode(html)), PartyKind.client);
    expect(r.importable.single.values['name'], 'Shree & Sons');
    expect(r.importable.single.values['address'], 'Gat 22, Chakan Pune');
  });

  test('Excel 2003 XML (SpreadsheetML) named .xls', () {
    const xml = '''<?xml version="1.0"?>
<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet"
 xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">
 <Worksheet ss:Name="Creditors">
  <Table>
   <Row><Cell ss:MergeAcross="3"><Data ss:Type="String">S.K.Assembling</Data></Cell></Row>
   <Row ss:Index="3">
    <Cell><Data ss:Type="String">Particulars</Data></Cell>
    <Cell><Data ss:Type="String">GSTIN/UIN</Data></Cell>
    <Cell ss:Index="4"><Data ss:Type="String">Mobile No.</Data></Cell>
   </Row>
   <Row>
    <Cell><Data ss:Type="String">Patil &amp; Co</Data></Cell>
    <Cell><Data ss:Type="String">27AAACZ8624J1ZW</Data></Cell>
    <Cell ss:Index="4"><Data ss:Type="Number">9870594205</Data></Cell>
   </Row>
  </Table>
 </Worksheet>
</Workbook>''';
    final r = _read(Uint8List.fromList(utf8.encode(xml)), PartyKind.vendor);
    expect(r.headerProblems, isEmpty);
    final row = r.importable.single.values;
    expect(row['name'], 'Patil & Co');
    expect(row['gstNumber'], '27AAACZ8624J1ZW');
    expect(row['phone'], '9870594205');
  });

  test('tab-separated text named .xls, in UTF-8 and in UTF-16', () {
    final text = [
      for (final row in [..._letterhead, _tallyHeader, ..._tallyRows])
        row.join('\t'),
    ].join('\r\n');
    _expectTallyVendors(
      _read(Uint8List.fromList(utf8.encode(text)), PartyKind.vendor),
    );

    final utf16 = <int>[0xFF, 0xFE];
    for (final unit in text.codeUnits) {
      utf16
        ..add(unit & 0xFF)
        ..add(unit >> 8);
    }
    _expectTallyVendors(_read(Uint8List.fromList(utf16), PartyKind.vendor));
  });

  test('semicolon CSV (comma-decimal Excel) and plain CSV', () {
    final semi = _read(
      Uint8List.fromList(utf8.encode('Name;Address\r\nAcme;"Pune; MIDC"\r\n')),
      PartyKind.client,
      fileName: 'clients.csv',
    );
    expect(semi.importable.single.values['address'], 'Pune; MIDC');
    final comma = _read(
      Uint8List.fromList(utf8.encode('Name,Address\nAcme,"Plot 4, MIDC"\n')),
      PartyKind.client,
      fileName: 'clients.csv',
    );
    expect(comma.importable.single.values['address'], 'Plot 4, MIDC');
  });

  test('a file that is no spreadsheet says so and how to fix it', () {
    final pdfLike = Uint8List.fromList([
      0x25, 0x50, 0x44, 0x46, 0x00, 0x01, 0x02, 0x03, 0x00, 0x00, //
    ]);
    final r = _read(pdfLike, PartyKind.vendor, fileName: 'vendors.xls');
    expect(r.rows, isEmpty);
    expect(r.headerProblems.first, contains('not a spreadsheet'));
    expect(r.headerProblems.join(' '), contains('.xlsx'));

    final broken = Uint8List.fromList([
      0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1, //
      ...List<int>.filled(600, 0),
    ]);
    final r2 = _read(broken, PartyKind.vendor);
    expect(r2.headerProblems.first, contains('could not be read'));
  });

  test('a numbered list without continuation rows skips nothing', () {
    final text = 'Sr No\tVendor Name\tGST No\n1\tAcme\t\n2\tBeta\t\n';
    final r = _read(Uint8List.fromList(utf8.encode(text)), PartyKind.vendor);
    expect(r.importable.length, 2);
    expect(r.extraAddressRowsSkipped, 0);
  });

  test('employee sheet: address under a two-row header is the whole address, '
      'not the room number', () {
    final text = [
      [
        'Sr.No.',
        'Employees Name',
        'Address',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
        '',
      ],
      [
        '',
        '',
        'Room No',
        'Blug/Chawl Name',
        'Road',
        'Land Mark',
        'Area',
        'City',
        'Village',
        'State',
        'PAN No',
      ],
      [
        '1',
        'Ram Patil',
        '4',
        'Gajanan Soc',
        'Tulinj',
        'Vijay Nagar',
        'Nalasopara East',
        'Thane',
        '',
        'Maharashtra',
        'ABCDE1234F',
      ],
    ].map((r) => r.join('\t')).join('\n');
    final r = _read(
      Uint8List.fromList(utf8.encode(text)),
      PartyKind.employee,
      fileName: 'EMPLOYEE DETAIL.xls',
    );
    expect(r.headerProblems, isEmpty);
    expect(
      r.importable.single.values['address'],
      '4, Gajanan Soc, Tulinj, Vijay Nagar, Nalasopara East, Thane, '
      'Maharashtra',
    );
  });

  test('numbers read as Excel shows them', () {
    expect(XlsWorkbookReader.formatNumber(9870594205), '9870594205');
    expect(XlsWorkbookReader.formatNumber(0.1 + 0.2), '0.3');
    expect(XlsWorkbookReader.formatNumber(12.5), '12.5');
    expect(XlsWorkbookReader.formatNumber(785134300002), '785134300002');
  });
}
