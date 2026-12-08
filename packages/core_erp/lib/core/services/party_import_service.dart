import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';

import '../domain/address_parts.dart';

import 'spreadsheet_text_reader.dart';
import 'xls_workbook_reader.dart';

/// Which master an import targets. Clients and vendors share the flow and
/// differ only in their columns.
enum PartyKind { client, vendor, employee }

extension PartyKindX on PartyKind {
  String get label => switch (this) {
    PartyKind.client => 'Client',
    PartyKind.vendor => 'Vendor',
    PartyKind.employee => 'Employee',
  };
  String get pluralLabel => switch (this) {
    PartyKind.client => 'Clients',
    PartyKind.vendor => 'Vendors',
    PartyKind.employee => 'Employees',
  };
  String get templateFileName => switch (this) {
    PartyKind.client => 'clients-import-template',
    PartyKind.vendor => 'vendors-import-template',
    PartyKind.employee => 'employees-import-template',
  };
}

/// One spreadsheet column, mapped to a field on the create input.
class PartyColumn {
  const PartyColumn({
    required this.header,
    required this.field,
    this.required = false,
    this.hint = '',
    this.example = '',
  });

  final String header;
  final String field;
  final bool required;
  final String hint;
  final String example;
}

/// A parsed spreadsheet row, with whatever is wrong with it.
class PartyImportRow {
  PartyImportRow({
    required this.rowNumber,
    required this.values,
    required this.errors,
    required this.isDuplicate,
  });

  /// 1-based row number as it appears in Excel, so messages match what the user
  /// sees in the sheet.
  final int rowNumber;
  final Map<String, String> values;
  final List<String> errors;

  /// Matches the name of a record that already exists.
  final bool isDuplicate;

  String get name => values['name'] ?? '';
  bool get isValid => errors.isEmpty && !isDuplicate;
}

/// A row of an imported file that did not become a record: left out by the
/// file check, or refused by the server. These go to the Action Center
/// (owner, 2026-12-08: "just show the error in action center. don't haul the
/// import for those rows").
class PartyImportProblem {
  const PartyImportProblem({
    required this.rowNumber,
    required this.partyName,
    required this.error,
  });

  final int rowNumber;
  final String partyName;
  final String error;

  Map<String, dynamic> toJson() => {
    'rowNumber': rowNumber,
    'partyName': partyName,
    'error': error,
  };

  /// "Row 4 (Acme): A client with the same name already exists."
  String get line =>
      'Row $rowNumber${partyName.isEmpty ? '' : ' ($partyName)'}: $error';
}

class PartyImportResult {
  const PartyImportResult({
    required this.rows,
    required this.headerProblems,
    this.sheetName = '',
    this.sheetNames = const <String>[],
    this.headersFound = const <String>[],
    this.dataRowsSeen = 0,
    this.blankRowsSkipped = 0,
    this.exampleRowsSkipped = 0,
    this.extraAddressRowsSkipped = 0,
  });

  final List<PartyImportRow> rows;

  /// What the parser actually read, so "nothing to import" can explain itself
  /// instead of leaving the user guessing.
  final String sheetName;
  final List<String> sheetNames;
  final List<String> headersFound;
  final int dataRowsSeen;
  final int blankRowsSkipped;
  final int exampleRowsSkipped;

  /// Unnumbered rows under a party in a Tally ledger export ("Factory",
  /// "Shipping Address"): that party's other addresses, not parties.
  final int extraAddressRowsSkipped;

  /// Plain-language account of what the parser saw. Shown when a file yields
  /// no importable rows.
  String get diagnostics {
    final parts = <String>[
      'Read sheet "$sheetName"'
          '${sheetNames.length > 1 ? ' (of: ${sheetNames.join(', ')})' : ''}.',
      'Columns found: ${headersFound.isEmpty ? 'none' : headersFound.join(' | ')}.',
      '$dataRowsSeen row(s) below the header.',
      if (blankRowsSkipped > 0) '$blankRowsSkipped blank row(s) skipped.',
      if (exampleRowsSkipped > 0) '$exampleRowsSkipped example row(s) skipped.',
      if (extraAddressRowsSkipped > 0)
        '$extraAddressRowsSkipped extra address row(s) under a party skipped.',
    ];
    return parts.join(' ');
  }

  /// Problems with the sheet itself (missing/renamed columns), which make the
  /// whole file unusable rather than a single row.
  final List<String> headerProblems;

  List<PartyImportRow> get importable =>
      rows.where((row) => row.isValid).toList(growable: false);
  List<PartyImportRow> get rejected =>
      rows.where((row) => !row.isValid).toList(growable: false);
  bool get isUsable => headerProblems.isEmpty && rows.isNotEmpty;
}

/// Builds the import templates and reads filled-in ones back.
///
/// The template a user downloads and the parser that reads it are defined from
/// one column list, so a renamed or added column cannot drift between them.
/// [bytes] repaired where the excel package cannot read valid .xlsx, or null
/// when there was nothing to repair or the bytes are no zip:
/// - every relationship Target written as an absolute part path
///   ("/xl/worksheets/sheet1.xml") is made relative to its part's folder
///   ("worksheets/sheet1.xml");
/// - an empty inline-string cell (`<c r="B2" t="inlineStr"/>`, how openpyxl
///   writes '') is dropped: the package expects text inside one.
Uint8List? relativizeXlsxPartPaths(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final out = Archive();
    var changed = false;
    for (final file in archive.files) {
      if (!file.isFile) continue;
      var content = file.content as List<int>;
      if (file.name.endsWith('.rels')) {
        // xl/_rels/workbook.xml.rels holds targets relative to xl/;
        // _rels/.rels relative to the root.
        final base = file.name.contains('/_rels/')
            ? '/${file.name.substring(0, file.name.indexOf('/_rels/'))}/'
            : '/';
        final text = utf8.decode(content);
        final fixed = text.replaceAllMapped(RegExp(r'Target="(/[^"]*)"'), (m) {
          final target = m.group(1)!;
          final relative = target.startsWith(base)
              ? target.substring(base.length)
              : target.substring(1);
          return 'Target="$relative"';
        });
        if (fixed != text) {
          changed = true;
          content = utf8.encode(fixed);
        }
      } else if (file.name.startsWith('xl/worksheets/') &&
          file.name.endsWith('.xml')) {
        final text = utf8.decode(content);
        final fixed = text.replaceAll(
          RegExp(r'<c\b[^>]*\bt="inlineStr"[^>]*/>'),
          '',
        );
        if (fixed != text) {
          changed = true;
          content = utf8.encode(fixed);
        }
      }
      out.addFile(ArchiveFile(file.name, content.length, content));
    }
    if (!changed) return null;
    final encoded = ZipEncoder().encode(out);
    return encoded == null ? null : Uint8List.fromList(encoded);
  } catch (_) {
    return null;
  }
}

/// A row's address parts, or null when it gave only a one-line address
/// (then [PartyImportRow.values]' `address` is the address).
AddressParts? importedAddressParts(Map<String, String> values) {
  final parts = AddressParts(
    line1: values['addressLine1'] ?? '',
    line2: values['addressLine2'] ?? '',
    city: values['addressCity'] ?? '',
    district: values['addressDistrict'] ?? '',
    state: values['addressState'] ?? '',
    pincode: values['addressPincode'] ?? '',
  );
  return parts.isEmpty ? null : parts;
}

class PartyImportService {
  static const List<PartyColumn> clientColumns = <PartyColumn>[
    PartyColumn(
      header: 'Name',
      field: 'name',
      required: true,
      hint: 'Required. Must be unique.',
      example: 'Fibrous Pvt. Ltd.',
    ),
    PartyColumn(
      header: 'Alias',
      field: 'alias',
      hint: 'Optional short name used in lists.',
      example: 'Fibrous',
    ),
    PartyColumn(
      header: 'GST Number',
      field: 'gstNumber',
      hint: 'Optional. 15 characters.',
      example: '27AAACF1234A1ZV',
    ),
    PartyColumn(
      header: 'Address',
      field: 'address',
      hint: 'Optional. One line; or use the address parts beside it.',
      example: 'Plot 14, MIDC, Pune',
    ),
    // The address in the parts the form asks for (owner, 2026-12-08: "the
    // way our form is, adjust the address details in that way"). Fill these,
    // or the one-line Address above — not both.
    PartyColumn(
      header: 'House / Flat No., Building',
      field: 'addressLine1',
      hint: 'Optional. 160 characters at most.',
      example: 'Plot 14',
    ),
    PartyColumn(
      header: 'Street, Area / Locality',
      field: 'addressLine2',
      hint: 'Optional. 160 characters at most.',
      example: 'MIDC Bhosari',
    ),
    PartyColumn(
      header: 'City / Town / Village',
      field: 'addressCity',
      hint: 'Optional.',
      example: 'Pune',
    ),
    PartyColumn(
      header: 'District',
      field: 'addressDistrict',
      hint: 'Optional.',
      example: 'Pune',
    ),
    PartyColumn(
      header: 'State',
      field: 'addressState',
      hint: 'Optional.',
      example: 'Maharashtra',
    ),
    PartyColumn(
      header: 'PIN Code',
      field: 'addressPincode',
      hint: 'Optional. Six digits.',
      example: '411026',
    ),
    PartyColumn(
      header: 'Contact Name',
      field: 'contactName',
      hint: 'Optional.',
      example: 'S. Deshpande',
    ),
    PartyColumn(
      header: 'Phone',
      field: 'phone',
      hint: 'Optional. Digits, spaces and + only.',
      example: '+91 98220 54321',
    ),
    PartyColumn(
      header: 'Email',
      field: 'email',
      hint: 'Optional.',
      example: 'purchase@fibrous.example',
    ),
  ];

  static const List<PartyColumn> vendorColumns = <PartyColumn>[
    PartyColumn(
      header: 'Name',
      field: 'name',
      required: true,
      hint: 'Required. Must be unique.',
      example: 'Shree Steel Traders',
    ),
    PartyColumn(
      header: 'Alias',
      field: 'alias',
      hint: 'Optional short name used in lists.',
      example: 'Shree Steel',
    ),
    PartyColumn(
      header: 'GST Number',
      field: 'gstNumber',
      hint: 'Optional. 15 characters.',
      example: '27AABCS9876B1Z3',
    ),
    PartyColumn(
      header: 'Address',
      field: 'address',
      hint: 'Optional. One line; or use the address parts beside it.',
      example: 'Gat 22, Chakan, Pune',
    ),
    // The address in the parts the form asks for (owner, 2026-12-08: "the
    // way our form is, adjust the address details in that way"). Fill these,
    // or the one-line Address above — not both.
    PartyColumn(
      header: 'House / Flat No., Building',
      field: 'addressLine1',
      hint: 'Optional. 160 characters at most.',
      example: 'Gat 22',
    ),
    PartyColumn(
      header: 'Street, Area / Locality',
      field: 'addressLine2',
      hint: 'Optional. 160 characters at most.',
      example: 'Chakan MIDC',
    ),
    PartyColumn(
      header: 'City / Town / Village',
      field: 'addressCity',
      hint: 'Optional.',
      example: 'Chakan',
    ),
    PartyColumn(
      header: 'District',
      field: 'addressDistrict',
      hint: 'Optional.',
      example: 'Pune',
    ),
    PartyColumn(
      header: 'State',
      field: 'addressState',
      hint: 'Optional.',
      example: 'Maharashtra',
    ),
    PartyColumn(
      header: 'PIN Code',
      field: 'addressPincode',
      hint: 'Optional. Six digits.',
      example: '410501',
    ),
    PartyColumn(
      header: 'Contact Name',
      field: 'contactName',
      hint: 'Optional.',
      example: 'R. Kulkarni',
    ),
    PartyColumn(
      header: 'Phone',
      field: 'phone',
      hint: 'Optional. Digits, spaces and + only.',
      example: '+91 98200 12345',
    ),
    PartyColumn(
      header: 'Email',
      field: 'email',
      hint: 'Optional.',
      example: 'sales@shreesteel.example',
    ),
  ];

  /// Employees of one department (owner, 2026-12-02: "a button for employee
  /// import per department"). The department is the one the button sits on,
  /// so it is not a column.
  static const List<PartyColumn> employeeColumns = <PartyColumn>[
    PartyColumn(
      header: 'Name',
      field: 'name',
      required: true,
      hint: 'Required.',
      example: 'Ravi Kumar',
    ),
    PartyColumn(
      header: 'Role',
      field: 'role',
      hint: 'Optional. Position on the floor.',
      example: 'Press Operator',
    ),
    PartyColumn(
      header: 'Phone',
      field: 'phone',
      hint: 'Optional. Digits, spaces and + only.',
      example: '+91 98200 12345',
    ),
    PartyColumn(
      header: 'Email',
      field: 'email',
      hint: 'Optional.',
      example: 'ravi@example.com',
    ),
    PartyColumn(
      header: 'Employment Type',
      field: 'employmentType',
      hint:
          'Optional. in-house, contract, part_time or freelancer. Blank = in-house.',
      example: 'in-house',
    ),
    PartyColumn(
      header: 'Joining Date',
      field: 'joiningDate',
      hint: 'Optional. YYYY-MM-DD.',
      example: '2026-11-15',
    ),
    PartyColumn(
      header: 'Date of Birth',
      field: 'dateOfBirth',
      hint: 'Optional. YYYY-MM-DD.',
      example: '1990-03-15',
    ),
    PartyColumn(
      header: 'Aadhar Number',
      field: 'aadharNumber',
      hint: 'Optional.',
      example: '1234 5678 9012',
    ),
    PartyColumn(
      header: 'PAN Number',
      field: 'panNumber',
      hint: 'Optional.',
      example: 'ABCDE1234F',
    ),
    PartyColumn(
      header: 'PF (UAN) Number',
      field: 'uanNumber',
      hint: 'Optional.',
      example: '100123456789',
    ),
    PartyColumn(
      header: 'ESIC Number',
      field: 'esicNumber',
      hint: 'Optional.',
      example: '3100012345',
    ),
    PartyColumn(
      header: 'Bank Account Holder',
      field: 'bankAccountHolder',
      hint: 'Optional.',
      example: 'Ravi Kumar',
    ),
    PartyColumn(
      header: 'Bank',
      field: 'bankName',
      hint: 'Optional.',
      example: 'SBI',
    ),
    PartyColumn(
      header: 'Branch',
      field: 'bankBranch',
      hint: 'Optional.',
      example: 'Goregaon West',
    ),
    PartyColumn(
      header: 'Account Number',
      field: 'bankAccountNumber',
      hint: 'Optional.',
      example: '12345678901',
    ),
    PartyColumn(
      header: 'IFSC',
      field: 'bankIfsc',
      hint: 'Optional.',
      example: 'SBIN0001234',
    ),
    PartyColumn(
      header: 'Address',
      field: 'address',
      hint: 'Optional. One line.',
      example: '12 Shanti Niwas, MG Road, Pune - 411001',
    ),
  ];

  static List<PartyColumn> columnsFor(PartyKind kind) => switch (kind) {
    PartyKind.client => clientColumns,
    PartyKind.vendor => vendorColumns,
    PartyKind.employee => employeeColumns,
  };

  /// Builds the downloadable .xlsx.
  ///
  /// Two sheets: the data sheet the user fills in, and an instructions sheet
  /// explaining each column. Example rows are included because a blank grid
  /// leaves people guessing at the format — they are marked and the parser
  /// ignores them, so forgetting to delete them costs nothing.
  static Uint8List buildTemplate(PartyKind kind) {
    final columns = columnsFor(kind);
    final excel = Excel.createExcel();

    final dataSheetName = kind.pluralLabel;
    excel.rename(excel.getDefaultSheet()!, dataSheetName);
    final sheet = excel[dataSheetName];

    sheet.appendRow(
      columns
          .map(
            (column) => TextCellValue(
              column.required ? '${column.header} *' : column.header,
            ),
          )
          .toList(),
    );
    for (final column in columns) {
      sheet.setColumnWidth(columns.indexOf(column), 26);
    }

    // One example row, and nothing else. An explanatory marker row used to sit
    // underneath, but it read as a stray half-filled record in Excel; the
    // Instructions sheet says the same thing without cluttering the grid.
    // An untouched example is recognised on import and skipped.
    sheet.appendRow(
      columns.map((column) => TextCellValue(column.example)).toList(),
    );

    final help = excel['Instructions'];
    help.appendRow([TextCellValue('How to use this template')]);
    help.appendRow([TextCellValue('')]);
    for (final line in <String>[
      '1. Fill one ${kind.label.toLowerCase()} per row on the "$dataSheetName" sheet.',
      '2. Do not rename, reorder or delete the header row — the importer reads it.',
      '3. Columns marked * are required.',
      '4. Row 2 is an example. Overwrite it or delete it — if left untouched it is ignored on import.',
      '   Only the columns listed below are read; anything you add to the right is ignored.',
      '5. Names that already exist in the app are reported and skipped, never duplicated.',
      '6. Save as .xlsx and import from the ${kind.pluralLabel} screen.',
    ]) {
      help.appendRow([TextCellValue(line)]);
    }
    help.appendRow([TextCellValue('')]);
    help.appendRow([TextCellValue('Column'), TextCellValue('Notes')]);
    for (final column in columns) {
      help.appendRow([
        TextCellValue(column.header),
        TextCellValue(column.hint),
      ]);
    }
    help.setColumnWidth(0, 24);
    help.setColumnWidth(1, 54);

    return Uint8List.fromList(excel.encode()!);
  }

  /// Rows whose name cell is this are template samples, not real data.
  static const String _exampleMarker =
      '↑ example row — delete or leave, it is ignored';

  /// Extensions the picker should offer.
  ///
  /// `.numbers` is listed on purpose even though it cannot be parsed: a Mac user
  /// whose file is a Numbers document otherwise sees an empty picker and no
  /// explanation. Choosing one produces instructions instead of silence.
  static const List<String> acceptedExtensions = <String>[
    'xlsx',
    'xls',
    'csv',
    'numbers',
  ];

  /// Reads a filled-in template, dispatching on what the file really is.
  ///
  /// The name is not trusted: Tally, bank and government portals save `.xlsx`
  /// workbooks, HTML pages, Excel 2003 XML and tab-separated text all under
  /// a `.xls` name (owner, 2026-12-04: Tally's "Purchase Creditors.xls" is an
  /// `.xlsx` inside and was refused as an unreadable .xls).
  static PartyImportResult parseFile({
    required String fileName,
    required Uint8List bytes,
    required PartyKind kind,
    required Iterable<String> existingNames,
  }) {
    final lower = fileName.trim().toLowerCase();

    if (lower.endsWith('.numbers')) {
      // Numbers documents are a proprietary bundle of compressed protobufs;
      // there is no reader for them outside Apple's own frameworks. Say so, and
      // point at the two-click way out.
      return const PartyImportResult(
        rows: [],
        headerProblems: [
          'Numbers files cannot be read directly.',
          'In Numbers choose File → Export To → Excel (or CSV), then import '
              'that file.',
        ],
      );
    }

    if (bytes.isEmpty) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['The file is empty.'],
      );
    }

    // An .xlsx (a zip) whatever it is called.
    if (bytes.length >= 4 && bytes[0] == 0x50 && bytes[1] == 0x4B) {
      return parse(bytes, kind, existingNames: existingNames);
    }

    // A binary Excel 97–2003 workbook (or a password-protected .xlsx, which
    // is stored the same way).
    if (XlsWorkbookReader.looksLikeXls(bytes)) {
      return parseXls(bytes, kind, existingNames: existingNames);
    }

    final text = _decodeText(bytes);
    if (text == null) {
      return PartyImportResult(
        rows: const [],
        headerProblems: [
          '"$fileName" is not a spreadsheet Paper can read.',
          'Open it in Excel and save it as Excel Workbook (.xlsx) or CSV, then '
              'import that file.',
        ],
      );
    }
    final head = text.length > 4000 ? text.substring(0, 4000) : text;
    final headLower = head.toLowerCase();
    if (headLower.contains('urn:schemas-microsoft-com:office:spreadsheet') ||
        headLower.contains('<ss:workbook') ||
        RegExp(r'<workbook[\s>]').hasMatch(headLower)) {
      return _resultOrEmpty(
        SpreadsheetTextReader.spreadsheetMl(text),
        kind,
        existingNames: existingNames,
      );
    }
    if (headLower.contains('<table') || headLower.contains('<html')) {
      return _resultOrEmpty(
        SpreadsheetTextReader.htmlTables(text),
        kind,
        existingNames: existingNames,
      );
    }
    final grid = SpreadsheetTextReader.delimited(text);
    if (grid.isEmpty) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['The file has no rows.'],
      );
    }
    return _resultFromGrids(
      {'Sheet1': grid},
      kind,
      existingNames: existingNames,
    );
  }

  /// Text of a file that is not a binary workbook, or null when it is binary
  /// (an image, a PDF, a Word file renamed .xls).
  static String? _decodeText(Uint8List bytes) {
    // Excel's "Unicode Text" export is UTF-16 with a byte-order mark.
    if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      final units = <int>[
        for (var i = 2; i + 1 < bytes.length; i += 2)
          bytes[i] | (bytes[i + 1] << 8),
      ];
      return String.fromCharCodes(units);
    }
    if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      final units = <int>[
        for (var i = 2; i + 1 < bytes.length; i += 2)
          (bytes[i] << 8) | bytes[i + 1],
      ];
      return String.fromCharCodes(units);
    }
    final sample = bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes;
    // NUL bytes or control characters other than tab/CR/LF mean binary.
    var control = 0;
    for (final b in sample) {
      if (b == 0) return null;
      if (b < 0x09 || (b > 0x0D && b < 0x20)) control += 1;
    }
    if (control > sample.length ~/ 20) return null;
    var text = utf8.decode(bytes, allowMalformed: true);
    if (text.contains('\uFFFD')) {
      // Not UTF-8: Windows exports are usually code page 1252, which latin-1
      // reads closely enough for names and addresses.
      text = latin1.decode(bytes);
    }
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text;
  }

  static PartyImportResult _resultOrEmpty(
    Map<String, List<List<String>>> grids,
    PartyKind kind, {
    required Iterable<String> existingNames,
  }) {
    if (grids.isEmpty || grids.values.every((g) => g.isEmpty)) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['No table was found in the file.'],
      );
    }
    return _resultFromGrids(grids, kind, existingNames: existingNames);
  }

  /// Reads a legacy binary `.xls` (BIFF8) workbook.
  static PartyImportResult parseXls(
    Uint8List bytes,
    PartyKind kind, {
    required Iterable<String> existingNames,
  }) {
    final Map<String, List<List<String>>> grids;
    try {
      grids = XlsWorkbookReader.read(bytes);
    } on XlsPasswordProtected {
      return const PartyImportResult(
        rows: [],
        headerProblems: [
          'The workbook is password-protected.',
          'Open it in Excel, remove the password (File → Info → Protect '
              'Workbook), save, then import it again.',
        ],
      );
    } catch (_) {
      return const PartyImportResult(
        rows: [],
        headerProblems: [
          'This .xls file could not be read as a spreadsheet.',
          'Open it in Excel and save it as Excel Workbook (.xlsx), then '
              'import that file.',
        ],
      );
    }
    if (grids.isEmpty) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['The file has no sheets.'],
      );
    }
    return _resultFromGrids(grids, kind, existingNames: existingNames);
  }

  /// Reads a CSV export. Numbers, Excel and Sheets all produce these, so it is
  /// the common fallback when the .xlsx path is not available.
  static PartyImportResult parseCsv(
    Uint8List bytes,
    PartyKind kind, {
    required Iterable<String> existingNames,
  }) {
    String text;
    try {
      // Excel on Windows writes a BOM; strip it so the first header does not
      // arrive as "﻿Name".
      text = utf8.decode(bytes, allowMalformed: true);
      if (text.startsWith('﻿')) {
        text = text.substring(1);
      }
    } catch (_) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['This file could not be read as text.'],
      );
    }

    final grid = SpreadsheetTextReader.delimited(text);
    if (grid.isEmpty) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['The file has no rows.'],
      );
    }
    return _resultFromGrids({'CSV': grid}, kind, existingNames: existingNames);
  }

  /// Reads a filled-in template.

  ///
  /// [existingNames] is used to flag rows that would duplicate a record that is
  /// already there; those are reported and skipped rather than creating a
  /// second copy.
  static PartyImportResult parse(
    Uint8List bytes,
    PartyKind kind, {
    required Iterable<String> existingNames,
  }) {
    Excel? decoded;
    try {
      decoded = Excel.decodeBytes(bytes);
    } catch (_) {
      // Files from some tools (openpyxl, which many exporters use) name
      // their sheets by absolute part paths, "/xl/worksheets/sheet1.xml".
      // That is valid, but the excel package only follows relative ones and
      // fails with a null check. Retry with the paths made relative.
      final repaired = relativizeXlsxPartPaths(bytes);
      if (repaired != null) {
        try {
          decoded = Excel.decodeBytes(repaired);
        } catch (_) {}
      }
    }
    if (decoded == null) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['This file could not be read as a spreadsheet.'],
      );
    }
    final excel = decoded;

    if (excel.tables.isEmpty) {
      return const PartyImportResult(
        rows: [],
        headerProblems: ['The file has no sheets.'],
      );
    }

    /// Text of a cell, whatever type the producing app chose.
    ///
    /// Excel, Numbers and LibreOffice each pick different cell types for the
    /// same visible content — a phone becomes an int, a blank becomes a null or
    /// an empty shared string — so every case funnels to a trimmed string.
    String cellText(Data? cell) {
      final value = cell?.value;
      if (value == null) return '';
      if (value is TextCellValue) return value.value.toString().trim();
      if (value is IntCellValue) return value.value.toString();
      if (value is DoubleCellValue) {
        final d = value.value;
        return d == d.roundToDouble() ? d.toStringAsFixed(0) : d.toString();
      }
      if (value is BoolCellValue) return value.value ? 'true' : 'false';
      if (value is FormulaCellValue) return value.formula.trim();
      return value.toString().trim();
    }

    final grids = <String, List<List<String>>>{
      for (final entry in excel.tables.entries)
        entry.key: entry.value.rows
            .map((row) => row.map(cellText).toList(growable: false))
            .toList(growable: false),
    };
    return _resultFromGrids(grids, kind, existingNames: existingNames);
  }

  /// Turns one or more sheets of plain text into a parse result.
  ///
  /// Shared by the .xlsx and .csv readers so validation, duplicate handling and
  /// header detection cannot diverge between formats.
  ///
  /// The data is located by content, not by sheet name or a fixed header row:
  /// files come back from Excel, Numbers, Sheets and LibreOffice, any of which
  /// may rename a sheet, reorder tabs or leave filler rows above the header.
  static PartyImportResult _resultFromGrids(
    Map<String, List<List<String>>> grids,
    PartyKind kind, {
    required Iterable<String> existingNames,
  }) {
    final columns = columnsFor(kind);
    final rows = <PartyImportRow>[];
    final sheetNames = grids.keys.toList(growable: false);

    String normalizeHeader(String raw) => raw
        .replaceAll('*', '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .toLowerCase();

    // Header aliases for real-world HR/PF sheets such as EMPLOYEE DETAIL.xls.
    const employeeHeaderAliases = <String, String>{
      'employees name': 'name',
      'employee name': 'name',
      'emp name': 'name',
      'joining date': 'joining date',
      'doj': 'joining date',
      'b o d': 'date of birth',
      'bod': 'date of birth',
      'dob': 'date of birth',
      'd o b': 'date of birth',
      'aaadhar no': 'aadhar number',
      'aadhar no': 'aadhar number',
      'aadhaar no': 'aadhar number',
      'pan no': 'pan number',
      'p.f no': 'pf (uan) number',
      'pf no': 'pf (uan) number',
      'uan no': 'pf (uan) number',
      'uan': 'pf (uan) number',
      'esic no': 'esic number',
      'esi no': 'esic number',
      'ifsc code': 'ifsc',
      'account no': 'account number',
      'e mail -id': 'email',
      'e-mail -id': 'email',
      'email id': 'email',
      'e mail id': 'email',
      'contact no.': 'phone',
      'contact no': 'phone',
      'mobile no': 'phone',
    };

    // Header names accounting software uses for a party list — Tally's
    // ledger export says Particulars and GSTIN/UIN (owner, 2026-12-04:
    // "Purchase Creditors.xls", Sundry Creditors from Tally).
    const partyHeaderAliases = <String, String>{
      'particulars': 'name',
      'party name': 'name',
      'name of party': 'name',
      'ledger name': 'name',
      'ledger': 'name',
      'account name': 'name',
      'company name': 'name',
      'firm name': 'name',
      'supplier name': 'name',
      'supplier': 'name',
      'vendor name': 'name',
      'vendor': 'name',
      'client name': 'name',
      'client': 'name',
      'customer name': 'name',
      'customer': 'name',
      'gstin/uin': 'gst number',
      'gstin': 'gst number',
      'gstin no': 'gst number',
      'gstin no.': 'gst number',
      'gst no': 'gst number',
      'gst no.': 'gst number',
      'gst': 'gst number',
      'gst in': 'gst number',
      'billing address': 'address',
      'address line 1': 'house / flat no., building',
      'line 1': 'house / flat no., building',
      'address line 2': 'street, area / locality',
      'line 2': 'street, area / locality',
      'area': 'street, area / locality',
      'locality': 'street, area / locality',
      'city': 'city / town / village',
      'town': 'city / town / village',
      'village': 'city / town / village',
      'pin': 'pin code',
      'pincode': 'pin code',
      'pin code no': 'pin code',
      'postal code': 'pin code',
      'zip': 'pin code',
      'contact person': 'contact name',
      'contact': 'contact name',
      'mobile no': 'phone',
      'mobile no.': 'phone',
      'mobile': 'phone',
      'phone no': 'phone',
      'phone no.': 'phone',
      'contact no': 'phone',
      'contact no.': 'phone',
      'e-mail': 'email',
      'email id': 'email',
      'e-mail id': 'email',
    };

    void recordHeader(Map<String, int> found, String raw, int colIndex) {
      final norm = normalizeHeader(raw);
      if (norm.isEmpty) return;
      found.putIfAbsent(norm, () => colIndex);
      final alias = kind == PartyKind.employee
          ? employeeHeaderAliases[norm]
          : partyHeaderAliases[norm];
      if (alias != null) {
        found.putIfAbsent(alias, () => colIndex);
      }
    }

    String cellAt(List<String> row, int index) =>
        (index < 0 || index >= row.length) ? '' : row[index].trim();

    String formatDateCell(String raw) {
      final t = raw.trim();
      if (t.isEmpty) return '';
      if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(t)) return t;
      // Excel 1900 date serial (e.g. 43132 -> 2018-02-01, 24990 -> 1968-06-01).
      final serial = int.tryParse(t);
      if (serial != null && serial >= 1000 && serial <= 100000) {
        final d = DateTime.utc(1899, 12, 30).add(Duration(days: serial));
        final y = d.year.toString().padLeft(4, '0');
        final m = d.month.toString().padLeft(2, '0');
        final day = d.day.toString().padLeft(2, '0');
        return '$y-$m-$day';
      }
      return t;
    }

    String normalizeEmailCell(String raw) {
      final t = raw.trim();
      final at = t.indexOf('@');
      if (at > 0) {
        final domain = t.substring(at + 1);
        if (!domain.contains('.') && domain.contains(',')) {
          return '${t.substring(0, at + 1)}${domain.replaceAll(',', '.')}';
        }
      }
      return t;
    }

    List<List<String>>? bestGrid;
    var bestSheetName = '';
    var bestHeaderRow = -1;
    var bestHeaderRowsSpan = 1;
    var bestHeaderIndex = <String, int>{};
    var bestScore = -1;

    for (final entry in grids.entries) {
      final grid = entry.value;
      // Exports put a letterhead above the header — Tally's company name,
      // address, report title and period take the first ten rows.
      final scanLimit = grid.length < 40 ? grid.length : 40;
      for (var r = 0; r < scanLimit; r++) {
        final singleFound = <String, int>{};
        for (var i = 0; i < grid[r].length; i++) {
          recordHeader(singleFound, grid[r][i], i);
        }
        if (singleFound.containsKey('name')) {
          final matched = columns
              .where((c) => singleFound.containsKey(c.header.toLowerCase()))
              .length;
          final score = matched * 1000 + (grid.length - r - 1);
          if (score > bestScore) {
            bestScore = score;
            bestGrid = grid;
            bestSheetName = entry.key;
            bestHeaderRow = r;
            bestHeaderRowsSpan = 1;
            bestHeaderIndex = singleFound;
          }
        }
        // Two-row merged headers (e.g. EMPLOYEE DETAIL.xls: Row 3 + Row 4).
        if (r + 1 < scanLimit) {
          final pairFound = <String, int>{...singleFound};
          for (var i = 0; i < grid[r + 1].length; i++) {
            recordHeader(pairFound, grid[r + 1][i], i);
          }
          if (pairFound.containsKey('name')) {
            final matched = columns
                .where((c) => pairFound.containsKey(c.header.toLowerCase()))
                .length;
            final score = matched * 1000 + (grid.length - r - 2);
            if (score > bestScore) {
              bestScore = score;
              bestGrid = grid;
              bestSheetName = entry.key;
              bestHeaderRow = r;
              bestHeaderRowsSpan = 2;
              bestHeaderIndex = pairFound;
            }
          }
        }
      }
    }

    if (bestGrid == null) {
      return PartyImportResult(
        rows: const [],
        headerProblems: const [
          'Could not find a header row containing "Name".',
          'Use the downloaded template and keep its header row intact.',
        ],
        sheetNames: sheetNames,
      );
    }

    final grid = bestGrid;
    final headerIndex = bestHeaderIndex;
    final headersFound = headerIndex.keys.toList(growable: false);

    var dataRowsSeen = 0;
    var blankRowsSkipped = 0;
    var exampleRowsSkipped = 0;
    var extraAddressRowsSkipped = 0;
    // A numbered list (Tally's "Sl No.") puts a party's other addresses on
    // unnumbered rows under it — "Factory", "Shipping Address" — which are
    // not parties of their own.
    const serialHeaders = {
      'sl no.',
      'sl no',
      'sl. no.',
      's.no.',
      's.no',
      's no',
      'sno',
      'sr no',
      'sr no.',
      'sr. no.',
      'sr.no.',
      'sr.no',
      'serial no',
      'serial no.',
      '#',
    };
    final serialCol = kind == PartyKind.employee
        ? -1
        : headerIndex.entries
              .firstWhere(
                (e) => serialHeaders.contains(e.key),
                orElse: () => const MapEntry('', -1),
              )
              .value;
    final listIsNumbered =
        serialCol >= 0 &&
        grid
            .skip(bestHeaderRow + bestHeaderRowsSpan)
            .any((row) => cellAt(row, serialCol).isNotEmpty);
    final stateCol = kind == PartyKind.employee
        ? -1
        : headerIndex['state'] ?? -1;
    final seenNames = <String>{};
    final existing = existingNames
        .map((name) => name.trim().toLowerCase())
        .where((name) => name.isNotEmpty)
        .toSet();

    for (var r = bestHeaderRow + bestHeaderRowsSpan; r < grid.length; r++) {
      final row = grid[r];
      final values = <String, String>{
        for (final column in columns)
          column.field: cellAt(
            row,
            headerIndex[column.header.toLowerCase()] ?? -1,
          ),
      };

      if (kind == PartyKind.employee) {
        if ((values['joiningDate'] ?? '').isNotEmpty) {
          values['joiningDate'] = formatDateCell(values['joiningDate']!);
        }
        final dobRaw = cellAt(row, headerIndex['date of birth'] ?? -1);
        if (dobRaw.isNotEmpty) {
          values['dateOfBirth'] = formatDateCell(dobRaw);
        }
        if ((values['email'] ?? '').isNotEmpty) {
          values['email'] = normalizeEmailCell(values['email']!);
        }
        // Assemble split address columns (ROOM NO, BLUG/CHAWL NAME, ROAD,
        // LAND MARK, AREA, CITY, VILLAGE, STATE) when present.
        final room = cellAt(row, headerIndex['room no'] ?? -1);
        final bldg = cellAt(row, headerIndex['blug/chawl name'] ?? -1);
        final road = cellAt(row, headerIndex['road'] ?? -1);
        final landmark = cellAt(row, headerIndex['land mark'] ?? -1);
        final area = cellAt(row, headerIndex['area'] ?? -1);
        final city = cellAt(row, headerIndex['city'] ?? -1);
        final village = cellAt(row, headerIndex['village'] ?? -1);
        final state = cellAt(row, headerIndex['state'] ?? -1);
        final line1 = [room, bldg, road].where((s) => s.isNotEmpty).join(', ');
        final line2 = [landmark, area].where((s) => s.isNotEmpty).join(', ');
        if (line1.isNotEmpty) values['addressLine1'] = line1;
        if (line2.isNotEmpty) values['addressLine2'] = line2;
        if (city.isNotEmpty) values['addressCity'] = city;
        if (state.isNotEmpty) values['addressState'] = state;
        // A two-row header (ADDRESS over ROOM NO | BLUG/CHAWL NAME | …)
        // pins "address" on the room number's column; the parts are the
        // address then, not the room number alone ("4").
        final addressIsRoom =
            room.isNotEmpty && values['address'] == room && line1 != room;
        if ((values['address'] ?? '').isEmpty || addressIsRoom) {
          final assembled = [
            line1,
            line2,
            city,
            state,
            if (village.isNotEmpty && village != line1) village,
          ].where((s) => s.isNotEmpty).join(', ');
          if (assembled.isNotEmpty) values['address'] = assembled;
        }
      }

      final hasAddressParts =
          kind != PartyKind.employee &&
          [
            'addressLine1',
            'addressLine2',
            'addressCity',
            'addressDistrict',
            'addressPincode',
          ].any((f) => (values[f] ?? '').isNotEmpty);
      if (kind != PartyKind.employee && !hasAddressParts) {
        // A State with no other part is Tally's column beside a one-line
        // address: it goes onto that line, not into the parts (which would
        // make the address just the state).
        values.remove('addressState');
      }
      if (stateCol >= 0 && !hasAddressParts) {
        // Tally keeps the state out of the address; put it back unless the
        // address already ends with it.
        final state = cellAt(row, stateCol);
        final address = values['address'] ?? '';
        if (state.isNotEmpty &&
            address.isNotEmpty &&
            !address.toLowerCase().contains(state.toLowerCase())) {
          values['address'] =
              '${address.replaceAll(RegExp(r'[\s,.\-]+$'), '')}, $state';
        }
      }

      dataRowsSeen++;
      if (values.values.every((value) => value.isEmpty)) {
        blankRowsSkipped++;
        continue; // blank spacer row
      }
      if (listIsNumbered && cellAt(row, serialCol).isEmpty) {
        extraAddressRowsSkipped++;
        continue;
      }
      final name = values['name'] ?? '';
      if (name == _exampleMarker || name.startsWith('↑ example')) {
        exampleRowsSkipped++;
        continue;
      }
      // The sample row ships with the documented example values; treat an
      // untouched one as a leftover rather than real data.
      if (columns.every((column) => values[column.field] == column.example)) {
        exampleRowsSkipped++;
        continue;
      }

      final errors = <String>[];
      if (name.isEmpty) {
        errors.add('Name is required.');
      }
      final email = values['email'] ?? '';
      if (email.isNotEmpty &&
          !RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
        errors.add('Email "$email" is not a valid address.');
      }
      final gst = values['gstNumber'] ?? '';
      if (gst.isNotEmpty && gst.length != 15) {
        errors.add('GST number should be 15 characters (got ${gst.length}).');
      }
      if (hasAddressParts) {
        // The server's limits (kernel/address-parts.js), said per row here
        // rather than as one refusal at save time.
        final pin = (values['addressPincode'] ?? '').replaceAll(' ', '');
        if (pin.isNotEmpty) values['addressPincode'] = pin;
        if (pin.isNotEmpty && !RegExp(r'^\d{6}$').hasMatch(pin)) {
          errors.add('PIN code "$pin" should be six digits.');
        }
        for (final (field, label, longest) in const [
          ('addressLine1', 'House / Flat No., Building', 160),
          ('addressLine2', 'Street, Area / Locality', 160),
          ('addressCity', 'City / Town / Village', 80),
          ('addressDistrict', 'District', 80),
          ('addressState', 'State', 80),
        ]) {
          final v = values[field] ?? '';
          if (v.length > longest) {
            errors.add('$label is too long (${v.length}; $longest at most).');
          }
        }
      }

      final normalized = name.toLowerCase();
      var duplicate = false;
      if (name.isNotEmpty) {
        if (existing.contains(normalized)) {
          duplicate = true;
        } else if (!seenNames.add(normalized)) {
          errors.add('Repeated in this file.');
        }
      }

      rows.add(
        PartyImportRow(
          rowNumber: r + 1,
          values: values,
          errors: errors,
          isDuplicate: duplicate,
        ),
      );
    }

    return PartyImportResult(
      rows: rows,
      headerProblems: const [],
      sheetName: bestSheetName,
      sheetNames: sheetNames,
      headersFound: headersFound,
      dataRowsSeen: dataRowsSeen,
      blankRowsSkipped: blankRowsSkipped,
      exampleRowsSkipped: exampleRowsSkipped,
      extraAddressRowsSkipped: extraAddressRowsSkipped,
    );
  }
}
