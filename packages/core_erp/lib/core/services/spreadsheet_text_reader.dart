import 'xls_workbook_reader.dart';

/// Readers for spreadsheets that are text inside, whatever they are named.
///
/// Many programs "export to Excel" by writing one of these and calling it
/// `.xls`: Tally, bank statements and government portals write an HTML table,
/// older reporting tools write Excel 2003 XML (SpreadsheetML), and Excel's own
/// "Text (Tab delimited)" is often renamed. Each comes back as sheets of cell
/// text, like [XlsWorkbookReader.read], so the importer treats them alike.
class SpreadsheetTextReader {
  const SpreadsheetTextReader._();

  /// Rows of a delimited text file. The delimiter is the one the first
  /// line uses: tab, else semicolon (Excel in comma-decimal locales) when it
  /// outnumbers commas, else comma. Quoted fields may hold the delimiter, a
  /// doubled quote, or a line break.
  static List<List<String>> delimited(String text) {
    final delimiter = _guessDelimiter(text);
    final rows = <List<String>>[];
    var row = <String>[];
    final field = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (inQuotes) {
        if (char == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(char);
        }
        continue;
      }
      if (char == '"' && field.isEmpty) {
        inQuotes = true;
      } else if (char == delimiter) {
        row.add(field.toString());
        field.clear();
      } else if (char == '\n' || char == '\r') {
        // Swallow the \n of a \r\n pair.
        if (char == '\r' && i + 1 < text.length && text[i + 1] == '\n') {
          i++;
        }
        row.add(field.toString());
        field.clear();
        rows.add(row);
        row = <String>[];
      } else {
        field.write(char);
      }
    }
    if (field.isNotEmpty || row.isNotEmpty) {
      row.add(field.toString());
      rows.add(row);
    }
    return rows;
  }

  /// Looks past a letterhead: the first lines of an export ("S.K.Assembling",
  /// the address) hold no delimiter, or only an address's commas.
  static String _guessDelimiter(String text) {
    var tabs = 0, commas = 0, semis = 0, seen = 0;
    for (final line in text.split(RegExp(r'\r\n|\r|\n'))) {
      if (line.trim().isEmpty) continue;
      if (++seen > 40) break;
      var inQuotes = false;
      for (var i = 0; i < line.length; i++) {
        final c = line[i];
        if (c == '"') inQuotes = !inQuotes;
        if (inQuotes) continue;
        if (c == '\t') tabs++;
        if (c == ',') commas++;
        if (c == ';') semis++;
      }
    }
    if (tabs > 0) return '\t';
    if (semis > commas) return ';';
    return ',';
  }

  /// Every `<table>` of an HTML page, as "Table 1", "Table 2"… A cell
  /// spanning columns is followed by blanks so the columns stay lined up;
  /// line breaks inside a cell become spaces.
  static Map<String, List<List<String>>> htmlTables(String html) {
    final out = <String, List<List<String>>>{};
    final tables = RegExp(
      r'<table\b[^>]*>(.*?)</table\s*>',
      caseSensitive: false,
      dotAll: true,
    ).allMatches(html).map((m) => m.group(1)!).toList();
    // A page with no <table> wrapper (just rows) is one table.
    if (tables.isEmpty &&
        RegExp(r'<tr\b', caseSensitive: false).hasMatch(html)) {
      tables.add(html);
    }
    for (final table in tables) {
      final grid = <List<String>>[];
      final rowStarts = RegExp(
        r'<tr\b[^>]*>',
        caseSensitive: false,
      ).allMatches(table).toList();
      for (var r = 0; r < rowStarts.length; r++) {
        final start = rowStarts[r].end;
        final end = r + 1 < rowStarts.length
            ? rowStarts[r + 1].start
            : table.length;
        var body = table.substring(start, end);
        final close = RegExp(
          r'</tr\s*>',
          caseSensitive: false,
        ).firstMatch(body);
        if (close != null) body = body.substring(0, close.start);
        final cellStarts = RegExp(
          r'<(td|th)\b([^>]*)>',
          caseSensitive: false,
        ).allMatches(body).toList();
        final row = <String>[];
        for (var c = 0; c < cellStarts.length; c++) {
          final cStart = cellStarts[c].end;
          final cEnd = c + 1 < cellStarts.length
              ? cellStarts[c + 1].start
              : body.length;
          var content = body.substring(cStart, cEnd);
          final cClose = RegExp(
            r'</t[dh]\s*>',
            caseSensitive: false,
          ).firstMatch(content);
          if (cClose != null) content = content.substring(0, cClose.start);
          row.add(_htmlText(content));
          final span =
              int.tryParse(
                RegExp(
                      r'''colspan\s*=\s*["']?(\d+)''',
                      caseSensitive: false,
                    ).firstMatch(cellStarts[c].group(2)!)?.group(1) ??
                    '',
              ) ??
              1;
          for (var k = 1; k < span && k < 100; k++) {
            row.add('');
          }
        }
        if (row.isNotEmpty) grid.add(row);
      }
      if (grid.isNotEmpty) out['Table ${out.length + 1}'] = grid;
    }
    return out;
  }

  /// The worksheets of an Excel 2003 XML Spreadsheet (SpreadsheetML), by
  /// name. `ss:Index` jumps and `ss:MergeAcross` spans keep columns lined
  /// up; numbers read as Excel's General format shows them.
  static Map<String, List<List<String>>> spreadsheetMl(String xml) {
    final out = <String, List<List<String>>>{};
    final sheets = RegExp(
      r'<(?:ss:)?Worksheet\b([^>]*)>(.*?)</(?:ss:)?Worksheet\s*>',
      dotAll: true,
    ).allMatches(xml);
    for (final sheet in sheets) {
      final name = _decodeEntities(
        RegExp(
              r'(?:ss:)?Name\s*=\s*"([^"]*)"',
            ).firstMatch(sheet.group(1)!)?.group(1) ??
            'Sheet${out.length + 1}',
      );
      final grid = <List<String>>[];
      final rows = RegExp(
        r'<(?:ss:)?Row\b([^>]*?)(?:/>|>(.*?)</(?:ss:)?Row\s*>)',
        dotAll: true,
      ).allMatches(sheet.group(2)!);
      for (final rowMatch in rows) {
        final rowIndex = _index(rowMatch.group(1)!);
        if (rowIndex != null) {
          while (grid.length < rowIndex - 1) {
            grid.add(<String>[]);
          }
        }
        final row = <String>[];
        final cells = RegExp(
          r'<(?:ss:)?Cell\b([^>]*?)(?:/>|>(.*?)</(?:ss:)?Cell\s*>)',
          dotAll: true,
        ).allMatches(rowMatch.group(2) ?? '');
        for (final cell in cells) {
          final attrs = cell.group(1)!;
          final colIndex = _index(attrs);
          if (colIndex != null) {
            while (row.length < colIndex - 1) {
              row.add('');
            }
          }
          final data = RegExp(
            r'<(?:ss:)?Data\b([^>]*)>(.*?)</(?:ss:)?Data\s*>',
            dotAll: true,
          ).firstMatch(cell.group(2) ?? '');
          var text = data == null ? '' : _htmlText(data.group(2)!);
          if (data != null &&
              RegExp(r'Type\s*=\s*"Number"').hasMatch(data.group(1)!)) {
            final n = double.tryParse(text);
            if (n != null) text = XlsWorkbookReader.formatNumber(n);
          }
          row.add(text);
          final across =
              int.tryParse(
                RegExp(
                      r'MergeAcross\s*=\s*"(\d+)"',
                    ).firstMatch(attrs)?.group(1) ??
                    '',
              ) ??
              0;
          for (var k = 0; k < across && k < 100; k++) {
            row.add('');
          }
        }
        grid.add(row);
      }
      var key = name;
      while (out.containsKey(key)) {
        key = '$key ';
      }
      out[key] = grid;
    }
    return out;
  }

  static int? _index(String attrs) => int.tryParse(
    RegExp(r'(?:ss:)?Index\s*=\s*"(\d+)"').firstMatch(attrs)?.group(1) ?? '',
  );

  /// Visible text of an HTML fragment: tags dropped, `<br>` and block ends as
  /// spaces, entities decoded, runs of whitespace collapsed.
  static String _htmlText(String fragment) {
    var t = fragment.replaceAll(
      RegExp(r'<br\s*/?>|</(p|div|li)\s*>', caseSensitive: false),
      ' ',
    );
    t = t.replaceAll(
      RegExp(
        r'<(script|style)\b.*?</\1\s*>',
        caseSensitive: false,
        dotAll: true,
      ),
      '',
    );
    t = t.replaceAll(RegExp(r'<[^>]*>'), '');
    t = _decodeEntities(t);
    return t.replaceAll(RegExp(r'[\s ]+'), ' ').trim();
  }

  static String _decodeEntities(String s) {
    if (!s.contains('&')) return s;
    return s.replaceAllMapped(RegExp(r'&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);'), (
      m,
    ) {
      final e = m.group(1)!;
      if (e.startsWith('#x') || e.startsWith('#X')) {
        final code = int.tryParse(e.substring(2), radix: 16);
        return code == null ? m.group(0)! : String.fromCharCode(code);
      }
      if (e.startsWith('#')) {
        final code = int.tryParse(e.substring(1));
        return code == null ? m.group(0)! : String.fromCharCode(code);
      }
      return switch (e.toLowerCase()) {
        'amp' => '&',
        'lt' => '<',
        'gt' => '>',
        'quot' => '"',
        'apos' => "'",
        'nbsp' => ' ',
        _ => m.group(0)!,
      };
    });
  }
}
