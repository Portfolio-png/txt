import 'dart:convert';
import 'dart:typed_data';

/// Minimal pure-Dart BIFF8 (`.xls`, OLE2 Compound Document) workbook reader.
///
/// Extracts each worksheet as a `List<List<String>>` grid so legacy `.xls`
/// spreadsheets (such as `EMPLOYEE DETAIL.xls`) funnel through the exact same
/// header/validation pipeline as `.xlsx` and `.csv`.
class XlsWorkbookReader {
  const XlsWorkbookReader._();

  static const int _endOfChain = 0xFFFFFFFE;
  static const int _freeSect = 0xFFFFFFFF;
  static const int _fatSect = 0xFFFFFFFD;
  static const int _difSect = 0xFFFFFFFC;

  static Map<String, List<List<String>>> read(Uint8List bytes) {
    if (bytes.length < 512) {
      throw const FormatException('Not an OLE2 .xls file.');
    }
    final data = ByteData.sublistView(bytes);
    // OLE2 magic: D0 CF 11 E0 A1 B1 1A E1
    const sig = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];
    for (var i = 0; i < sig.length; i++) {
      if (bytes[i] != sig[i]) {
        throw const FormatException('Not an OLE2 .xls file.');
      }
    }

    final secShift = data.getUint16(30, Endian.little);
    final secSize = 1 << secShift;
    final dirStart = data.getUint32(48, Endian.little);
    final difatStart = data.getUint32(68, Endian.little);
    final difatCount = data.getUint32(72, Endian.little);

    // Collect FAT sector indices from header DIFAT (109 entries at offset 76).
    final fatSectors = <int>[];
    for (var i = 0; i < 109; i++) {
      final s = data.getUint32(76 + i * 4, Endian.little);
      if (s >= _difSect) break;
      fatSectors.add(s);
    }
    // Follow extra DIFAT sectors if any.
    var difatSec = difatStart;
    for (var d = 0; d < difatCount && difatSec < _difSect; d++) {
      final off = (difatSec + 1) * secSize;
      if (off + secSize > bytes.length) break;
      final perSec = secSize ~/ 4 - 1;
      for (var i = 0; i < perSec; i++) {
        final s = data.getUint32(off + i * 4, Endian.little);
        if (s < _difSect) fatSectors.add(s);
      }
      difatSec = data.getUint32(off + perSec * 4, Endian.little);
    }

    final fat = <int>[];
    final intsPerSec = secSize ~/ 4;
    for (final s in fatSectors) {
      final off = (s + 1) * secSize;
      if (off + secSize > bytes.length) continue;
      for (var i = 0; i < intsPerSec; i++) {
        fat.add(data.getUint32(off + i * 4, Endian.little));
      }
    }

    Uint8List readChain(int startSector) {
      final out = BytesBuilder(copy: false);
      var s = startSector;
      var guard = 0;
      while (s < _difSect && s != _endOfChain && s != _freeSect && s != _fatSect) {
        if (++guard > fat.length + 1) break;
        final off = (s + 1) * secSize;
        if (off + secSize > bytes.length) break;
        out.add(Uint8List.sublistView(bytes, off, off + secSize));
        if (s >= fat.length) break;
        s = fat[s];
      }
      return out.takeBytes();
    }

    final dirBytes = readChain(dirStart);
    Uint8List? workbook;
    for (var off = 0; off + 128 <= dirBytes.length; off += 128) {
      final entryData = ByteData.sublistView(dirBytes, off, off + 128);
      final nameLen = entryData.getUint16(64, Endian.little);
      if (nameLen < 2 || nameLen > 64) continue;
      final name = _decodeUtf16Le(dirBytes, off, nameLen - 2);
      if (name == 'Workbook' || name == 'Book') {
        final startSec = entryData.getUint32(116, Endian.little);
        final streamSize = entryData.getUint32(120, Endian.little);
        final rawStream = readChain(startSec);
        workbook = rawStream.length > streamSize
            ? Uint8List.sublistView(rawStream, 0, streamSize)
            : rawStream;
        break;
      }
    }

    if (workbook == null || workbook.isEmpty) {
      throw const FormatException('No Workbook stream found in .xls file.');
    }

    return _parseWorkbook(workbook);
  }

  static Map<String, List<List<String>>> _parseWorkbook(Uint8List wb) {
    final view = ByteData.sublistView(wb);
    final sheets = <({String name, int offset})>[];
    final sst = <String>[];

    var pos = 0;
    while (pos + 4 <= wb.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      pos += 4;
      if (pos + recLen > wb.length) break;
      final recStart = pos;
      pos += recLen;

      if (recId == 0x0085 && recLen >= 8) {
        // BOUNDSHEET
        final offset = view.getUint32(recStart, Endian.little);
        final slen = wb[recStart + 6];
        final flags = wb[recStart + 7];
        final isU16 = (flags & 1) != 0;
        final byteLen = slen * (isU16 ? 2 : 1);
        if (recStart + 8 + byteLen <= wb.length) {
          final name = isU16
              ? _decodeUtf16Le(wb, recStart + 8, byteLen)
              : latin1.decode(Uint8List.sublistView(wb, recStart + 8, recStart + 8 + byteLen));
          sheets.add((name: name, offset: offset));
        }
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
      final grid = _parseSheet(wb, view, sheet.offset, sst);
      result[sheet.name] = grid;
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
      while (rem > 0 && ci < chunks.length) {
        if (cp >= chunks[ci].length) {
          ci++;
          if (ci >= chunks.length) break;
          isU16 = (chunks[ci][0] & 1) != 0;
          cp = 1;
        }
        final avail = chunks[ci].length - cp;
        final charSize = isU16 ? 2 : 1;
        final takeChars = rem < (avail ~/ charSize) ? rem : (avail ~/ charSize);
        if (takeChars == 0) {
          ci++;
          if (ci >= chunks.length) break;
          isU16 = (chunks[ci][0] & 1) != 0;
          cp = 1;
          continue;
        }
        final byteLen = takeChars * charSize;
        if (isU16) {
          sb.write(_decodeUtf16Le(chunks[ci], cp, byteLen));
        } else {
          sb.write(latin1.decode(Uint8List.sublistView(chunks[ci], cp, cp + byteLen)));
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
  ) {
    final cells = <int, Map<int, String>>{};
    var maxRow = -1;
    var maxCol = -1;

    void put(int r, int c, String val) {
      if (r > maxRow) maxRow = r;
      if (c > maxCol) maxCol = c;
      (cells[r] ??= <int, String>{})[c] = val.trim();
    }

    var pos = startOffset;
    while (pos + 4 <= wb.length) {
      final recId = view.getUint16(pos, Endian.little);
      final recLen = view.getUint16(pos + 2, Endian.little);
      pos += 4;
      if (pos + recLen > wb.length) break;
      final recStart = pos;
      pos += recLen;

      if (recId == 0x000A) break; // EOF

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
        put(r, c, _formatNumber(_decodeRk(rk)));
      } else if (recId == 0x00BD && recLen >= 6) {
        // MULRK
        final r = view.getUint16(recStart, Endian.little);
        final cFirst = view.getUint16(recStart + 2, Endian.little);
        final cLast = view.getUint16(recStart + recLen - 2, Endian.little);
        var p = recStart + 4;
        for (var c = cFirst; c <= cLast && p + 6 <= recStart + recLen - 2; c++) {
          final rk = view.getUint32(p + 2, Endian.little);
          put(r, c, _formatNumber(_decodeRk(rk)));
          p += 6;
        }
      } else if (recId == 0x0203 && recLen >= 14) {
        // NUMBER
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final numVal = view.getFloat64(recStart + 6, Endian.little);
        put(r, c, _formatNumber(numVal));
      } else if (recId == 0x0204 && recLen >= 8) {
        // LABEL
        final r = view.getUint16(recStart, Endian.little);
        final c = view.getUint16(recStart + 2, Endian.little);
        final slen = view.getUint16(recStart + 6, Endian.little);
        if (recStart + 8 + slen <= recStart + recLen) {
          put(r, c, latin1.decode(Uint8List.sublistView(wb, recStart + 8, recStart + 8 + slen)));
        }
      }
    }

    if (maxRow < 0 || maxCol < 0) return const <List<String>>[];
    return List<List<String>>.generate(maxRow + 1, (r) {
      final rowMap = cells[r];
      if (rowMap == null) return List<String>.filled(maxCol + 1, '');
      return List<String>.generate(maxCol + 1, (c) => rowMap[c] ?? '');
    });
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

  static String _formatNumber(double value) {
    if (value.isNaN || value.isInfinite) return '';
    if (value == value.roundToDouble()) {
      return value.toStringAsFixed(0);
    }
    return value.toString();
  }

  static String _decodeUtf16Le(Uint8List bytes, int offset, int byteLen) {
    final codeUnits = <int>[];
    for (var i = 0; i + 1 < byteLen; i += 2) {
      codeUnits.add(bytes[offset + i] | (bytes[offset + i + 1] << 8));
    }
    return String.fromCharCodes(codeUnits);
  }
}
