import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'package:core_erp/core/services/party_import_service.dart';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';

/// A sheet with exactly [headers] and [rows], as someone's own file looks.
Uint8List _sheet(List<String> headers, List<List<String>> rows) {
  final excel = Excel.createExcel();
  final sheet = excel[excel.getDefaultSheet()!];
  sheet.appendRow([for (final h in headers) TextCellValue(h)]);
  for (final row in rows) {
    sheet.appendRow([for (final c in row) TextCellValue(c)]);
  }
  return Uint8List.fromList(excel.encode()!);
}

const _partHeaders = [
  'Name',
  'House / Flat No., Building',
  'Street, Area / Locality',
  'City / Town / Village',
  'District',
  'State',
  'PIN Code',
];

void main() {
  test('the address parts reach the record as the form has them', () {
    final result = PartyImportService.parse(
      _sheet(_partHeaders, [
        [
          'Aerolite Industries',
          'G.No.05, Sati Indl. Estate',
          'I.B. Patel Road, Goregaon East',
          'Mumbai',
          'Mumbai Suburban',
          'Maharashtra',
          '400 063',
        ],
      ]),
      PartyKind.client,
      existingNames: const [],
    );
    final row = result.importable.single;
    final parts = importedAddressParts(row.values)!;
    expect(parts.line1, 'G.No.05, Sati Indl. Estate');
    expect(parts.line2, 'I.B. Patel Road, Goregaon East');
    expect(parts.city, 'Mumbai');
    expect(parts.district, 'Mumbai Suburban');
    expect(parts.state, 'Maharashtra');
    expect(parts.pincode, '400063', reason: 'a spaced PIN is joined');
  });

  test('a PIN that is not six digits is refused on its row', () {
    final result = PartyImportService.parse(
      _sheet(_partHeaders, [
        ['Short Pin Co', 'Shop 1', '', 'Pune', '', '', '4110'],
      ]),
      PartyKind.vendor,
      existingNames: const [],
    );
    expect(result.rejected.single.errors.single, contains('six digits'));
  });

  test('a line longer than the form allows is refused on its row', () {
    final result = PartyImportService.parse(
      _sheet(_partHeaders, [
        ['Long Line Co', 'x' * 161, '', 'Pune', '', '', ''],
      ]),
      PartyKind.vendor,
      existingNames: const [],
    );
    expect(result.rejected.single.errors.single, contains('160 at most'));
  });

  test(
    'common header names are understood (City, Pincode, Address Line 1)',
    () {
      final result = PartyImportService.parse(
        _sheet(
          ['Party Name', 'Address Line 1', 'Area', 'City', 'Pincode'],
          [
            [
              'Ajanta Electricals',
              '129, Allied Indl. Estate',
              'Mahim West',
              'Mumbai',
              '400016',
            ],
          ],
        ),
        PartyKind.client,
        existingNames: const [],
      );
      final parts = importedAddressParts(result.importable.single.values)!;
      expect(parts.line1, '129, Allied Indl. Estate');
      expect(parts.line2, 'Mahim West');
      expect(parts.city, 'Mumbai');
      expect(parts.pincode, '400016');
    },
  );

  test("Tally's one-line Address + State stays one line, state put back", () {
    final result = PartyImportService.parse(
      _sheet(
        ['Sl No.', 'Particulars', 'Address', 'State', 'GSTIN/UIN'],
        [
          [
            '1',
            'AJANTA ENTERPRISE',
            '78, Nagdevi Cross Lane, Mumbai-400 003',
            'Maharashtra',
            '',
          ],
        ],
      ),
      PartyKind.vendor,
      existingNames: const [],
    );
    final row = result.importable.single;
    expect(
      importedAddressParts(row.values),
      isNull,
      reason: 'a state alone must not become the whole address',
    );
    expect(
      row.values['address'],
      '78, Nagdevi Cross Lane, Mumbai-400 003, Maharashtra',
    );
  });

  test('the downloaded template has the parts, in the form order', () {
    for (final kind in [PartyKind.client, PartyKind.vendor]) {
      final headers = [
        for (final c in PartyImportService.columnsFor(kind)) c.header,
      ];
      final at = headers.indexOf('House / Flat No., Building');
      expect(headers.sublist(at, at + 6), _partHeaders.sublist(1));
      // And a template parses back with nothing to import.
      final parsed = PartyImportService.parse(
        PartyImportService.buildTemplate(kind),
        kind,
        existingNames: const [],
      );
      expect(parsed.headerProblems, isEmpty);
      expect(parsed.importable, isEmpty);
    }
  });

  openpyxlFiles();
}

/// [xlsx] rewritten the way openpyxl writes files: absolute part paths in
/// the relationships, and '' as an empty inline-string cell.
Uint8List _asOpenpyxlWrites(Uint8List xlsx) {
  final archive = ZipDecoder().decodeBytes(xlsx);
  final out = Archive();
  for (final f in archive.files.where((f) => f.isFile)) {
    var content = f.content as List<int>;
    if (f.name == 'xl/_rels/workbook.xml.rels') {
      content = utf8.encode(
        utf8
            .decode(content)
            .replaceAll('Target="worksheets/', 'Target="/xl/worksheets/'),
      );
    }
    if (f.name.startsWith('xl/worksheets/sheet')) {
      content = utf8.encode(
        utf8
            .decode(content)
            .replaceFirst('</row>', '<c r="Z1" s="0" t="inlineStr" /></row>'),
      );
    }
    out.addFile(ArchiveFile(f.name, content.length, content));
  }
  return Uint8List.fromList(ZipEncoder().encode(out)!);
}

void openpyxlFiles() {
  test(
    'a file written by openpyxl (absolute paths, empty inline cells) imports',
    () {
      final bytes = _asOpenpyxlWrites(
        _sheet(_partHeaders, [
          [
            'Quality Punches',
            'Unit No.113, Jagdish Indl Estate',
            'Vartak Nagar',
            'Thane',
            'Thane',
            'Maharashtra',
            '400606',
          ],
        ]),
      );
      final rels = utf8.decode(
        ZipDecoder()
                .decodeBytes(bytes)
                .findFile('xl/_rels/workbook.xml.rels')!
                .content
            as List<int>,
      );
      expect(
        rels,
        contains('Target="/xl/worksheets/'),
        reason: 'the fixture is what openpyxl writes',
      );

      final result = PartyImportService.parseFile(
        fileName: 'Vendors-import.xlsx',
        bytes: bytes,
        kind: PartyKind.vendor,
        existingNames: const [],
      );
      expect(result.headerProblems, isEmpty);
      expect(
        importedAddressParts(result.importable.single.values)!.pincode,
        '400606',
      );
    },
  );
}
