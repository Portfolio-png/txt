import 'dart:convert';
import 'dart:typed_data';

/// Thrown for an `.xls` that is a real workbook but cannot be opened without
/// its password. Kept apart from [FormatException] so the person is told to
/// remove the password instead of being told the file is broken.
class XlsPasswordProtected implements Exception {
  const XlsPasswordProtected();
  @override
  String toString() => 'The workbook is password-protected.';
}

/// Pure-Dart reader for legacy binary `.xls` workbooks (BIFF8, Excel 97–2003,
/// and BIFF5, Excel 5/95) stored in an OLE2 compound document.
///
/// Extracts each worksheet as a `List<List<String>>` grid of cell text so
/// `.xls` files funnel through the same header/validation pipeline as `.xlsx`
/// and `.csv`. Values come back as Excel shows them before formatting: text as
/// typed, numbers in their shortest form (dates stay serial numbers, which the
/// importer turns into dates for date columns), formulas as their last
/// calculated result, TRUE/FALSE as `true`/`false`.
class XlsWorkbookReader {
  const XlsWorkbookReader._();

  /// True when [bytes] start with the OLE2 compound-document signature —
  /// every real `.xls` does, whatever the file is named.
  static bool looksLikeXls(Uint8List bytes) {
    if (bytes.length < 8) return false;
    for (var i = 0; i < _signature.length; i++) {
      if (bytes[i] != _signature[i]) return false;
    }
    return true;
  }

  static const _signature = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

  static const int _difSect = 0xFFFFFFFC;

  static Map<String, List<List<String>>> read(Uint8List bytes) {
    if (bytes.length < 512 || !looksLikeXls(bytes)) {
      throw const FormatException('Not an OLE2 .xls file.');
    }
    final streams = _CompoundFile(bytes);
    final workbook = streams.stream('Workbook') ?? streams.stream('Book');
    if (workbook == null || workbook.isEmpty) {
      // An .xlsx saved with a password is an OLE2 file too, holding an
      // EncryptedPackage instead of a Workbook.
      if (streams.stream('EncryptedPackage') != null) {
        throw const XlsPasswordProtected();
      }
      throw const FormatException('No Workbook stream found in .xls file.');
    }
    return _parseWorkbook(workbook);
  }

  static Map<String, List<List<String>>> _parseWorkbook(Uint8List wb) {
    final view = ByteData.sublistView(wb);
    final sheets = <({String name, int offset})>[];
    final sst = <String>[];
    // BIFF8 unless the globals BOF says otherwise; BIFF5 stores strings as
    // plain bytes with no Unicode flag and has no shared string table.
    var biff8 = true;

    var pos = 0;
    var first = true;
    while (pos + 4 <= wb.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      pos += 4;
      if (pos + recLen > wb.length) break;
      final recStart = pos;
      pos += recLen;

      if (first) {
        first = false;
        // BOF: 0x0809 in BIFF5/8 (0x0209/0x0409 are BIFF3/4 — not supported).
        if (recId == 0x0809 && recLen >= 2) {
          biff8 = view.getUint16(recStart, Endian.little) >= 0x0600;
        } else {
          throw const FormatException('Unsupported .xls version.');
        }
        continue;
      }

      if (recId == 0x000A) break; // EOF of the globals.

      if (recId == 0x002F) {
        // FILEPASS: everything after it is encrypted.
        throw const XlsPasswordProtected();
      } else if (recId == 0x0085 && recLen >= 7) {
        // BOUNDSHEET: offset(4) visibility(1) type(1) name.
        final offset = view.getUint32(recStart, Endian.little);
        final type = wb[recStart + 5];
        if (type != 0) continue; // charts, macro sheets, VB modules
        final cch = wb[recStart + 6];
        final name = biff8
            ? _readFlaggedChars(wb, recStart + 7, recStart + recLen, cch)
            : _latin1(wb, recStart + 7, recStart + 7 + cch, recStart + recLen);
        sheets.add((name: name, offset: offset));
      } else if (recId == 0x00FC && recLen >= 8) {
        // SST + optional CONTINUE (0x003C) records
        final chunks = <Uint8List>[
          Uint8List.sublistView(wb, recStart, recStart + recLen),
        ];
        while (pos + 4 <= wb.length &&
            view.getUint16(pos, Endian.little) == 0x003C) {
          final clen = view.getUint16(pos + 2, Endian.little);
          pos += 4;
          if (pos + clen > wb.length) break;
          chunks.add(Uint8List.sublistView(wb, pos, pos + clen));
          pos += clen;
        }
        _parseSst(chunks, sst);
      }
    }

    final result = <String, List<List<String>>>{};
    for (final sheet in sheets) {
      if (sheet.offset >= wb.length) continue;
      var name = sheet.name;
      // Two sheets cannot share a name in Excel, but a damaged file might.
      while (result.containsKey(name)) {
        name = '$name ';
      }
      result[name] = _parseSheet(wb, view, sheet.offset, sst, biff8);
    }
    return result;
  }

  static void _parseSst(List<Uint8List> chunks, List<String> out) {
    final unique = ByteData.sublistView(chunks[0]).getUint32(4, Endian.little);
    var ci = 0;
    var cp = 8;

    Uint8List readBytes(int n) {
      final builder = BytesBuilder(copy: false);
      var rem = n;
      while (rem > 0 && ci < chunks.length) {
        final avail = chunks[ci].length - cp;
        final take = rem < avail ? rem : avail;
        if (take > 0) {
          builder.add(Uint8List.sublistView(chunks[ci], cp, cp + take));
          cp += take;
          rem -= take;
        }
        if (cp >= chunks[ci].length) {
          ci++;
          cp = 0;
        }
      }
      return builder.takeBytes();
    }

    String readStr(int cch, bool isU16) {
      final sb = StringBuffer();
      var rem = cch;
      // A string whose characters run into a CONTINUE record starts that
      // record with a fresh flags byte (its characters may switch between
      // 8-bit and 16-bit there).
      var atChunkStart = cp == 0 && ci > 0;
      while (rem > 0 && ci < chunks.length) {
        if (atChunkStart || cp >= chunks[ci].length) {
          if (!atChunkStart) ci++;
          atChunkStart = false;
          if (ci >= chunks.length) break;
          isU16 = (chunks[ci][0] & 1) != 0;
          cp = 1;
        }
        final avail = chunks[ci].length - cp;
        final charSize = isU16 ? 2 : 1;
        final takeChars = rem < (avail ~/ charSize) ? rem : (avail ~/ charSize);
        if (takeChars == 0) {
          cp = chunks[ci].length;
          continue;
        }
        final byteLen = takeChars * charSize;
        if (isU16) {
          sb.write(_decodeUtf16Le(chunks[ci], cp, byteLen));
        } else {
          sb.write(
            latin1.decode(Uint8List.sublistView(chunks[ci], cp, cp + byteLen)),
          );
        }
        cp += byteLen;
        rem -= takeChars;
      }
      return sb.toString();
    }

    for (var idx = 0; idx < unique; idx++) {
      final hdr = readBytes(3);
      if (hdr.length < 3) break;
      final hdrView = ByteData.sublistView(hdr);
      final cch = hdrView.getUint16(0, Endian.little);
      final flags = hdr[2];
      var rtRuns = 0;
      if ((flags & 0x08) != 0) {
        final rtBytes = readBytes(2);
        if (rtBytes.length < 2) break;
        rtRuns = ByteData.sublistView(rtBytes).getUint16(0, Endian.little);
      }
      var extLen = 0;
      if ((flags & 0x04) != 0) {
        final extBytes = readBytes(4);
        if (extBytes.length < 4) break;
        extLen = ByteData.sublistView(extBytes).getUint32(0, Endian.little);
      }
      out.add(readStr(cch, (flags & 0x01) != 0));
      if (rtRuns > 0) readBytes(rtRuns * 4);
      if (extLen > 0) readBytes(extLen);
    }
  }

  static List<List<String>> _parseSheet(
    Uint8List wb,
    ByteData view,
    int startOffset,
    List<String> sst,
    bool biff8,
  ) {
    final cells = <int, Map<int, String>>{};
    var maxRow = -1;
    var maxCol = -1;

    void put(int r, int c, String val) {
      final text = val.trim();
      if (text.isEmpty) return;
      if (r > maxRow) maxRow = r;
      if (c > maxCol) maxCol = c;
      (cells[r] ??= <int, String>{})[c] = text;
    }

    /// The cell whose formula returned text; its text is in the STRING
    /// record that follows the FORMULA.
    ({int r, int c})? pendingString;

    var pos = startOffset;
    var depth = 0;
    while (pos + 4 <= wb.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      pos += 4;
      if (pos + recLen > wb.length) break;
      final recStart = pos;
      final recEnd = pos + recLen;
      pos += recLen;

      // Embedded charts carry their own BOF…EOF inside the sheet.
      if (recId == 0x0809) {
        depth += 1;
        continue;
      }
      if (recId == 0x000A) {
        depth -= 1;
        if (depth <= 0) break;
        continue;
      }
      if (depth > 1) continue;

      if (recId != 0x0207 && recId != 0x003C) pendingString = null;

      if (recId == 0x00FD && recLen >= 10) {
        // LABELSST
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final idx = view.getUint32(recStart + 6, Endian.little);
        if (idx < sst.length) put(r, c, sst[idx]);
      } else if (recId == 0x027E && recLen >= 10) {
        // RK
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final rk = view.getUint32(recStart + 6, Endian.little);
        put(r, c, formatNumber(_decodeRk(rk)));
      } else if (recId == 0x00BD && recLen >= 6) {
        // MULRK
        final r = view.getUint16(recStart, Endian.little);
        final cFirst = view.getUint16(recStart + 2, Endian.little);
        final cLast = view.getUint16(recEnd - 2, Endian.little);
        var p = recStart + 4;
        for (var c = cFirst; c <= cLast && p + 6 <= recEnd - 2; c++) {
          final rk = view.getUint32(p + 2, Endian.little);
          put(r, c, formatNumber(_decodeRk(rk)));
          p += 6;
        }
      } else if (recId == 0x0203 && recLen >= 14) {
        // NUMBER
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final numVal = view.getFloat64(recStart + 6, Endian.little);
        put(r, c, formatNumber(numVal));
      } else if ((recId == 0x0204 || recId == 0x00D6) && recLen >= 8) {
        // LABEL / RSTRING: row col xf, then the text.
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final cch = view.getUint16(recStart + 6, Endian.little);
        put(
          r,
          c,
          biff8
              ? _readFlaggedChars(wb, recStart + 8, recEnd, cch)
              : _latin1(wb, recStart + 8, recStart + 8 + cch, recEnd),
        );
      } else if (recId == 0x0205 && recLen >= 8) {
        // BOOLERR: a TRUE/FALSE, or an error such as #N/A (left blank).
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final value = wb[recStart + 6];
        final isError = wb[recStart + 7] != 0;
        if (!isError) put(r, c, value != 0 ? 'true' : 'false');
      } else if (recId == 0x0006 && recLen >= 20) {
        // FORMULA: row col xf, then the last calculated result (8 bytes).
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final marker = view.getUint16(recStart + 12, Endian.little);
        if (marker != 0xFFFF) {
          put(r, c, formatNumber(view.getFloat64(recStart + 6, Endian.little)));
        } else {
          final kind = wb[recStart + 6];
          if (kind == 0) {
            pendingString = (r: r, c: c);
          } else if (kind == 1) {
            put(r, c, wb[recStart + 8] != 0 ? 'true' : 'false');
          }
          // 2 = error, 3 = empty text: nothing to show.
        }
      } else if (recId == 0x0207 && recLen >= 2 && pendingString != null) {
        // STRING: the text a formula just above returned.
        final cch = view.getUint16(recStart, Endian.little);
        put(
          pendingString.r,
          pendingString.c,
          biff8
              ? _readFlaggedChars(wb, recStart + 2, recEnd, cch)
              : _latin1(wb, recStart + 2, recStart + 2 + cch, recEnd),
        );
        pendingString = null;
      }
    }

    if (maxRow < 0 || maxCol < 0) return const <List<String>>[];
    return List<List<String>>.generate(maxRow + 1, (r) {
      final rowMap = cells[r];
      if (rowMap == null) return List<String>.filled(maxCol + 1, '');
      return List<String>.generate(maxCol + 1, (c) => rowMap[c] ?? '');
    });
  }

  /// A BIFF8 string body: a flags byte (bit 0 = 16-bit characters, bit 3 =
  /// rich-text runs, bit 2 = Asian phonetic block), then the characters.
  static String _readFlaggedChars(Uint8List b, int start, int end, int cch) {
    if (start >= end) return '';
    final flags = b[start];
    var p = start + 1;
    if ((flags & 0x08) != 0) p += 2;
    if ((flags & 0x04) != 0) p += 4;
    if ((flags & 0x01) != 0) {
      final len = (cch * 2).clamp(0, end - p);
      return len <= 0 ? '' : _decodeUtf16Le(b, p, len);
    }
    return _latin1(b, p, p + cch, end);
  }

  static String _latin1(Uint8List b, int start, int stop, int end) {
    final s = start.clamp(0, end);
    final e = stop.clamp(s, end);
    return latin1.decode(Uint8List.sublistView(b, s, e));
  }

  static double _decodeRk(int rk) {
    double val;
    if ((rk & 0x02) != 0) {
      // Signed 30-bit integer (arithmetic right shift by 2).
      final signed = rk.toSigned(32) >> 2;
      val = signed.toDouble();
    } else {
      final b = ByteData(8);
      b.setUint32(4, rk & 0xFFFFFFFC, Endian.little);
      val = b.getFloat64(0, Endian.little);
    }
    if ((rk & 0x01) != 0) {
      val /= 100.0;
    }
    return val;
  }

  /// A number as Excel shows it in General format: whole numbers without a
  /// decimal point (phones, Aadhaar and account numbers stay intact), others
  /// cut to Excel's 15 significant digits so 0.1 + 0.2 reads 0.3, not
  /// 0.30000000000000004.
  static String formatNumber(double value) {
    if (value.isNaN || value.isInfinite) return '';
    if (value == value.roundToDouble() && value.abs() < 1e17) {
      return value.toStringAsFixed(0);
    }
    final rounded = double.parse(value.toStringAsPrecision(15));
    if (rounded == rounded.roundToDouble() && rounded.abs() < 1e17) {
      return rounded.toStringAsFixed(0);
    }
    return rounded.toString();
  }

  static String _decodeUtf16Le(Uint8List bytes, int offset, int byteLen) {
    final codeUnits = <int>[];
    for (var i = 0; i + 1 < byteLen; i += 2) {
      codeUnits.add(bytes[offset + i] | (bytes[offset + i + 1] << 8));
    }
    return String.fromCharCodes(codeUnits);
  }
}

/// The streams of an OLE2 compound document, by name.
///
/// Streams smaller than the cutoff (4096 bytes) live in the "mini stream" —
/// small `.xls` files written by LibreOffice, Python and many exporters keep
/// their whole Workbook there, and reading them from the regular sectors
/// yields garbage.
class _CompoundFile {
  _CompoundFile(this.bytes) : data = ByteData.sublistView(bytes) {
    final secShift = data.getUint16(30, Endian.little);
    final miniShift = data.getUint16(32, Endian.little);
    if (secShift < 7 || secShift > 16 || miniShift > secShift) {
      throw const FormatException('Damaged .xls file.');
    }
    secSize = 1 << secShift;
    miniSize = 1 << miniShift;
    final dirStart = data.getUint32(48, Endian.little);
    miniCutoff = data.getUint32(56, Endian.little);
    final miniFatStart = data.getUint32(60, Endian.little);
    final difatStart = data.getUint32(68, Endian.little);
    final difatCount = data.getUint32(72, Endian.little);

    // FAT sector indices: 109 in the header, the rest in DIFAT sectors.
    final fatSectors = <int>[];
    for (var i = 0; i < 109; i++) {
      final s = data.getUint32(76 + i * 4, Endian.little);
      if (s >= XlsWorkbookReader._difSect) break;
      fatSectors.add(s);
    }
    var difatSec = difatStart;
    for (
      var d = 0;
      d < difatCount && difatSec < XlsWorkbookReader._difSect;
      d++
    ) {
      final off = _offset(difatSec);
      if (off + secSize > bytes.length) break;
      final perSec = secSize ~/ 4 - 1;
      for (var i = 0; i < perSec; i++) {
        final s = data.getUint32(off + i * 4, Endian.little);
        if (s < XlsWorkbookReader._difSect) fatSectors.add(s);
      }
      difatSec = data.getUint32(off + perSec * 4, Endian.little);
    }
    final intsPerSec = secSize ~/ 4;
    for (final s in fatSectors) {
      final off = _offset(s);
      if (off + secSize > bytes.length) continue;
      for (var i = 0; i < intsPerSec; i++) {
        fat.add(data.getUint32(off + i * 4, Endian.little));
      }
    }

    final dir = _chain(dirStart);
    final dirView = ByteData.sublistView(dir);
    for (var off = 0; off + 128 <= dir.length; off += 128) {
      final nameLen = dirView.getUint16(off + 64, Endian.little);
      final type = dir[off + 66];
      if (nameLen < 2 || nameLen > 64) continue;
      final name = XlsWorkbookReader._decodeUtf16Le(dir, off, nameLen - 2);
      final start = dirView.getUint32(off + 116, Endian.little);
      final size = dirView.getUint32(off + 120, Endian.little);
      if (type == 5) {
        // Root entry: its chain is the mini stream's container.
        miniStream = _chain(start);
      } else if (type == 2) {
        entries.putIfAbsent(
          name.toLowerCase(),
          () => (start: start, size: size),
        );
      }
    }
    if (miniFatStart < XlsWorkbookReader._difSect) {
      final mf = _chain(miniFatStart);
      final mfView = ByteData.sublistView(mf);
      for (var i = 0; i + 4 <= mf.length; i += 4) {
        miniFat.add(mfView.getUint32(i, Endian.little));
      }
    }
  }

  final Uint8List bytes;
  final ByteData data;
  late final int secSize;
  late final int miniSize;
  late final int miniCutoff;
  final fat = <int>[];
  final miniFat = <int>[];
  Uint8List miniStream = Uint8List(0);
  final entries = <String, ({int start, int size})>{};

  int _offset(int sector) => (sector + 1) * secSize;

  Uint8List _chain(int start) {
    final out = BytesBuilder(copy: false);
    var s = start;
    var guard = 0;
    while (s < XlsWorkbookReader._difSect) {
      if (++guard > fat.length + 1) break;
      final off = _offset(s);
      if (off + secSize > bytes.length) {
        // The last sector of a file may be cut short.
        if (off < bytes.length) out.add(Uint8List.sublistView(bytes, off));
        break;
      }
      out.add(Uint8List.sublistView(bytes, off, off + secSize));
      if (s >= fat.length) break;
      s = fat[s];
    }
    return out.takeBytes();
  }

  Uint8List _miniChain(int start) {
    final out = BytesBuilder(copy: false);
    var s = start;
    var guard = 0;
    while (s < XlsWorkbookReader._difSect) {
      if (++guard > miniFat.length + 1) break;
      final off = s * miniSize;
      if (off + miniSize > miniStream.length) break;
      out.add(Uint8List.sublistView(miniStream, off, off + miniSize));
      if (s >= miniFat.length) break;
      s = miniFat[s];
    }
    return out.takeBytes();
  }

  /// The named stream's bytes, or null when there is none.
  Uint8List? stream(String name) {
    final entry = entries[name.toLowerCase()];
    if (entry == null) return null;
    final raw = entry.size < miniCutoff
        ? _miniChain(entry.start)
        : _chain(entry.start);
    return raw.length > entry.size
        ? Uint8List.sublistView(raw, 0, entry.size)
        : raw;
  }
}
