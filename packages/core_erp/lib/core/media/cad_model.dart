import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import '../../features/production_pipelines/domain/dxf_blank.dart';

/// A 3D coordinate in millimetres.
@immutable
class CadPoint3 {
  const CadPoint3(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  CadPoint3 operator +(CadPoint3 other) =>
      CadPoint3(x + other.x, y + other.y, z + other.z);

  CadPoint3 operator -(CadPoint3 other) =>
      CadPoint3(x - other.x, y - other.y, z - other.z);

  CadPoint3 operator *(double scale) =>
      CadPoint3(x * scale, y * scale, z * scale);

  double dot(CadPoint3 other) => x * other.x + y * other.y + z * other.z;

  CadPoint3 cross(CadPoint3 other) => CadPoint3(
    y * other.z - z * other.y,
    z * other.x - x * other.z,
    x * other.y - y * other.x,
  );

  double get length => math.sqrt(x * x + y * y + z * z);

  CadPoint3 normalized() {
    final len = length;
    if (len <= 1e-12) return const CadPoint3(0, 0, 1);
    return CadPoint3(x / len, y / len, z / len);
  }
}

@immutable
class CadTriangle {
  const CadTriangle(
    this.a,
    this.b,
    this.c,
    this.normal, {
    this.na,
    this.nb,
    this.nc,
  });

  final CadPoint3 a;
  final CadPoint3 b;
  final CadPoint3 c;
  final CadPoint3 normal;

  /// The surface normal at each corner, when the triangle is a facet of a
  /// curved face (a cylinder, a cone, a sphere, a torus): the viewer shades
  /// across the facet with these, so the face reads as round. Null on a flat
  /// face and on a mesh file, which are shaded by [normal] alone.
  final CadPoint3? na;
  final CadPoint3? nb;
  final CadPoint3? nc;
}

@immutable
class CadSegment {
  const CadSegment(this.a, this.b);

  final CadPoint3 a;
  final CadPoint3 b;
}

/// Axis-aligned bounding box of a parsed CAD file, in millimetres.
@immutable
class CadBounds {
  const CadBounds({
    required this.minX,
    required this.maxX,
    required this.minY,
    required this.maxY,
    required this.minZ,
    required this.maxZ,
  });

  final double minX;
  final double maxX;
  final double minY;
  final double maxY;
  final double minZ;
  final double maxZ;

  double get sizeX => math.max(0, maxX - minX);
  double get sizeY => math.max(0, maxY - minY);
  double get sizeZ => math.max(0, maxZ - minZ);

  CadPoint3 get center =>
      CadPoint3((minX + maxX) / 2, (minY + maxY) / 2, (minZ + maxZ) / 2);

  double get maxSpan => math.max(sizeX, math.max(sizeY, sizeZ));

  String summary({int decimals = 1}) {
    String fmt(double v) => v.toStringAsFixed(decimals);
    if (sizeZ <= 0.01) {
      return '${fmt(sizeX)} × ${fmt(sizeY)} mm';
    }
    return '${fmt(sizeX)} × ${fmt(sizeY)} × ${fmt(sizeZ)} mm';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'xMm': double.parse(sizeX.toStringAsFixed(2)),
    'yMm': double.parse(sizeY.toStringAsFixed(2)),
    'zMm': double.parse(sizeZ.toStringAsFixed(2)),
  };

  static CadBounds? tryParseJson(Object? raw) {
    if (raw is! Map) return null;
    final x = raw['xMm'];
    final y = raw['yMm'];
    final z = raw['zMm'] ?? 0;
    if (x is! num || y is! num || z is! num) return null;
    return CadBounds(
      minX: 0,
      maxX: x.toDouble(),
      minY: 0,
      maxY: y.toDouble(),
      minZ: 0,
      maxZ: z.toDouble(),
    );
  }
}

/// Parsed CAD geometry + envelope metadata for interactive inspection and CNC
/// quoting. Pure Dart (works offline on macOS, Windows, and in unit tests).
class CadModel {
  const CadModel({
    required this.format,
    required this.fileName,
    this.unitLabel = 'mm',
    this.bounds,
    this.triangles = const <CadTriangle>[],
    this.segments = const <CadSegment>[],
    this.points = const <CadPoint3>[],
    this.triangleCount = 0,
    this.pointCount = 0,
    this.faceCount = 0,
    this.edgeCount = 0,
    this.volumeCm3,
    this.summaryNote = '',
  });

  final String format;
  final String fileName;
  final String unitLabel;
  final CadBounds? bounds;
  final List<CadTriangle> triangles;
  final List<CadSegment> segments;
  final List<CadPoint3> points;
  final int triangleCount;
  final int pointCount;

  /// Faces and edges of a boundary representation (STEP): what the part is
  /// made of, as its designer drew it. Zero for a mesh, a drawing or a cloud.
  final int faceCount;
  final int edgeCount;
  final double? volumeCm3;
  final String summaryNote;

  bool get hasGeometry =>
      triangles.isNotEmpty || segments.isNotEmpty || points.isNotEmpty;

  static const int _maxDisplayTriangles = 14000;
  static const int _maxDisplayPoints = 8000;
  static const int _maxDisplaySegments = 24000;

  static String detectFormat(String fileName) {
    final lower = fileName.trim().toLowerCase();
    final dot = lower.lastIndexOf('.');
    final ext = dot >= 0 ? lower.substring(dot + 1) : '';
    return switch (ext) {
      'stl' => 'STL',
      'obj' => 'OBJ',
      '3mf' => '3MF',
      'dxf' => 'DXF',
      'step' || 'stp' => 'STEP',
      'x_t' || 'x_b' || 'xmt_txt' || 'xmt_bin' => 'PARASOLID',
      'iges' || 'igs' => 'IGES',
      'glb' || 'gltf' => 'GLTF',
      _ => ext.isEmpty ? 'CAD' : ext.toUpperCase(),
    };
  }

  static CadModel parse(Uint8List bytes, {required String fileName}) {
    final format = detectFormat(fileName);
    if (bytes.isEmpty) {
      return CadModel(format: format, fileName: fileName);
    }
    try {
      return switch (format) {
        'STL' => _parseStl(bytes, fileName),
        'OBJ' => _parseObj(bytes, fileName),
        '3MF' => _parse3mf(bytes, fileName),
        'DXF' => _parseDxf(bytes, fileName),
        'STEP' => _parseStep(bytes, fileName),
        'PARASOLID' => _parseParasolid(bytes, fileName),
        'IGES' => _parseIges(bytes, fileName),
        _ => CadModel(
          format: format,
          fileName: fileName,
          summaryNote: 'Preview unavailable for .$format; file stored cleanly.',
        ),
      };
    } catch (_) {
      return CadModel(
        format: format,
        fileName: fileName,
        summaryNote: 'Could not extract geometry from $fileName.',
      );
    }
  }

  static CadModel _parseStl(Uint8List bytes, String fileName) {
    // Check binary STL exact byte length first: binary headers may start with
    // "solid" in comments even though the body is binary.
    if (bytes.length >= 84) {
      final bd = ByteData.sublistView(bytes);
      final count = bd.getUint32(80, Endian.little);
      if (count > 0 && bytes.length == 84 + count * 50) {
        return _parseBinaryStl(bd, count, fileName);
      }
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    if (text.toLowerCase().contains('facet')) {
      return _parseAsciiStl(text, fileName);
    }
    if (bytes.length >= 84) {
      final bd = ByteData.sublistView(bytes);
      final count = bd.getUint32(80, Endian.little);
      if (count > 0 && bytes.length >= 84 + count * 50) {
        return _parseBinaryStl(bd, count, fileName);
      }
    }
    return CadModel(format: 'STL', fileName: fileName);
  }

  static CadModel _parseBinaryStl(ByteData bd, int count, String fileName) {
    final stride = math.max(1, (count / _maxDisplayTriangles).ceil());
    final tris = <CadTriangle>[];
    final tracker = _BoundsTracker();
    var signedVolumeMm3 = 0.0;

    for (var i = 0; i < count; i++) {
      final off = 84 + i * 50;
      final ax = bd.getFloat32(off + 12, Endian.little);
      final ay = bd.getFloat32(off + 16, Endian.little);
      final az = bd.getFloat32(off + 20, Endian.little);
      final bx = bd.getFloat32(off + 24, Endian.little);
      final by = bd.getFloat32(off + 28, Endian.little);
      final bz = bd.getFloat32(off + 32, Endian.little);
      final cx = bd.getFloat32(off + 36, Endian.little);
      final cy = bd.getFloat32(off + 40, Endian.little);
      final cz = bd.getFloat32(off + 44, Endian.little);

      final a = CadPoint3(ax, ay, az);
      final b = CadPoint3(bx, by, bz);
      final c = CadPoint3(cx, cy, cz);
      tracker.add(a);
      tracker.add(b);
      tracker.add(c);
      signedVolumeMm3 += a.dot(b.cross(c)) / 6.0;

      if (i % stride == 0) {
        final nx = bd.getFloat32(off, Endian.little);
        final ny = bd.getFloat32(off + 4, Endian.little);
        final nz = bd.getFloat32(off + 8, Endian.little);
        final nRaw = CadPoint3(nx, ny, nz);
        final normal = nRaw.length > 1e-6
            ? nRaw.normalized()
            : (b - a).cross(c - a).normalized();
        tris.add(CadTriangle(a, b, c, normal));
      }
    }
    return CadModel(
      format: 'STL',
      fileName: fileName,
      bounds: tracker.bounds,
      triangles: tris,
      triangleCount: count,
      pointCount: count * 3,
      volumeCm3: signedVolumeMm3.abs() / 1000.0,
    );
  }

  static CadModel _parseAsciiStl(String text, String fileName) {
    final vertexRe = RegExp(
      r'vertex\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)\s+([-+]?\d*\.?\d+(?:[eE][-+]?\d+)?)',
    );
    final matches = vertexRe.allMatches(text).toList(growable: false);
    final count = matches.length ~/ 3;
    final stride = math.max(1, (count / _maxDisplayTriangles).ceil());
    final tris = <CadTriangle>[];
    final tracker = _BoundsTracker();
    var signedVolumeMm3 = 0.0;

    CadPoint3 pt(RegExpMatch m) => CadPoint3(
      double.parse(m.group(1)!),
      double.parse(m.group(2)!),
      double.parse(m.group(3)!),
    );

    for (var i = 0; i < count; i++) {
      final a = pt(matches[i * 3]);
      final b = pt(matches[i * 3 + 1]);
      final c = pt(matches[i * 3 + 2]);
      tracker.add(a);
      tracker.add(b);
      tracker.add(c);
      signedVolumeMm3 += a.dot(b.cross(c)) / 6.0;
      if (i % stride == 0) {
        tris.add(CadTriangle(a, b, c, (b - a).cross(c - a).normalized()));
      }
    }
    return CadModel(
      format: 'STL',
      fileName: fileName,
      bounds: tracker.bounds,
      triangles: tris,
      triangleCount: count,
      pointCount: matches.length,
      volumeCm3: signedVolumeMm3.abs() / 1000.0,
    );
  }

  static CadModel _parseObj(Uint8List bytes, String fileName) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final vertices = <CadPoint3>[];
    final tris = <CadTriangle>[];
    final tracker = _BoundsTracker();
    var totalTris = 0;
    var signedVolumeMm3 = 0.0;

    for (final rawLine in const LineSplitter().convert(text)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.startsWith('v ')) {
        final parts = line.split(RegExp(r'\s+'));
        if (parts.length >= 4) {
          final x = double.tryParse(parts[1]);
          final y = double.tryParse(parts[2]);
          final z = double.tryParse(parts[3]);
          if (x != null && y != null && z != null) {
            final p = CadPoint3(x, y, z);
            vertices.add(p);
            tracker.add(p);
          }
        }
      } else if (line.startsWith('f ')) {
        final parts = line.split(RegExp(r'\s+')).skip(1).toList();
        if (parts.length < 3) continue;
        final indices = <int>[];
        for (final token in parts) {
          final vIdx = int.tryParse(token.split('/').first);
          if (vIdx == null || vIdx == 0) continue;
          final resolved = vIdx > 0 ? vIdx - 1 : vertices.length + vIdx;
          if (resolved >= 0 && resolved < vertices.length) {
            indices.add(resolved);
          }
        }
        for (var i = 1; i + 1 < indices.length; i++) {
          final a = vertices[indices[0]];
          final b = vertices[indices[i]];
          final c = vertices[indices[i + 1]];
          totalTris++;
          signedVolumeMm3 += a.dot(b.cross(c)) / 6.0;
          if (tris.length < _maxDisplayTriangles) {
            tris.add(CadTriangle(a, b, c, (b - a).cross(c - a).normalized()));
          }
        }
      }
    }

    return CadModel(
      format: 'OBJ',
      fileName: fileName,
      bounds: tracker.bounds,
      triangles: tris,
      points: tris.isEmpty ? vertices : const <CadPoint3>[],
      triangleCount: totalTris,
      pointCount: vertices.length,
      volumeCm3: totalTris > 0 ? signedVolumeMm3.abs() / 1000.0 : null,
    );
  }

  static CadModel _parse3mf(Uint8List bytes, String fileName) {
    final archive = ZipDecoder().decodeBytes(bytes);
    ArchiveFile? modelFile;
    for (final f in archive.files) {
      if (f.isFile && f.name.toLowerCase().endsWith('.model')) {
        modelFile = f;
        break;
      }
    }
    if (modelFile == null) {
      return CadModel(format: '3MF', fileName: fileName);
    }
    final xml = utf8.decode(
      modelFile.content as List<int>,
      allowMalformed: true,
    );
    final unitMatch = RegExp(
      r'''<model[^>]*\bunit=["']([^"']+)["']''',
    ).firstMatch(xml);
    final unitName = (unitMatch?.group(1) ?? 'millimeter').toLowerCase();
    final scale = switch (unitName) {
      'inch' => 25.4,
      'foot' => 304.8,
      'centimeter' => 10.0,
      'meter' => 1000.0,
      'micron' => 0.001,
      _ => 1.0,
    };

    final vRe = RegExp(
      r'''<vertex[^>]*\bx=["']([^"']+)["'][^>]*\by=["']([^"']+)["'][^>]*\bz=["']([^"']+)["']''',
    );
    final vertices = <CadPoint3>[];
    final tracker = _BoundsTracker();
    for (final m in vRe.allMatches(xml)) {
      final x = double.tryParse(m.group(1)!) ?? 0;
      final y = double.tryParse(m.group(2)!) ?? 0;
      final z = double.tryParse(m.group(3)!) ?? 0;
      final p = CadPoint3(x * scale, y * scale, z * scale);
      vertices.add(p);
      tracker.add(p);
    }

    final tRe = RegExp(
      r'''<triangle[^>]*\bv1=["'](\d+)["'][^>]*\bv2=["'](\d+)["'][^>]*\bv3=["'](\d+)["']''',
    );
    final matches = tRe.allMatches(xml).toList(growable: false);
    final stride = math.max(1, (matches.length / _maxDisplayTriangles).ceil());
    final tris = <CadTriangle>[];
    var signedVolumeMm3 = 0.0;
    for (var i = 0; i < matches.length; i++) {
      final m = matches[i];
      final i1 = int.parse(m.group(1)!);
      final i2 = int.parse(m.group(2)!);
      final i3 = int.parse(m.group(3)!);
      if (i1 >= vertices.length ||
          i2 >= vertices.length ||
          i3 >= vertices.length) {
        continue;
      }
      final a = vertices[i1];
      final b = vertices[i2];
      final c = vertices[i3];
      signedVolumeMm3 += a.dot(b.cross(c)) / 6.0;
      if (i % stride == 0) {
        tris.add(CadTriangle(a, b, c, (b - a).cross(c - a).normalized()));
      }
    }

    return CadModel(
      format: '3MF',
      fileName: fileName,
      bounds: tracker.bounds,
      triangles: tris,
      triangleCount: matches.length,
      pointCount: vertices.length,
      volumeCm3: matches.isNotEmpty ? signedVolumeMm3.abs() / 1000.0 : null,
    );
  }

  static CadModel _parseDxf(Uint8List bytes, String fileName) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final candidates = const DxfBlankReader().read(text);
    final scale = candidates.units.millimetresPerUnit;
    final lines = const LineSplitter().convert(text);
    final segments = <CadSegment>[];
    final tracker = _BoundsTracker();

    // Extract LINE entities cleanly for a true wireframe view, falling back to
    // candidate rectangle profiles when only polylines exist.
    for (var i = 0; i + 1 < lines.length; i += 2) {
      if (lines[i].trim() == '0' &&
          lines[i + 1].trim().toUpperCase() == 'LINE') {
        double? x1, y1, z1, x2, y2, z2;
        var j = i + 2;
        while (j + 1 < lines.length && lines[j].trim() != '0') {
          final code = lines[j].trim();
          final val = double.tryParse(lines[j + 1].trim());
          switch (code) {
            case '10':
              x1 = val;
            case '20':
              y1 = val;
            case '30':
              z1 = val;
            case '11':
              x2 = val;
            case '21':
              y2 = val;
            case '31':
              z2 = val;
          }
          j += 2;
        }
        if (x1 != null && y1 != null && x2 != null && y2 != null) {
          final a = CadPoint3(x1 * scale, y1 * scale, (z1 ?? 0) * scale);
          final b = CadPoint3(x2 * scale, y2 * scale, (z2 ?? 0) * scale);
          segments.add(CadSegment(a, b));
          tracker.add(a);
          tracker.add(b);
        }
      }
    }

    if (segments.isEmpty && candidates.profiles.isNotEmpty) {
      final p = candidates.profiles.first;
      final a = const CadPoint3(0, 0, 0);
      final b = CadPoint3(p.widthMm, 0, 0);
      final c = CadPoint3(p.widthMm, p.heightMm, 0);
      final d = CadPoint3(0, p.heightMm, 0);
      segments.addAll([
        CadSegment(a, b),
        CadSegment(b, c),
        CadSegment(c, d),
        CadSegment(d, a),
      ]);
      for (final pt in [a, b, c, d]) {
        tracker.add(pt);
      }
    }

    return CadModel(
      format: 'DXF',
      fileName: fileName,
      unitLabel: candidates.units == DxfUnits.inches ? 'in→mm' : 'mm',
      bounds: tracker.bounds,
      segments: segments,
      pointCount: segments.length * 2,
    );
  }

  /// STEP (ISO 10303-21; AP203, AP214, AP242): the part's boundary
  /// representation, read as its designer wrote it: every edge along its own
  /// curve, every flat and round face filled, lengths in the file's own unit
  /// and each part of an assembly where the assembly puts it. See
  /// [_StepReader].
  static CadModel _parseStep(Uint8List bytes, String fileName) {
    return _StepReader(bytes).read(
      fileName,
      maxSegments: _maxDisplaySegments,
      maxTriangles: _maxDisplayTriangles,
      maxPoints: _maxDisplayPoints,
    );
  }

  /// A Parasolid file, text or binary, read the way a STEP file is: its real
  /// faces and edges, each body where its assembly puts it. See [_XtReader].
  static CadModel _parseParasolid(Uint8List bytes, String fileName) {
    try {
      return _XtReader(_XtFile(bytes)).read(
        fileName,
        maxSegments: _maxDisplaySegments,
        maxTriangles: _maxDisplayTriangles,
        maxPoints: _maxDisplayPoints,
      );
    } on _XtRefused catch (refused) {
      return CadModel(
        format: 'PARASOLID',
        fileName: fileName,
        summaryNote: refused.why,
      );
    }
  }

  static CadModel _parseIges(Uint8List bytes, String fileName) {
    final text = utf8.decode(bytes, allowMalformed: true);
    final raw = <CadPoint3>[];
    final tracker = _BoundsTracker();
    final numRe = RegExp(r'^[-+]?\d*\.?\d+(?:[eEdD][-+]?\d+)?$');
    for (final line in const LineSplitter().convert(text)) {
      if (line.length >= 73 && line[72] == 'P') {
        final body = line.substring(0, 64).trim();
        final tokens = body.split(',');
        final nums = <double>[];
        for (final t in tokens) {
          final s = t.trim().replaceAll('D', 'E').replaceAll('d', 'e');
          if (numRe.hasMatch(s)) {
            final v = double.tryParse(s);
            if (v != null && v.isFinite && v.abs() < 1e5) nums.add(v);
          }
        }
        if (nums.length >= 4 && nums[0] == 110 && nums.length >= 7) {
          final a = CadPoint3(nums[1], nums[2], nums[3]);
          final b = CadPoint3(nums[4], nums[5], nums[6]);
          raw
            ..add(a)
            ..add(b);
          tracker
            ..add(a)
            ..add(b);
        }
      }
    }
    return CadModel(
      format: 'IGES',
      fileName: fileName,
      bounds: tracker.bounds,
      points: raw.take(_maxDisplayPoints).toList(),
      segments: [
        for (var i = 0; i + 1 < math.min(raw.length, _maxDisplayPoints); i += 2)
          CadSegment(raw[i], raw[i + 1]),
      ],
      pointCount: raw.length,
      summaryNote: raw.isEmpty
          ? 'IGES file stored cleanly.'
          : 'IGES wireframe preview (${raw.length ~/ 2} segments).',
    );
  }
}

class _BoundsTracker {
  double minX = double.infinity;
  double maxX = double.negativeInfinity;
  double minY = double.infinity;
  double maxY = double.negativeInfinity;
  double minZ = double.infinity;
  double maxZ = double.negativeInfinity;
  bool any = false;

  void add(CadPoint3 p) {
    if (!p.x.isFinite || !p.y.isFinite || !p.z.isFinite) return;
    any = true;
    if (p.x < minX) minX = p.x;
    if (p.x > maxX) maxX = p.x;
    if (p.y < minY) minY = p.y;
    if (p.y > maxY) maxY = p.y;
    if (p.z < minZ) minZ = p.z;
    if (p.z > maxZ) maxZ = p.z;
  }

  CadBounds? get bounds => any
      ? CadBounds(
          minX: minX,
          maxX: maxX,
          minY: minY,
          maxY: maxY,
          minZ: minZ,
          maxZ: maxZ,
        )
      : null;
}

// ─────────────────────────────────────────────────────────────────────────────
// STEP — ISO 10303-21 exchange files (AP203, AP214, AP242)
//
// A STEP file is a list of numbered instances, `#12=CIRCLE('',#11,5.);`, that
// refer to one another. A part in it is a boundary representation: faces on
// surfaces, each face bounded by loops of edges, each edge a stretch of a
// curve between two vertices. Reading one means following those references.
// Collecting every CARTESIAN_POINT in the file does not: most of them are not
// on the part at all (the centres of arcs, the origins of planes, the control
// points of splines), so they give neither its shape nor its true envelope.
// ─────────────────────────────────────────────────────────────────────────────

const double _twoPi = math.pi * 2;

/// `#12` among an instance's parameters.
class _StepRef {
  const _StepRef(this.id);
  final int id;
}

/// `.T.` or `.MILLI.`: an enumeration value, without its dots.
class _StepEnum {
  const _StepEnum(this.name);
  final String name;
}

/// `LENGTH_MEASURE(25.4)`: a value that names its own type.
class _StepTyped {
  const _StepTyped(this.type, this.args);
  final String type;
  final List<Object?> args;
}

/// `*`: a parameter the instance inherits instead of stating.
class _StepDerived {
  const _StepDerived();
}

/// One `KEYWORD(parameters)` of an instance. A simple instance has one; a
/// complex one, `#5=(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.));`,
/// has one for each type it combines.
class _StepPart {
  const _StepPart(this.type, this.args);
  final String type;
  final List<Object?> args;
}

class _StepEntity {
  const _StepEntity(this.parts);
  final List<_StepPart> parts;

  String get type => parts.isEmpty ? '' : parts.first.type;

  List<Object?> get args =>
      parts.isEmpty ? const <Object?>[] : parts.first.args;

  _StepPart? part(String type) {
    for (final part in parts) {
      if (part.type == type) return part;
    }
    return null;
  }

  bool has(String type) => part(type) != null;
}

/// The instances of a STEP file, by number.
///
/// One pass over the bytes finds where each instance starts and what it is.
/// An instance is parsed only when something follows a reference to it: a
/// large file is mostly styles, 2D curves and helper points nobody asks for.
/// Statements may run over any number of lines and carry `/* comments */`;
/// a `;` or a `(` inside a quoted string is text, not structure.
class _StepFile {
  _StepFile(this._b) {
    _index();
  }

  final Uint8List _b;
  final HashMap<int, int> _offsets = HashMap<int, int>();
  final Map<String, List<int>> _simple = <String, List<int>>{};
  final List<int> _complex = <int>[];
  final HashMap<int, _StepEntity?> _parsed = HashMap<int, _StepEntity?>();
  Map<String, List<int>>? _complexByPart;
  int _p = 0;

  static const List<int> _none = <int>[];
  static const _StepDerived _derived = _StepDerived();
  static const int _maxDepth = 48;
  static const List<double> _pow10 = <double>[
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, //
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
  ];

  /// Simple instances of exactly [type], in file order.
  List<int> idsOf(String type) => _simple[type] ?? _none;

  /// Every type a simple instance of the file has.
  Iterable<String> get types => _simple.keys;

  /// Complex instances that include [type].
  List<int> complexWith(String type) {
    var index = _complexByPart;
    if (index == null) {
      index = <String, List<int>>{};
      for (final id in _complex) {
        final entity = this.entity(id);
        if (entity == null) continue;
        for (final part in entity.parts) {
          (index[part.type] ??= <int>[]).add(id);
        }
      }
      _complexByPart = index;
    }
    return index[type] ?? _none;
  }

  /// Instance [id], or null when the file has none or it cannot be read.
  _StepEntity? entity(int? id) {
    if (id == null) return null;
    final known = _parsed[id];
    if (known != null) return known;
    if (_parsed.containsKey(id)) return null;
    final offset = _offsets[id];
    _StepEntity? entity;
    if (offset != null) {
      try {
        _p = offset;
        entity = _StepEntity(_readParts());
      } on FormatException {
        entity = null;
      }
    }
    _parsed[id] = entity;
    return entity;
  }

  // ── index ────────────────────────────────────────────────────────────────

  void _index() {
    final b = _b;
    final n = b.length;
    var i = 0;
    while (i < n) {
      i = _skipBlank(i);
      if (i >= n) break;
      if (b[i] == 0x23) {
        // '#': an instance, `#id = TYPE(...)` or `#id = (TYPE(...) TYPE(...))`.
        var j = i + 1;
        var id = 0;
        var digits = 0;
        while (j < n) {
          final d = b[j] - 0x30;
          if (d < 0 || d > 9) break;
          id = id * 10 + d;
          digits++;
          j++;
        }
        j = _skipBlank(j);
        if (digits > 0 && digits < 16 && j < n && b[j] == 0x3D) {
          j = _skipBlank(j + 1);
          if (j < n) {
            if (b[j] == 0x28) {
              _offsets[id] = j;
              _complex.add(id);
            } else {
              final end = _wordEnd(j);
              if (end > j) {
                _offsets[id] = j;
                (_simple[_word(j, end)] ??= <int>[]).add(id);
              }
            }
          }
        }
        i = j;
      }
      i = _statementEnd(i);
    }
  }

  int _skipBlank(int i) {
    final b = _b;
    final n = b.length;
    while (i < n) {
      final c = b[i];
      if (c <= 0x20) {
        i++;
      } else if (c == 0x2F && i + 1 < n && b[i + 1] == 0x2A) {
        i = _commentEnd(i + 2);
      } else {
        break;
      }
    }
    return i;
  }

  int _commentEnd(int i) {
    final b = _b;
    final n = b.length;
    while (i + 1 < n) {
      if (b[i] == 0x2A && b[i + 1] == 0x2F) return i + 2;
      i++;
    }
    return n;
  }

  /// From an opening quote at [i] to just past its closing quote; `''` inside
  /// is a quote character, not the end.
  int _stringEnd(int i) {
    final b = _b;
    final n = b.length;
    i++;
    while (i < n) {
      if (b[i] == 0x27) {
        if (i + 1 < n && b[i + 1] == 0x27) {
          i += 2;
          continue;
        }
        return i + 1;
      }
      i++;
    }
    return n;
  }

  int _statementEnd(int i) {
    final b = _b;
    final n = b.length;
    while (i < n) {
      final c = b[i];
      if (c == 0x3B) return i + 1;
      if (c == 0x27) {
        i = _stringEnd(i);
      } else if (c == 0x2F && i + 1 < n && b[i + 1] == 0x2A) {
        i = _commentEnd(i + 2);
      } else {
        i++;
      }
    }
    return n;
  }

  static bool _isLetter(int c) =>
      (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) || c == 0x5F;

  int _wordEnd(int i) {
    final b = _b;
    final n = b.length;
    while (i < n) {
      final c = b[i];
      if (_isLetter(c) || (c >= 0x30 && c <= 0x39)) {
        i++;
      } else {
        break;
      }
    }
    return i;
  }

  String _word(int start, int end) {
    final word = String.fromCharCodes(_b, start, end);
    for (var i = start; i < end; i++) {
      if (_b[i] >= 0x61) return word.toUpperCase();
    }
    return word;
  }

  // ── one instance ─────────────────────────────────────────────────────────

  List<_StepPart> _readParts() {
    final b = _b;
    final n = b.length;
    _p = _skipBlank(_p);
    if (_p < n && b[_p] == 0x28) {
      _p++;
      final parts = <_StepPart>[];
      while (true) {
        _p = _skipBlank(_p);
        if (_p >= n) throw const FormatException('unterminated instance');
        if (b[_p] == 0x29) {
          _p++;
          break;
        }
        parts.add(_readPart());
      }
      return parts;
    }
    return <_StepPart>[_readPart()];
  }

  _StepPart _readPart() {
    final start = _p;
    final end = _wordEnd(start);
    if (end == start) throw const FormatException('expected a type name');
    final type = _word(start, end);
    _p = _skipBlank(end);
    final args = _p < _b.length && _b[_p] == 0x28
        ? _readList(0)
        : const <Object?>[];
    return _StepPart(type, args);
  }

  List<Object?> _readList(int depth) {
    if (depth > _maxDepth) throw const FormatException('nested too deep');
    final b = _b;
    final n = b.length;
    _p++; // the opening bracket
    final out = <Object?>[];
    while (true) {
      _p = _skipBlank(_p);
      if (_p >= n) throw const FormatException('unterminated list');
      final c = b[_p];
      if (c == 0x29) {
        _p++;
        return out;
      }
      if (c == 0x2C) {
        _p++;
        continue;
      }
      out.add(_readValue(depth));
    }
  }

  Object? _readValue(int depth) {
    final b = _b;
    final n = b.length;
    final c = b[_p];
    switch (c) {
      case 0x28: // (
        return _readList(depth + 1);
      case 0x23: // #
        var j = _p + 1;
        var id = 0;
        while (j < n) {
          final d = b[j] - 0x30;
          if (d < 0 || d > 9) break;
          id = id * 10 + d;
          j++;
        }
        _p = j;
        return _StepRef(id);
      case 0x27: // '
        final end = _stringEnd(_p);
        final text = String.fromCharCodes(b, _p + 1, math.max(_p + 1, end - 1));
        _p = end;
        return text;
      case 0x24: // $
        _p++;
        return null;
      case 0x2A: // *
        _p++;
        return _derived;
      case 0x22: // "binary"
        var j = _p + 1;
        while (j < n && b[j] != 0x22) {
          j++;
        }
        final text = String.fromCharCodes(b, _p + 1, j);
        _p = math.min(n, j + 1);
        return text;
      case 0x2E: // .ENUM. or .5
        if (_p + 1 < n && _isLetter(b[_p + 1])) {
          final end = _wordEnd(_p + 1);
          final name = _word(_p + 1, end);
          _p = end < n && b[end] == 0x2E ? end + 1 : end;
          return _StepEnum(name);
        }
        return _readNumber();
    }
    if ((c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2B) {
      return _readNumber();
    }
    if (_isLetter(c)) {
      final end = _wordEnd(_p);
      final type = _word(_p, end);
      _p = _skipBlank(end);
      final args = _p < n && b[_p] == 0x28
          ? _readList(depth + 1)
          : const <Object?>[];
      return _StepTyped(type, args);
    }
    _p++; // nothing this reader knows: step over it
    return null;
  }

  /// `12`, `-4.5`, `1.E-3`, `2.54E1`: always a double.
  double _readNumber() {
    final b = _b;
    final n = b.length;
    final start = _p;
    var i = start;
    var negative = false;
    if (b[i] == 0x2D) {
      negative = true;
      i++;
    } else if (b[i] == 0x2B) {
      i++;
    }
    var mantissa = 0;
    var kept = 0; // digits held in the mantissa, after leading zeros
    var exponent = 0;
    var any = false;
    while (i < n) {
      final d = b[i] - 0x30;
      if (d < 0 || d > 9) break;
      if (kept < 18) {
        mantissa = mantissa * 10 + d;
        if (mantissa != 0) kept++;
      } else {
        exponent++;
      }
      any = true;
      i++;
    }
    if (i < n && b[i] == 0x2E) {
      i++;
      while (i < n) {
        final d = b[i] - 0x30;
        if (d < 0 || d > 9) break;
        if (kept < 18) {
          mantissa = mantissa * 10 + d;
          if (mantissa != 0) kept++;
          exponent--;
        }
        any = true;
        i++;
      }
    }
    if (any && i < n && (b[i] == 0x45 || b[i] == 0x65)) {
      var j = i + 1;
      var down = false;
      if (j < n && (b[j] == 0x2D || b[j] == 0x2B)) {
        down = b[j] == 0x2D;
        j++;
      }
      var e = 0;
      var digits = 0;
      while (j < n) {
        final d = b[j] - 0x30;
        if (d < 0 || d > 9) break;
        if (e < 100000) e = e * 10 + d;
        digits++;
        j++;
      }
      if (digits > 0) {
        exponent += down ? -e : e;
        i = j;
      }
    }
    _p = i > start ? i : start + 1;
    if (!any) return 0;
    double value;
    if (mantissa < 9007199254740992 && exponent >= -22 && exponent <= 22) {
      // Both exact in a double, so one multiply or divide rounds correctly.
      value = exponent < 0
          ? mantissa / _pow10[-exponent]
          : mantissa * _pow10[exponent];
    } else {
      value = double.tryParse(String.fromCharCodes(b, start, i)) ?? 0;
      return value;
    }
    return negative ? -value : value;
  }
}

/// A coordinate system placed in space (`AXIS2_PLACEMENT_3D`).
class _Frame {
  const _Frame(this.o, this.x, this.y, this.z);

  /// From a point, the axis through it and a direction roughly along x, as
  /// the standard builds a placement: x is the hint with its part along the
  /// axis taken out.
  factory _Frame.of(CadPoint3 origin, CadPoint3? axis, CadPoint3? hint) {
    final z = axis == null || axis.length < 1e-12
        ? const CadPoint3(0, 0, 1)
        : axis.normalized();
    var along = hint ?? const CadPoint3(1, 0, 0);
    var x = along - z * along.dot(z);
    if (x.length < 1e-9) {
      along = z.x.abs() < 0.9
          ? const CadPoint3(1, 0, 0)
          : const CadPoint3(0, 1, 0);
      x = along - z * along.dot(z);
    }
    x = x.normalized();
    return _Frame(origin, x, z.cross(x), z);
  }

  final CadPoint3 o;
  final CadPoint3 x;
  final CadPoint3 y;
  final CadPoint3 z;

  /// [p] in this frame's own coordinates.
  CadPoint3 local(CadPoint3 p) {
    final d = p - o;
    return CadPoint3(d.dot(x), d.dot(y), d.dot(z));
  }

  /// The point at ([a], [b], [c]) of this frame.
  CadPoint3 at(double a, double b, double c) => CadPoint3(
    o.x + x.x * a + y.x * b + z.x * c,
    o.y + x.y * a + y.y * b + z.y * c,
    o.z + x.z * a + y.z * b + z.z * c,
  );

  /// The direction ([a], [b], [c]) of this frame.
  CadPoint3 along(double a, double b, double c) => CadPoint3(
    x.x * a + y.x * b + z.x * c,
    x.y * a + y.y * b + z.y * c,
    x.z * a + y.z * b + z.z * c,
  );
}

/// A placement: a rotation (and, for a unit, a scale) then a shift.
class _Affine {
  const _Affine(
    this.a,
    this.b,
    this.c,
    this.d,
    this.e,
    this.f,
    this.g,
    this.h,
    this.i,
    this.tx,
    this.ty,
    this.tz,
  );

  /// Where [frame] puts its own coordinates, with its origin in millimetres.
  factory _Affine.ofFrame(_Frame frame, double scale) => _Affine(
    frame.x.x,
    frame.y.x,
    frame.z.x,
    frame.x.y,
    frame.y.y,
    frame.z.y,
    frame.x.z,
    frame.y.z,
    frame.z.z,
    frame.o.x * scale,
    frame.o.y * scale,
    frame.o.z * scale,
  );

  static const _Affine identity = _Affine(1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0);

  // | a b c tx |
  // | d e f ty |
  // | g h i tz |
  final double a, b, c, d, e, f, g, h, i, tx, ty, tz;

  /// This placement after [o].
  _Affine operator *(_Affine o) => _Affine(
    a * o.a + b * o.d + c * o.g,
    a * o.b + b * o.e + c * o.h,
    a * o.c + b * o.f + c * o.i,
    d * o.a + e * o.d + f * o.g,
    d * o.b + e * o.e + f * o.h,
    d * o.c + e * o.f + f * o.i,
    g * o.a + h * o.d + i * o.g,
    g * o.b + h * o.e + i * o.h,
    g * o.c + h * o.f + i * o.i,
    a * o.tx + b * o.ty + c * o.tz + tx,
    d * o.tx + e * o.ty + f * o.tz + ty,
    g * o.tx + h * o.ty + i * o.tz + tz,
  );

  /// The way back, for a placement that only turns and shifts.
  _Affine get inverse => _Affine(
    a,
    d,
    g,
    b,
    e,
    h,
    c,
    f,
    i,
    -(a * tx + d * ty + g * tz),
    -(b * tx + e * ty + h * tz),
    -(c * tx + f * ty + i * tz),
  );

  /// This placement of coordinates first multiplied by [s].
  _Affine scaled(double s) => s == 1
      ? this
      : _Affine(
          a * s,
          b * s,
          c * s,
          d * s,
          e * s,
          f * s,
          g * s,
          h * s,
          i * s,
          tx,
          ty,
          tz,
        );

  CadPoint3 apply(CadPoint3 p) => CadPoint3(
    a * p.x + b * p.y + c * p.z + tx,
    d * p.x + e * p.y + f * p.z + ty,
    g * p.x + h * p.y + i * p.z + tz,
  );

  /// The direction this placement turns onto axis [k] (0 = x, 1 = y, 2 = z).
  CadPoint3 onto(int k) => switch (k) {
    0 => CadPoint3(a, b, c),
    1 => CadPoint3(d, e, f),
    _ => CadPoint3(g, h, i),
  };

  /// [n] turned, not shifted.
  CadPoint3 turn(CadPoint3 n) => CadPoint3(
    a * n.x + b * n.y + c * n.z,
    d * n.x + e * n.y + f * n.z,
    g * n.x + h * n.y + i * n.z,
  );
}

bool _samePoint(CadPoint3 a, CadPoint3 b) {
  final dx = a.x - b.x;
  final dy = a.y - b.y;
  final dz = a.z - b.z;
  return dx * dx + dy * dy + dz * dz <=
      1e-18 * (1 + a.x * a.x + a.y * a.y + a.z * a.z);
}

/// The curve an edge lies on.
abstract class _Curve {
  /// This curve from [a] to [b] as points ([a] to [a] when [closed]), going
  /// the way the curve itself runs when [forward]. Null: a straight line.
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  });
}

/// A circle or an ellipse in the plane of [frame].
class _ConicCurve extends _Curve {
  _ConicCurve(this.frame, this.rx, this.ry);

  final _Frame frame;
  final double rx;
  final double ry;

  @override
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  }) {
    if (rx <= 0 || ry <= 0) return null;
    final la = frame.local(a);
    final from = math.atan2(la.y / ry, la.x / rx);
    var sweep = _twoPi;
    if (!closed) {
      final lb = frame.local(b);
      final to = math.atan2(lb.y / ry, lb.x / rx);
      // A conic runs anticlockwise about its axis; the edge follows it, or
      // comes back along it.
      sweep = (forward ? to - from : from - to) % _twoPi;
      if (sweep < 1e-9) sweep = _twoPi;
    }
    final steps = math.max(1, (sweep / arcStep - 1e-6).ceil());
    final turn = forward ? sweep / steps : -sweep / steps;
    final out = <CadPoint3>[a];
    for (var k = 1; k < steps; k++) {
      final t = from + turn * k;
      out.add(frame.at(rx * math.cos(t), ry * math.sin(t), la.z));
    }
    out.add(closed ? a : b);
    return out;
  }

  /// Gives [into] each point where the stretch from [a] to [b] reaches
  /// furthest along an axis, once [placement] has put it in place. The chords
  /// an arc is drawn with fall a little short of it, and a part's envelope is
  /// what its stock is cut from.
  void extremes(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required _Affine placement,
    required void Function(CadPoint3) into,
  }) {
    if (rx <= 0 || ry <= 0) return;
    final la = frame.local(a);
    final from = math.atan2(la.y / ry, la.x / rx);
    var sweep = _twoPi;
    if (!closed) {
      final lb = frame.local(b);
      final to = math.atan2(lb.y / ry, lb.x / rx);
      sweep = (forward ? to - from : from - to) % _twoPi;
      if (sweep < 1e-9) sweep = _twoPi;
    }
    final x = placement.turn(frame.x);
    final y = placement.turn(frame.y);
    for (var axis = 0; axis < 3; axis++) {
      final p = rx * (axis == 0 ? x.x : (axis == 1 ? x.y : x.z));
      final q = ry * (axis == 0 ? y.x : (axis == 1 ? y.y : y.z));
      if (p * p + q * q <= 0) continue;
      final top = math.atan2(q, p);
      for (var side = 0; side < 2; side++) {
        final t = top + side * math.pi;
        final along = (forward ? t - from : from - t) % _twoPi;
        if (along > sweep) continue;
        into(
          placement.apply(frame.at(rx * math.cos(t), ry * math.sin(t), la.z)),
        );
      }
    }
  }
}

/// A curve known by points along it: a polyline, or a spline once sampled.
class _PointsCurve extends _Curve {
  _PointsCurve(this.points);

  final List<CadPoint3> points;

  @override
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  }) => trim(points, a, b, closed: closed, forward: forward);

  /// The stretch of [samples] between [a] and [b], which lie on it.
  static List<CadPoint3>? trim(
    List<CadPoint3> samples,
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
  }) {
    final n = samples.length;
    if (n < 2) return null;
    final loops = _samePoint(samples.first, samples.last);
    final from = _position(samples, a);
    final out = <CadPoint3>[a];
    void add(int k) {
      final p = samples[k];
      if (!_samePoint(out.last, p)) out.add(p);
    }

    if (closed) {
      // The whole curve, once round from the vertex.
      if (!loops) {
        return forward
            ? List<CadPoint3>.of(samples)
            : samples.reversed.toList();
      }
      if (forward) {
        for (var k = from.floor() + 1; k < n - 1; k++) {
          add(k);
        }
        for (var k = 0; k < from - 1e-9; k++) {
          add(k);
        }
      } else {
        for (var k = from.ceil() - 1; k > 0; k--) {
          add(k);
        }
        for (var k = n - 1; k > from + 1e-9; k--) {
          add(k);
        }
      }
      if (_samePoint(out.last, a) && out.length > 1) out.removeLast();
      out.add(a);
      return out;
    }

    final to = _position(samples, b);
    if ((to - from).abs() <= 1e-9) return <CadPoint3>[a, b];
    void up(double lo, double hi) {
      for (var k = lo.floor() + 1; k < hi - 1e-9; k++) {
        add(k);
      }
    }

    void down(double hi, double lo) {
      for (var k = hi.ceil() - 1; k > lo + 1e-9; k--) {
        add(k);
      }
    }

    if (forward ? to > from : to < from) {
      // The ends come in the order the file says.
      forward ? up(from, to) : down(from, to);
    } else if (loops) {
      // Through the place where a closed curve joins itself.
      if (forward) {
        for (var k = from.floor() + 1; k < n - 1; k++) {
          add(k);
        }
        for (var k = 0; k < to - 1e-9; k++) {
          add(k);
        }
      } else {
        for (var k = from.ceil() - 1; k > 0; k--) {
          add(k);
        }
        for (var k = n - 1; k > to + 1e-9; k--) {
          add(k);
        }
      }
    } else {
      // The flag says one way and the ends the other: the ends are the part.
      forward ? down(from, to) : up(from, to);
    }
    if (_samePoint(out.last, b) && out.length > 1) out.removeLast();
    out.add(b);
    return out;
  }

  /// Where along [samples] the point nearest [p] is: a sample's index plus
  /// the fraction of the way to the next.
  static double _position(List<CadPoint3> samples, CadPoint3 p) {
    var best = 0.0;
    var bestD = double.infinity;
    for (var i = 0; i + 1 < samples.length; i++) {
      final s = samples[i];
      final e = samples[i + 1] - s;
      final len2 = e.dot(e);
      var t = len2 <= 0 ? 0.0 : (p - s).dot(e) / len2;
      if (t < 0) t = 0;
      if (t > 1) t = 1;
      final q = s + e * t;
      final dx = q.x - p.x;
      final dy = q.y - p.y;
      final dz = q.z - p.z;
      final d = dx * dx + dy * dy + dz * dz;
      if (d < bestD) {
        bestD = d;
        best = i + t;
      }
    }
    return best;
  }
}

/// A B-spline curve (`B_SPLINE_CURVE_WITH_KNOTS`, rational or not, and the
/// Bézier and uniform forms that imply their knots).
class _SplineCurve extends _Curve {
  _SplineCurve(this.degree, this.control, this.knots, this.weights);

  final int degree;
  final List<CadPoint3> control;
  final List<double> knots;
  final List<double>? weights;
  final Map<int, List<CadPoint3>> _sampled = <int, List<CadPoint3>>{};

  @override
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  }) => _PointsCurve.trim(
    _sampled[spanSteps] ??= _sample(spanSteps, arcStep),
    a,
    b,
    closed: closed,
    forward: forward,
  );

  List<CadPoint3> _sample(int perSpan, double arcStep) {
    final n = control.length;
    final p = degree;
    final out = <CadPoint3>[];
    var last = -1;
    for (var k = p; k < n; k++) {
      final t0 = knots[k];
      final t1 = knots[k + 1];
      if (t1 - t0 <= 1e-12 * (1 + t0.abs() + t1.abs())) continue;
      var steps = 1;
      if (p > 1) {
        // A span that turns a long way gets the chords an arc turning as far
        // would: a single cubic can run half way round.
        const probes = 8;
        var turn = 0.0;
        var from = _at(k, t0);
        CadPoint3? heading;
        for (var s = 1; s <= probes; s++) {
          final to = _at(k, t0 + (t1 - t0) * s / probes);
          final chord = to - from;
          from = to;
          if (chord.dot(chord) <= 0) continue;
          final was = heading;
          if (was != null) {
            turn += math.atan2(was.cross(chord).length, was.dot(chord));
          }
          heading = chord;
        }
        steps = math.max(
          perSpan,
          math.min(perSpan * 6, (turn / arcStep).ceil()),
        );
      }
      for (var s = 0; s < steps; s++) {
        out.add(_at(k, t0 + (t1 - t0) * s / steps));
      }
      last = k;
    }
    if (last >= 0) out.add(_at(last, knots[last + 1]));
    return out;
  }

  /// De Boor's evaluation in knot span [k]; weighted points when rational.
  CadPoint3 _at(int k, double t) {
    final p = degree;
    final w = weights;
    final x = List<double>.filled(p + 1, 0);
    final y = List<double>.filled(p + 1, 0);
    final z = List<double>.filled(p + 1, 0);
    final h = List<double>.filled(p + 1, 1);
    for (var j = 0; j <= p; j++) {
      final c = control[j + k - p];
      final weight = w == null ? 1.0 : w[j + k - p];
      x[j] = c.x * weight;
      y[j] = c.y * weight;
      z[j] = c.z * weight;
      h[j] = weight;
    }
    for (var r = 1; r <= p; r++) {
      for (var j = p; j >= r; j--) {
        final lo = knots[j + k - p];
        final span = knots[j + 1 + k - r] - lo;
        final alpha = span.abs() < 1e-300 ? 0.0 : (t - lo) / span;
        x[j] = (1 - alpha) * x[j - 1] + alpha * x[j];
        y[j] = (1 - alpha) * y[j - 1] + alpha * y[j];
        z[j] = (1 - alpha) * z[j - 1] + alpha * z[j];
        h[j] = (1 - alpha) * h[j - 1] + alpha * h[j];
      }
    }
    final weight = h[p];
    if (weight.abs() < 1e-300) return CadPoint3(x[p], y[p], z[p]);
    return CadPoint3(x[p] / weight, y[p] / weight, z[p] / weight);
  }
}

/// The surface a face lies on, as a map between space and two parameters
/// (u, v): a face is cut into triangles flat, in (u, v), and lifted back.
abstract class _Surface {
  _Surface(this.frame);

  final _Frame frame;

  /// Whether u (v) comes back to where it started after a full turn.
  bool get wrapsU => false;
  bool get wrapsV => false;

  /// Whether the surface bends along u (v), so that a triangle wide in that
  /// direction has to be cut into facets to follow it.
  bool get bendsU => wrapsU;
  bool get bendsV => wrapsV;

  /// The whole surface as (u0, v0, u1, v1), when it is finite on its own.
  List<double>? get whole => null;

  /// Whether [normal] points the other way from the normal the file's own
  /// parameters give: a face on such a surface looks the other way too.
  bool get flipped => false;

  /// The v of the point where every u meets, on the side v rises toward when
  /// [rising]; null when the surface has no such point there.
  double? pole({required bool rising}) => null;

  /// (u, v) of [p] into [uv]. False where u means nothing: on the axis.
  bool param(CadPoint3 p, Float64List uv);

  CadPoint3 point(double u, double v);

  /// Outward, as the standard defines the surface's own normal.
  CadPoint3 normal(double u, double v);

  /// The (u, v), two numbers to a place, where the surface faces along the
  /// unit direction [d]: where it reaches furthest that way. Empty for a
  /// surface whose furthest reach is always on its boundary.
  List<double> facing(CadPoint3 d) => const <double>[];
}

class _PlaneSurface extends _Surface {
  _PlaneSurface(super.frame);

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    uv[0] = l.x;
    uv[1] = l.y;
    return true;
  }

  @override
  CadPoint3 point(double u, double v) => frame.at(u, v, 0);

  @override
  CadPoint3 normal(double u, double v) => frame.z;
}

class _CylinderSurface extends _Surface {
  _CylinderSurface(super.frame, this.radius);

  final double radius;

  @override
  bool get wrapsU => true;

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    uv[0] = math.atan2(l.y, l.x);
    uv[1] = l.z;
    return l.x * l.x + l.y * l.y > 1e-14 * radius * radius;
  }

  @override
  CadPoint3 point(double u, double v) =>
      frame.at(radius * math.cos(u), radius * math.sin(u), v);

  @override
  CadPoint3 normal(double u, double v) =>
      frame.along(math.cos(u), math.sin(u), 0);
}

/// A cone: [radius] at v = 0, widening by [slope] (the tangent of its half
/// angle) for each unit along the axis. Its apex is where the radius is 0.
class _ConeSurface extends _Surface {
  _ConeSurface(super.frame, this.radius, this.slope);

  final double radius;
  final double slope;

  @override
  bool get wrapsU => true;

  @override
  double? pole({required bool rising}) =>
      slope.abs() < 1e-12 ? null : -radius / slope;

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    uv[0] = math.atan2(l.y, l.x);
    uv[1] = l.z;
    final reach = radius.abs() + (l.z * slope).abs();
    return l.x * l.x + l.y * l.y > 1e-14 * reach * reach;
  }

  @override
  CadPoint3 point(double u, double v) {
    final r = radius + v * slope;
    return frame.at(r * math.cos(u), r * math.sin(u), v);
  }

  @override
  CadPoint3 normal(double u, double v) =>
      frame.along(math.cos(u), math.sin(u), -slope).normalized();
}

class _SphereSurface extends _Surface {
  _SphereSurface(super.frame, this.radius);

  final double radius;

  @override
  bool get wrapsU => true;

  @override
  bool get bendsV => true;

  @override
  List<double>? get whole => const <double>[
    0,
    -math.pi / 2,
    _twoPi,
    math.pi / 2,
  ];

  @override
  double? pole({required bool rising}) => rising ? math.pi / 2 : -math.pi / 2;

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    final h = math.sqrt(l.x * l.x + l.y * l.y);
    uv[0] = math.atan2(l.y, l.x);
    uv[1] = math.atan2(l.z, h);
    return h > 1e-7 * radius;
  }

  @override
  CadPoint3 point(double u, double v) {
    final r = radius * math.cos(v);
    return frame.at(r * math.cos(u), r * math.sin(u), radius * math.sin(v));
  }

  @override
  CadPoint3 normal(double u, double v) {
    final c = math.cos(v);
    return frame.along(c * math.cos(u), c * math.sin(u), math.sin(v));
  }

  @override
  List<double> facing(CadPoint3 d) {
    final x = d.dot(frame.x);
    final y = d.dot(frame.y);
    // A hair short of a pole, where u is anything and the region has an edge.
    const cap = math.pi / 2 - 1e-9;
    final v = math.atan2(d.dot(frame.z), math.sqrt(x * x + y * y));
    return <double>[math.atan2(y, x), v.clamp(-cap, cap)];
  }
}

/// A torus: a circle of radius [minor] swept round the axis at [major].
class _TorusSurface extends _Surface {
  _TorusSurface(super.frame, this.major, this.minor);

  final double major;
  final double minor;

  @override
  bool get wrapsU => true;

  @override
  bool get wrapsV => true;

  @override
  List<double>? get whole => const <double>[0, 0, _twoPi, _twoPi];

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    final h = math.sqrt(l.x * l.x + l.y * l.y);
    uv[0] = math.atan2(l.y, l.x);
    uv[1] = math.atan2(l.z, h - major);
    return h > 1e-9 * major.abs();
  }

  @override
  CadPoint3 point(double u, double v) {
    final r = major + minor * math.cos(v);
    return frame.at(r * math.cos(u), r * math.sin(u), minor * math.sin(v));
  }

  @override
  CadPoint3 normal(double u, double v) {
    final c = math.cos(v);
    return frame.along(c * math.cos(u), c * math.sin(u), math.sin(v));
  }

  @override
  List<double> facing(CadPoint3 d) {
    final x = d.dot(frame.x);
    final y = d.dot(frame.y);
    final u = math.atan2(y, x);
    final v = math.atan2(d.dot(frame.z), math.sqrt(x * x + y * y));
    // Once on the outside of the tube, once on the inside across the axis.
    return <double>[u, v, u + math.pi, math.pi - v];
  }
}

/// A torus whose tube reaches across its own axis ([major] less than [minor],
/// or negative): the part of it that faces away from the axis, which comes to
/// a point on the axis at each end. An apple with its two dimples, or a lemon.
class _SpindleSurface extends _Surface {
  _SpindleSurface(super.frame, this.major, this.minor)
    : _end = math.acos((-major / minor).clamp(-1.0, 1.0));

  final double major;
  final double minor;

  /// The v at which the tube meets the axis: the surface runs from minus
  /// this to this.
  final double _end;

  @override
  bool get wrapsU => true;

  @override
  bool get bendsV => true;

  @override
  List<double>? get whole => <double>[0, -_end, _twoPi, _end];

  @override
  double? pole({required bool rising}) => rising ? _end : -_end;

  @override
  bool param(CadPoint3 p, Float64List uv) {
    final l = frame.local(p);
    final h = math.sqrt(l.x * l.x + l.y * l.y);
    uv[0] = math.atan2(l.y, l.x);
    uv[1] = math.atan2(l.z, h - major).clamp(-_end, _end);
    return h > 1e-7 * minor;
  }

  @override
  CadPoint3 point(double u, double v) {
    final r = major + minor * math.cos(v);
    return frame.at(r * math.cos(u), r * math.sin(u), minor * math.sin(v));
  }

  @override
  CadPoint3 normal(double u, double v) {
    final c = math.cos(v);
    return frame.along(c * math.cos(u), c * math.sin(u), math.sin(v));
  }

  @override
  List<double> facing(CadPoint3 d) {
    final x = d.dot(frame.x);
    final y = d.dot(frame.y);
    // A hair short of a point on the axis, where u is anything.
    final cap = _end - 1e-9;
    final v = math.atan2(d.dot(frame.z), math.sqrt(x * x + y * y));
    return <double>[math.atan2(y, x), v.clamp(-cap, cap)];
  }
}

/// A B-spline surface (`B_SPLINE_SURFACE_WITH_KNOTS`, rational or not, and
/// the Bézier and uniform forms that imply their knots): a free-form face, a
/// blend, or a cylinder that a system chose to write this way.
///
/// Unlike a cylinder it has no formula that turns a point back into its two
/// parameters, so [param] looks for them: the nearest of a grid of points on
/// the surface, then a few steps toward the point itself.
///
/// Its parameters are restated to suit the rest of this reader. A direction
/// that closes on itself runs 0 to 2π, like the angle of any round surface;
/// an open one runs 0 to as many facet widths as it has bends to follow. And
/// a surface drawn in to a single point along one side (the tip of a cone) is
/// turned, if need be, so that the point is at an end of v, where the other
/// round surfaces have theirs; [flipped] then says its normal turned with it.
class _SplineSurface extends _Surface {
  _SplineSurface._(
    this._p,
    this._q,
    this._nu,
    this._nv,
    this._x,
    this._y,
    this._z,
    this._w,
    this._ku,
    this._kv, {
    required this.flipped,
  }) : _bu = Float64List(_p + 1),
       _bv = Float64List(_q + 1),
       _left = Float64List(math.max(_p, _q) + 2),
       _right = Float64List(math.max(_p, _q) + 2),
       super(_origin) {
    _measure();
  }

  /// [net] holds the control points, a row for each step along u; [weights]
  /// the same shape, or null. Null when the numbers do not make a surface.
  static _SplineSurface? of({
    required int degreeU,
    required int degreeV,
    required List<List<CadPoint3>> net,
    required List<List<double>>? weights,
    required List<double> knotsU,
    required List<double> knotsV,
  }) {
    final surface = _make(
      degreeU,
      degreeV,
      net,
      weights,
      knotsU,
      knotsV,
      false,
    );
    if (surface == null) return null;
    final pinched = surface._pinchLo || surface._pinchHi;
    if (!pinched || surface._poleLo || surface._poleHi) return surface;
    List<List<T>> turned<T>(List<List<T>> rows) => <List<T>>[
      for (var j = 0; j < rows.first.length; j++)
        <T>[for (var i = 0; i < rows.length; i++) rows[i][j]],
    ];
    return _make(
          degreeV,
          degreeU,
          turned(net),
          weights == null ? null : turned(weights),
          knotsV,
          knotsU,
          true,
        ) ??
        surface;
  }

  static _SplineSurface? _make(
    int p,
    int q,
    List<List<CadPoint3>> net,
    List<List<double>>? weights,
    List<double> knotsU,
    List<double> knotsV,
    bool flipped,
  ) {
    final nu = net.length;
    if (nu < 2 || p < 1 || q < 1 || p > 24 || q > 24) return null;
    final nv = net.first.length;
    if (nv < 2 || nu < p + 1 || nv < q + 1) return null;
    if (knotsU.length != nu + p + 1 || knotsV.length != nv + q + 1) return null;
    if (!(knotsU[nu] > knotsU[p]) || !(knotsV[nv] > knotsV[q])) return null;
    if (weights != null && weights.length != nu) return null;
    final x = Float64List(nu * nv);
    final y = Float64List(nu * nv);
    final z = Float64List(nu * nv);
    final w = Float64List(nu * nv);
    for (var i = 0; i < nu; i++) {
      final row = net[i];
      if (row.length != nv) return null;
      final weightRow = weights?[i];
      if (weightRow != null && weightRow.length != nv) return null;
      for (var j = 0; j < nv; j++) {
        final weight = weightRow == null ? 1.0 : weightRow[j];
        if (!(weight > 0)) return null;
        final k = i * nv + j;
        x[k] = row[j].x * weight;
        y[k] = row[j].y * weight;
        z[k] = row[j].z * weight;
        w[k] = weight;
      }
    }
    return _SplineSurface._(
      p,
      q,
      nu,
      nv,
      x,
      y,
      z,
      w,
      Float64List.fromList(knotsU),
      Float64List.fromList(knotsV),
      flipped: flipped,
    );
  }

  static const _Frame _origin = _Frame(
    CadPoint3(0, 0, 0),
    CadPoint3(1, 0, 0),
    CadPoint3(0, 1, 0),
    CadPoint3(0, 0, 1),
  );

  final int _p;
  final int _q;
  final int _nu;
  final int _nv;

  /// Control points times their weights, and the weights: row i, column j at
  /// `i * _nv + j`.
  final Float64List _x;
  final Float64List _y;
  final Float64List _z;
  final Float64List _w;
  final Float64List _ku;
  final Float64List _kv;

  @override
  final bool flipped;

  final Float64List _bu;
  final Float64List _bv;
  final Float64List _left;
  final Float64List _right;
  final Float64List _o = Float64List(3);
  final Float64List _d = Float64List(6);

  // The file's own parameter ranges, and what one unit of each is restated as.
  late final double _s0;
  late final double _s1;
  late final double _t0;
  late final double _t1;
  late final double _su;
  late final double _sv;
  late final double _near2;
  late final bool _closedU;
  late final bool _closedV;
  late final bool _curvesU;
  late final bool _curvesV;

  /// A side that is all one point: at the low (high) end of v, of u.
  late final bool _poleLo;
  late final bool _poleHi;
  late final bool _pinchLo;
  late final bool _pinchHi;
  late final CadPoint3 _poleLoAt;
  late final CadPoint3 _poleHiAt;

  Float64List? _grid;
  int _gridU = 0;
  int _gridV = 0;

  @override
  bool get wrapsU => _closedU;

  @override
  bool get wrapsV => _closedV;

  @override
  bool get bendsU => _curvesU;

  @override
  bool get bendsV => _curvesV;

  @override
  List<double>? get whole =>
      _closedU && _closedV ? const <double>[0, 0, _twoPi, _twoPi] : null;

  @override
  double? pole({required bool rising}) {
    final top = (_t1 - _t0) * _sv;
    if (_poleLo && _poleHi) return rising ? top : 0;
    if (_poleHi) return top;
    if (_poleLo) return 0;
    return null;
  }

  static int _spans(Float64List knots, int degree, int count) {
    var spans = 0;
    for (var k = degree; k < count; k++) {
      if (knots[k + 1] > knots[k]) spans++;
    }
    return spans;
  }

  void _measure() {
    _s0 = _ku[_p];
    _s1 = _ku[_nu];
    _t0 = _kv[_q];
    _t1 = _kv[_nv];
    final box = _BoundsTracker();
    for (var k = 0; k < _w.length; k++) {
      box.add(CadPoint3(_x[k] / _w[k], _y[k] / _w[k], _z[k] / _w[k]));
    }
    final b = box.bounds;
    final size = b == null
        ? 1.0
        : math.sqrt(b.sizeX * b.sizeX + b.sizeY * b.sizeY + b.sizeZ * b.sizeZ);
    final near = 1e-6 * size + 1e-12;
    _near2 = near * near;

    CadPoint3 at(double s, double t) {
      _within(s, t);
      return CadPoint3(_o[0], _o[1], _o[2]);
    }

    bool meets(CadPoint3 a, CadPoint3 c) {
      final dx = a.x - c.x;
      final dy = a.y - c.y;
      final dz = a.z - c.z;
      return dx * dx + dy * dy + dz * dz <= _near2;
    }

    const steps = <double>[0, 0.25, 0.5, 0.75, 1];
    double s(double f) => _s0 + (_s1 - _s0) * f;
    double t(double f) => _t0 + (_t1 - _t0) * f;
    _poleLoAt = at(_s0, _t0);
    _poleHiAt = at(_s0, _t1);
    final pinchLoAt = _poleLoAt;
    final pinchHiAt = at(_s1, _t0);
    _poleLo = steps.every((f) => meets(at(s(f), _t0), _poleLoAt));
    _poleHi = steps.every((f) => meets(at(s(f), _t1), _poleHiAt));
    _pinchLo = steps.every((f) => meets(at(_s0, t(f)), pinchLoAt));
    _pinchHi = steps.every((f) => meets(at(_s1, t(f)), pinchHiAt));
    // A side that is one point meets the side across only where both are.
    _closedU =
        !(_pinchLo && _pinchHi) &&
        steps.every((f) => meets(at(_s0, t(f)), at(_s1, t(f))));
    _closedV =
        !(_poleLo && _poleHi) &&
        steps.every((f) => meets(at(s(f), _t0), at(s(f), _t1)));

    final spansU = _spans(_ku, _p, _nu);
    final spansV = _spans(_kv, _q, _nv);
    _curvesU = _closedU || _p > 1 || spansU > 1;
    _curvesV = _closedV || _q > 1 || spansV > 1;
    // Six facets to each stretch of a curved direction at the finest cut,
    // one to each stretch of a straight one.
    // A surface with very many stretches one way (a thread, which goes round
    // and round) keeps them all; one with many both ways gives some up each
    // way, so that no face costs more than a few thousand triangles.
    const facet = math.pi / 12;
    var facetsU = (_p > 1 ? spansU * 6 : spansU).clamp(1, 4096);
    var facetsV = (_q > 1 ? spansV * 6 : spansV).clamp(1, 4096);
    if (facetsU > 64 && facetsV > 64 && facetsU * facetsV > 8192) {
      final less = math.sqrt(8192 / (facetsU * facetsV));
      facetsU = math.max(64, (facetsU * less).round());
      facetsV = math.max(64, (facetsV * less).round());
    }
    _su = (_closedU ? _twoPi : facetsU * facet) / (_s1 - _s0);
    _sv = (_closedV ? _twoPi : facetsV * facet) / (_t1 - _t0);
  }

  /// The knot span [t] falls in: the stretch of the curve it is on.
  static int _span(Float64List knots, int degree, int count, double t) {
    if (t >= knots[count]) {
      var k = count - 1;
      while (k > degree && knots[k] >= knots[k + 1]) {
        k--;
      }
      return k;
    }
    if (t <= knots[degree]) {
      var k = degree;
      while (k < count - 1 && knots[k + 1] <= knots[k]) {
        k++;
      }
      return k;
    }
    var lo = degree;
    var hi = count;
    while (hi - lo > 1) {
      final mid = (lo + hi) >> 1;
      if (knots[mid] <= t) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  /// The values at [t] of the degree + 1 basis functions that are not zero
  /// there, into [out]; returns the span they belong to.
  int _basis(
    Float64List knots,
    int degree,
    int count,
    double t,
    Float64List out,
  ) {
    final k = _span(knots, degree, count, t);
    out[0] = 1;
    for (var j = 1; j <= degree; j++) {
      _left[j] = t - knots[k + 1 - j];
      _right[j] = knots[k + j] - t;
      var saved = 0.0;
      for (var r = 0; r < j; r++) {
        final width = _right[r + 1] + _left[j - r];
        final share = width == 0 ? 0.0 : out[r] / width;
        out[r] = saved + _right[r + 1] * share;
        saved = _left[j - r] * share;
      }
      out[j] = saved;
    }
    return k;
  }

  static double _fold(double a, double lo, double hi, bool closed) {
    if (a >= lo && a <= hi) return a;
    if (!closed) return a < lo ? lo : hi;
    return lo + (a - lo) % (hi - lo);
  }

  /// The point at the file's own parameters ([s], [t]), into [_o]: round
  /// again past the end of a direction that closes, held at the end of one
  /// that does not.
  void _eval(double s, double t) =>
      _within(_fold(s, _s0, _s1, _closedU), _fold(t, _t0, _t1, _closedV));

  /// The point at the file's own parameters ([s], [t]).
  CadPoint3 own(double s, double t) {
    _eval(s, t);
    return CadPoint3(_o[0], _o[1], _o[2]);
  }

  /// The same for parameters already inside their ranges.
  void _within(double s, double t) {
    final ku = _basis(_ku, _p, _nu, s, _bu) - _p;
    final kv = _basis(_kv, _q, _nv, t, _bv) - _q;
    var x = 0.0;
    var y = 0.0;
    var z = 0.0;
    var w = 0.0;
    for (var a = 0; a <= _p; a++) {
      final row = (ku + a) * _nv + kv;
      final na = _bu[a];
      for (var b = 0; b <= _q; b++) {
        final c = na * _bv[b];
        x += c * _x[row + b];
        y += c * _y[row + b];
        z += c * _z[row + b];
        w += c * _w[row + b];
      }
    }
    if (w.abs() < 1e-300) w = 1;
    _o[0] = x / w;
    _o[1] = y / w;
    _o[2] = z / w;
  }

  /// How the point moves with s and with t, into [_d]: by differences, which
  /// a display needs no better than.
  void _slopes(double s, double t) {
    final hs = (_s1 - _s0) * 1e-6;
    final ht = (_t1 - _t0) * 1e-6;
    var lo = s - hs;
    var hi = s + hs;
    if (!_closedU) {
      if (lo < _s0) lo = _s0;
      if (hi > _s1) hi = _s1;
    }
    _eval(lo, t);
    final ax = _o[0];
    final ay = _o[1];
    final az = _o[2];
    _eval(hi, t);
    _d[0] = (_o[0] - ax) / (hi - lo);
    _d[1] = (_o[1] - ay) / (hi - lo);
    _d[2] = (_o[2] - az) / (hi - lo);
    lo = t - ht;
    hi = t + ht;
    if (!_closedV) {
      if (lo < _t0) lo = _t0;
      if (hi > _t1) hi = _t1;
    }
    _eval(s, lo);
    final bx = _o[0];
    final by = _o[1];
    final bz = _o[2];
    _eval(s, hi);
    _d[3] = (_o[0] - bx) / (hi - lo);
    _d[4] = (_o[1] - by) / (hi - lo);
    _d[5] = (_o[2] - bz) / (hi - lo);
  }

  Float64List _sampled() {
    final known = _grid;
    if (known != null) return known;
    // Enough places to start from that the nearest is on the right stretch:
    // a few to each, and no more than a few thousand in all.
    var wantU = (_spans(_ku, _p, _nu) * (_p + 1)).clamp(8, 1024);
    var wantV = (_spans(_kv, _q, _nv) * (_q + 1)).clamp(8, 1024);
    if (wantU > 48 && wantV > 48 && wantU * wantV > 4096) {
      final less = math.sqrt(4096 / (wantU * wantV));
      wantU = math.max(48, (wantU * less).round());
      wantV = math.max(48, (wantV * less).round());
    } else if (wantU * wantV > 8192) {
      if (wantU > wantV) {
        wantU = 8192 ~/ wantV;
      } else {
        wantV = 8192 ~/ wantU;
      }
    }
    _gridU = wantU + 1;
    _gridV = wantV + 1;
    final grid = Float64List(_gridU * _gridV * 3);
    var k = 0;
    for (var i = 0; i < _gridU; i++) {
      final s = _s0 + (_s1 - _s0) * i / (_gridU - 1);
      for (var j = 0; j < _gridV; j++) {
        _eval(s, _t0 + (_t1 - _t0) * j / (_gridV - 1));
        grid[k++] = _o[0];
        grid[k++] = _o[1];
        grid[k++] = _o[2];
      }
    }
    return _grid = grid;
  }

  @override
  bool param(CadPoint3 p, Float64List uv) {
    double gap2(CadPoint3 q) {
      final dx = p.x - q.x;
      final dy = p.y - q.y;
      final dz = p.z - q.z;
      return dx * dx + dy * dy + dz * dz;
    }

    if (_poleLo && gap2(_poleLoAt) <= _near2) {
      uv[0] = 0;
      uv[1] = 0;
      return false;
    }
    if (_poleHi && gap2(_poleHiAt) <= _near2) {
      uv[0] = 0;
      uv[1] = (_t1 - _t0) * _sv;
      return false;
    }
    final grid = _sampled();
    var best = 0;
    var bestGap = double.infinity;
    for (var k = 0, n = 0; k < grid.length; k += 3, n++) {
      final dx = grid[k] - p.x;
      final dy = grid[k + 1] - p.y;
      final dz = grid[k + 2] - p.z;
      final gap = dx * dx + dy * dy + dz * dz;
      if (gap < bestGap) {
        bestGap = gap;
        best = n;
      }
    }
    final rangeS = _s1 - _s0;
    final rangeT = _t1 - _t0;
    var s = _s0 + rangeS * (best ~/ _gridV) / (_gridU - 1);
    var t = _t0 + rangeT * (best % _gridV) / (_gridV - 1);
    // Newton's method on the distance, damped so that a direction the surface
    // does not move in (next to a point it is drawn in to) is left alone.
    for (var step = 0; step < 16; step++) {
      _eval(s, t);
      final fx = _o[0] - p.x;
      final fy = _o[1] - p.y;
      final fz = _o[2] - p.z;
      if (fx * fx + fy * fy + fz * fz <= _near2 * 1e-8) break;
      _slopes(s, t);
      final a11 = _d[0] * _d[0] + _d[1] * _d[1] + _d[2] * _d[2];
      final a12 = _d[0] * _d[3] + _d[1] * _d[4] + _d[2] * _d[5];
      final a22 = _d[3] * _d[3] + _d[4] * _d[4] + _d[5] * _d[5];
      final b1 = -(_d[0] * fx + _d[1] * fy + _d[2] * fz);
      final b2 = -(_d[3] * fx + _d[4] * fy + _d[5] * fz);
      final damp = 1e-10 * (a11 + a22) + 1e-300;
      final det = (a11 + damp) * (a22 + damp) - a12 * a12;
      if (!(det > 0)) break;
      var ds = (b1 * (a22 + damp) - b2 * a12) / det;
      var dt = ((a11 + damp) * b2 - a12 * b1) / det;
      ds = ds.clamp(-rangeS / 4, rangeS / 4);
      dt = dt.clamp(-rangeT / 4, rangeT / 4);
      s = _fold(s + ds, _s0, _s1, _closedU);
      t = _fold(t + dt, _t0, _t1, _closedV);
      if (ds.abs() <= 1e-13 * rangeS && dt.abs() <= 1e-13 * rangeT) break;
    }
    uv[0] = (s - _s0) * _su;
    uv[1] = (t - _t0) * _sv;
    return true;
  }

  @override
  CadPoint3 point(double u, double v) {
    _eval(_s0 + u / _su, _t0 + v / _sv);
    return CadPoint3(_o[0], _o[1], _o[2]);
  }

  @override
  CadPoint3 normal(double u, double v) {
    var s = _fold(_s0 + u / _su, _s0, _s1, _closedU);
    var t = _fold(_t0 + v / _sv, _t0, _t1, _closedV);
    for (var attempt = 0; attempt < 2; attempt++) {
      _slopes(s, t);
      final n = CadPoint3(
        _d[1] * _d[5] - _d[2] * _d[4],
        _d[2] * _d[3] - _d[0] * _d[5],
        _d[0] * _d[4] - _d[1] * _d[3],
      );
      final along =
          math.sqrt(_d[0] * _d[0] + _d[1] * _d[1] + _d[2] * _d[2]) *
          math.sqrt(_d[3] * _d[3] + _d[4] * _d[4] + _d[5] * _d[5]);
      if (n.length > 1e-9 * along && along > 0) return n.normalized();
      // At a point the surface is drawn in to: the normal a little way in.
      s += (s - _s0 < (_s1 - _s0) / 2 ? 1 : -1) * (_s1 - _s0) * 1e-3;
      t += (t - _t0 < (_t1 - _t0) / 2 ? 1 : -1) * (_t1 - _t0) * 1e-3;
    }
    return const CadPoint3(0, 0, 1);
  }
}

/// One boundary of a face in its surface's parameters.
///
/// On a surface that wraps, u is unrolled along the ring so that it never
/// jumps. A ring that goes all the way round does not come back to its first
/// u but to one full turn away: [windU] (or [windV]) says which way.
class _Ring {
  _Ring(this.us, this.vs, {this.windU = 0, this.windV = 0});

  List<double> us;
  List<double> vs;
  int windU;
  int windV;

  /// Whether the file marks this boundary as the face's outer one.
  bool outer = false;

  int get length => us.length;

  bool get winds => windU != 0 || windV != 0;

  /// Twice the area the ring encloses; positive when it runs anticlockwise.
  double get area2 {
    var sum = 0.0;
    final n = us.length;
    for (var i = 0; i < n; i++) {
      final j = (i + 1) % n;
      sum += us[i] * vs[j] - us[j] * vs[i];
    }
    return sum;
  }

  void reverse() {
    us = us.reversed.toList();
    vs = vs.reversed.toList();
    windU = -windU;
    windV = -windV;
  }

  /// Starts the ring at corner [at] instead. One that goes round is known
  /// only up to whole turns, so the corners now after the join are a turn on.
  void startAt(int at) {
    if (at <= 0 || at >= us.length) return;
    final du = windU * _twoPi;
    final dv = windV * _twoPi;
    us = <double>[...us.sublist(at), for (var i = 0; i < at; i++) us[i] + du];
    vs = <double>[...vs.sublist(at), for (var i = 0; i < at; i++) vs[i] + dv];
  }

  void swapAxes() {
    final keep = us;
    us = vs;
    vs = keep;
    final wind = windU;
    windU = windV;
    windV = wind;
  }

  void shift(double du, double dv) {
    if (du != 0) {
      for (var i = 0; i < us.length; i++) {
        us[i] += du;
      }
    }
    if (dv != 0) {
      for (var i = 0; i < vs.length; i++) {
        vs[i] += dv;
      }
    }
  }

  /// Drops repeated points, and any stretch the ring walks out along and
  /// straight back: a seam, which in parameters is a line with no inside.
  void tidy() {
    var span = 1.0;
    for (var i = 0; i < us.length; i++) {
      span = math.max(span, math.max(us[i].abs(), vs[i].abs()));
    }
    final eps = 1e-9 * span;
    bool same(double u0, double v0, double u1, double v1) =>
        (u0 - u1).abs() <= eps && (v0 - v1).abs() <= eps;

    final ou = <double>[];
    final ov = <double>[];
    for (var i = 0; i < us.length; i++) {
      final u = us[i];
      final v = vs[i];
      final n = ou.length;
      if (n > 0 && same(ou[n - 1], ov[n - 1], u, v)) continue;
      if (n > 1 && same(ou[n - 2], ov[n - 2], u, v)) {
        ou.removeLast();
        ov.removeLast();
        continue;
      }
      ou.add(u);
      ov.add(v);
    }
    if (!winds) {
      // The ring closes on itself, so the same holds across its join.
      while (ou.length >= 3) {
        final n = ou.length;
        if (same(ou[0], ov[0], ou[n - 1], ov[n - 1])) {
          ou.removeLast();
          ov.removeLast();
        } else if (same(ou[1], ov[1], ou[n - 1], ov[n - 1])) {
          ou.removeAt(0);
          ov.removeAt(0);
          ou.removeLast();
          ov.removeLast();
        } else if (same(ou[0], ov[0], ou[n - 2], ov[n - 2])) {
          ou.removeLast();
          ov.removeLast();
          ou.removeLast();
          ov.removeLast();
        } else {
          break;
        }
      }
    }
    us = ou;
    vs = ov;
  }

  bool contains(double u, double v) {
    var inside = false;
    final n = us.length;
    for (var i = 0, j = n - 1; i < n; j = i++) {
      if ((vs[i] > v) != (vs[j] > v) &&
          u < (us[j] - us[i]) * (v - vs[i]) / (vs[j] - vs[i]) + us[i]) {
        inside = !inside;
      }
    }
    return inside;
  }
}

/// Unrolls the angles of [a] in place so that no step is more than half a
/// turn, and says how many turns the ring makes before it meets its start.
int _unroll(List<double> a) {
  final n = a.length;
  for (var i = 1; i < n; i++) {
    a[i] += _twoPi * ((a[i - 1] - a[i]) / _twoPi).roundToDouble();
  }
  final back = a[0] + _twoPi * ((a[n - 1] - a[0]) / _twoPi).roundToDouble();
  return ((back - a[0]) / _twoPi).round();
}

/// Cuts a polygon with holes into triangles by clipping ears.
///
/// [xs], [ys] hold every ring's corners one ring after another, and [starts]
/// where each ring begins, the outline first. Returns corner indices, three
/// to a triangle, anticlockwise. A hole that cannot be joined to the outline
/// is left filled; a polygon that cannot be cut is returned as far as it got.
List<int> _triangulate(List<double> xs, List<double> ys, List<int> starts) {
  final count = xs.length;
  if (starts.isEmpty || count < 3) return const <int>[];

  // On a unit square: u may be an angle and v a length a thousand times it.
  var minX = double.infinity;
  var maxX = double.negativeInfinity;
  var minY = double.infinity;
  var maxY = double.negativeInfinity;
  for (var i = 0; i < count; i++) {
    if (xs[i] < minX) minX = xs[i];
    if (xs[i] > maxX) maxX = xs[i];
    if (ys[i] < minY) minY = ys[i];
    if (ys[i] > maxY) maxY = ys[i];
  }
  final sx = maxX > minX ? 1 / (maxX - minX) : 1.0;
  final sy = maxY > minY ? 1 / (maxY - minY) : 1.0;
  final x = Float64List(count);
  final y = Float64List(count);
  for (var i = 0; i < count; i++) {
    x[i] = (xs[i] - minX) * sx;
    y[i] = (ys[i] - minY) * sy;
  }
  const flat = 1e-14;

  double cross(int a, int b, int c) =>
      (x[b] - x[a]) * (y[c] - y[a]) - (y[b] - y[a]) * (x[c] - x[a]);
  bool same(int a, int b) =>
      (x[a] - x[b]).abs() <= 1e-12 && (y[a] - y[b]).abs() <= 1e-12;

  // A ring without repeated corners or corners on a straight run.
  List<int> ring(int r) {
    final from = starts[r];
    final to = r + 1 < starts.length ? starts[r + 1] : count;
    var cur = <int>[for (var i = from; i < to; i++) i];
    var changed = true;
    while (changed && cur.length >= 3) {
      changed = false;
      final next = <int>[];
      final m = cur.length;
      for (var i = 0; i < m; i++) {
        final b = cur[i];
        final a = next.isNotEmpty ? next.last : cur[m - 1];
        final c = cur[(i + 1) % m];
        if (same(a, b) || cross(a, b, c).abs() <= flat) {
          changed = true;
          continue;
        }
        next.add(b);
      }
      cur = next;
    }
    return cur.length >= 3 ? cur : <int>[];
  }

  double area2(List<int> r) {
    var sum = 0.0;
    for (var i = 0; i < r.length; i++) {
      final a = r[i];
      final b = r[(i + 1) % r.length];
      sum += x[a] * y[b] - x[b] * y[a];
    }
    return sum;
  }

  var poly = ring(0);
  if (poly.isEmpty) return const <int>[];
  final outline = area2(poly);
  if (outline.abs() < 1e-13) return const <int>[];
  if (outline < 0) poly = poly.reversed.toList();

  // ── holes: each joined to the outline by a cut out and back ──────────────
  if (starts.length > 1) {
    final holes = <List<int>>[];
    for (var r = 1; r < starts.length; r++) {
      var hole = ring(r);
      if (hole.isEmpty) continue;
      if (area2(hole) > 0) hole = hole.reversed.toList();
      holes.add(hole);
    }
    int rightmost(List<int> hole) {
      var best = 0;
      for (var i = 1; i < hole.length; i++) {
        if (x[hole[i]] > x[hole[best]]) best = i;
      }
      return best;
    }

    bool within(int p, int q, int r) =>
        x[r] >= math.min(x[p], x[q]) - flat &&
        x[r] <= math.max(x[p], x[q]) + flat &&
        y[r] >= math.min(y[p], y[q]) - flat &&
        y[r] <= math.max(y[p], y[q]) + flat;

    // Whether p–q and a–b meet anywhere but at a corner they share.
    bool crosses(int p, int q, int a, int b) {
      if (same(p, a) || same(p, b) || same(q, a) || same(q, b)) return false;
      final d1 = cross(p, q, a);
      final d2 = cross(p, q, b);
      final d3 = cross(a, b, p);
      final d4 = cross(a, b, q);
      if (((d1 > flat && d2 < -flat) || (d1 < -flat && d2 > flat)) &&
          ((d3 > flat && d4 < -flat) || (d3 < -flat && d4 > flat))) {
        return true;
      }
      if (d1.abs() <= flat && within(p, q, a)) return true;
      if (d2.abs() <= flat && within(p, q, b)) return true;
      if (d3.abs() <= flat && within(a, b, p)) return true;
      if (d4.abs() <= flat && within(a, b, q)) return true;
      return false;
    }

    // Whether the cut p–q meets ring r. Most of a ring's sides lie wholly to
    // one side of the cut's box, and are passed over on that alone.
    bool blocked(int p, int q, List<int> r) {
      final x0 = math.min(x[p], x[q]) - flat;
      final x1 = math.max(x[p], x[q]) + flat;
      final y0 = math.min(y[p], y[q]) - flat;
      final y1 = math.max(y[p], y[q]) + flat;
      var a = r[r.length - 1];
      for (var i = 0; i < r.length; i++) {
        final b = r[i];
        final xa = x[a];
        final xb = x[b];
        final ya = y[a];
        final yb = y[b];
        if (!((xa < x0 && xb < x0) ||
            (xa > x1 && xb > x1) ||
            (ya < y0 && yb < y0) ||
            (ya > y1 && yb > y1))) {
          if (crosses(p, q, a, b)) return true;
        }
        a = b;
      }
      return false;
    }

    holes.sort((a, b) => x[b[rightmost(b)]].compareTo(x[a[rightmost(a)]]));
    // The box each hole fills: a cut that stays clear of the box is clear of
    // the hole.
    final box = Float64List(holes.length * 4);
    for (var h = 0; h < holes.length; h++) {
      var x0 = double.infinity;
      var x1 = double.negativeInfinity;
      var y0 = double.infinity;
      var y1 = double.negativeInfinity;
      for (final v in holes[h]) {
        if (x[v] < x0) x0 = x[v];
        if (x[v] > x1) x1 = x[v];
        if (y[v] < y0) y0 = y[v];
        if (y[v] > y1) y1 = y[v];
      }
      box[h * 4] = x0;
      box[h * 4 + 1] = x1;
      box[h * 4 + 2] = y0;
      box[h * 4 + 3] = y1;
    }
    for (var h = 0; h < holes.length; h++) {
      final hole = holes[h];
      final at = rightmost(hole);
      final from = hole[at];
      final m = poly.length;
      final distance = Float64List(m);
      for (var i = 0; i < m; i++) {
        final dx = x[poly[i]] - x[from];
        final dy = y[poly[i]] - y[from];
        distance[i] = dx * dx + dy * dy;
      }
      var bridge = -1;
      // Nearest corner first; the nearest is nearly always the one.
      for (var tried = 0; tried < 256; tried++) {
        var pos = -1;
        var least = double.infinity;
        for (var i = 0; i < m; i++) {
          if (distance[i] < least) {
            least = distance[i];
            pos = i;
          }
        }
        if (pos < 0) break;
        distance[pos] = double.infinity;
        final v = poly[pos];
        if (same(v, from)) continue;
        // The cut has to leave the outline's corner into the polygon.
        final before = poly[(pos + m - 1) % m];
        final after = poly[(pos + 1) % m];
        final left = cross(before, v, from);
        final right = cross(v, after, from);
        final inside = cross(before, v, after) > flat
            ? left > flat && right > flat
            : left > flat || right > flat;
        if (!inside) continue;
        if (blocked(from, v, poly)) continue;
        final x0 = math.min(x[from], x[v]) - flat;
        final x1 = math.max(x[from], x[v]) + flat;
        final y0 = math.min(y[from], y[v]) - flat;
        final y1 = math.max(y[from], y[v]) + flat;
        var clear = true;
        for (var other = h; other < holes.length && clear; other++) {
          if (box[other * 4] > x1 ||
              box[other * 4 + 1] < x0 ||
              box[other * 4 + 2] > y1 ||
              box[other * 4 + 3] < y0) {
            continue;
          }
          if (blocked(from, v, holes[other])) clear = false;
        }
        if (!clear) continue;
        bridge = pos;
        break;
      }
      if (bridge < 0) continue;
      poly.insertAll(bridge + 1, <int>[
        for (var k = 0; k <= hole.length; k++) hole[(at + k) % hole.length],
        poly[bridge],
      ]);
    }
  }

  // ── ears ─────────────────────────────────────────────────────────────────
  final n = poly.length;
  final next = List<int>.generate(n, (i) => (i + 1) % n);
  final prev = List<int>.generate(n, (i) => (i + n - 1) % n);
  final out = <int>[];

  // The corners sorted into the cells of a square grid, so that an ear is
  // tried against the corners near it and not against every corner there is:
  // a sheet with a thousand holes would otherwise take seconds.
  final grid = n < 96 ? 1 : math.min(256, math.sqrt(n / 2).ceil());
  final head = Int32List(grid * grid)..fillRange(0, grid * grid, -1);
  final link = Int32List(n);
  final gone = Uint8List(n);
  int cell(double t) {
    final c = (t * grid).floor();
    return c < 0 ? 0 : (c >= grid ? grid - 1 : c);
  }

  for (var i = n - 1; i >= 0; i--) {
    final at = cell(y[poly[i]]) * grid + cell(x[poly[i]]);
    link[i] = head[at];
    head[at] = i;
  }

  bool isEar(int i) {
    final before = prev[i];
    final after = next[i];
    final a = poly[before];
    final b = poly[i];
    final c = poly[after];
    if (cross(a, b, c) <= flat) return false;
    final x0 = math.min(x[a], math.min(x[b], x[c])) - flat;
    final x1 = math.max(x[a], math.max(x[b], x[c])) + flat;
    final y0 = math.min(y[a], math.min(y[b], y[c])) - flat;
    final y1 = math.max(y[a], math.max(y[b], y[c])) + flat;
    final toX = cell(x1);
    final toY = cell(y1);
    for (var gy = cell(y0); gy <= toY; gy++) {
      for (var gx = cell(x0); gx <= toX; gx++) {
        for (var p = head[gy * grid + gx]; p >= 0; p = link[p]) {
          if (gone[p] != 0 || p == i || p == before || p == after) continue;
          final v = poly[p];
          if (x[v] < x0 || x[v] > x1 || y[v] < y0 || y[v] > y1) continue;
          if (same(v, a) || same(v, b) || same(v, c)) continue;
          if (cross(a, b, v) >= -flat &&
              cross(b, c, v) >= -flat &&
              cross(c, a, v) >= -flat) {
            return false;
          }
        }
      }
    }
    return true;
  }

  void cut(int i, {required bool emit}) {
    if (emit) {
      out
        ..add(poly[prev[i]])
        ..add(poly[i])
        ..add(poly[next[i]]);
    }
    gone[i] = 1;
    next[prev[i]] = next[i];
    prev[next[i]] = prev[i];
  }

  var left = n;
  var cur = 0;
  var idle = 0;
  while (left > 3) {
    if (isEar(cur)) {
      final after = next[cur];
      cut(cur, emit: true);
      left--;
      cur = next[after]; // skipping one keeps the triangles from fanning
      idle = 0;
      continue;
    }
    cur = next[cur];
    if (++idle < left) continue;
    // No ear in a whole turn: numbers too close to call. Drop a corner that
    // encloses nothing, or failing that cut the first corner that turns in.
    var pick = -1;
    var emit = false;
    var p = cur;
    for (var k = 0; k < left; k++, p = next[p]) {
      final turn = cross(poly[prev[p]], poly[p], poly[next[p]]);
      if (turn.abs() <= flat) {
        pick = p;
        emit = false;
        break;
      }
      if (pick < 0 && turn > flat) {
        pick = p;
        emit = true;
      }
    }
    if (pick < 0) break;
    final after = next[pick];
    cut(pick, emit: emit);
    left--;
    cur = after;
    idle = 0;
  }
  if (left == 3 && cross(poly[prev[cur]], poly[cur], poly[next[cur]]) > flat) {
    out
      ..add(poly[prev[cur]])
      ..add(poly[cur])
      ..add(poly[next[cur]]);
  }
  return out;
}

/// The part of the convex polygon [poly] (u0, v0, u1, v1, …) where
/// coordinate [axis] is above (or below) [bound].
List<double> _clip(List<double> poly, int axis, double bound, bool above) {
  final out = <double>[];
  final n = poly.length ~/ 2;
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    final a = poly[2 * i + axis];
    final b = poly[2 * j + axis];
    final inA = above ? a >= bound : a <= bound;
    final inB = above ? b >= bound : b <= bound;
    if (inA) {
      out
        ..add(poly[2 * i])
        ..add(poly[2 * i + 1]);
    }
    if (inA != inB) {
      final t = (bound - a) / (b - a);
      final u = poly[2 * i] + (poly[2 * j] - poly[2 * i]) * t;
      final v = poly[2 * i + 1] + (poly[2 * j + 1] - poly[2 * i + 1]) * t;
      out
        ..add(axis == 0 ? bound : u)
        ..add(axis == 1 ? bound : v);
    }
  }
  return out;
}

/// [poly] cut along every line where coordinate [axis] is a multiple of
/// [pitch]: the facets a triangle needs to follow a surface that bends.
List<List<double>> _facets(List<double> poly, int axis, double pitch) {
  var lo = double.infinity;
  var hi = double.negativeInfinity;
  for (var i = axis; i < poly.length; i += 2) {
    if (poly[i] < lo) lo = poly[i];
    if (poly[i] > hi) hi = poly[i];
  }
  final first = (lo / pitch + 1e-9).floor();
  final last = (hi / pitch - 1e-9).floor();
  if (last <= first || last - first > 2048) return <List<double>>[poly];
  final out = <List<double>>[];
  for (var k = first; k <= last; k++) {
    final piece = _clip(
      _clip(poly, axis, k * pitch, true),
      axis,
      (k + 1) * pitch,
      false,
    );
    if (piece.length >= 6) out.add(piece);
  }
  return out;
}

/// The part of its surface's parameters a face covers.
class _Region {
  _Region(
    this.outline,
    this.holes, {
    required this.swapped,
    required this.periodU,
    required this.periodV,
  });

  final _Ring outline;
  final List<_Ring> holes;

  /// Whether the rings hold (v, u) instead of (u, v).
  final bool swapped;

  /// A full turn along each of the rings' own two axes; 0 where it is open.
  final double periodU;
  final double periodV;

  static const List<double> _turns = <double>[0, 1, -1, 2, -2];
  static const List<double> _none = <double>[0];

  bool holds(double u, double v) {
    final x = swapped ? v : u;
    final y = swapped ? u : v;
    for (final i in periodU > 0 ? _turns : _none) {
      for (final j in periodV > 0 ? _turns : _none) {
        final px = x + i * periodU;
        final py = y + j * periodV;
        if (!outline.contains(px, py)) continue;
        if (holes.any((hole) => hole.contains(px, py))) continue;
        return true;
      }
    }
    return false;
  }
}

/// An edge that is a stretch of a circle or an ellipse.
class _Arc {
  _Arc(
    this.curve,
    this.a,
    this.b, {
    required this.closed,
    required this.forward,
  });

  final _ConicCurve curve;
  final CadPoint3 a;
  final CadPoint3 b;
  final bool closed;
  final bool forward;
}

/// The triangles of one face, in the file's own unit.
class _FaceMesh {
  _FaceMesh(this.points, this.normals, this.area, {this.surface, this.region});

  /// Set for a face on a surface that bulges past its own edges (a sphere, a
  /// torus), with the part of it the face covers.
  final _Surface? surface;
  final _Region? region;

  /// Three to a triangle, anticlockwise seen from outside the part.
  final List<CadPoint3> points;

  /// The surface normal at each point of a round face; null on a flat one.
  final List<CadPoint3>? normals;

  final double area;

  int get triangles => points.length ~/ 3;
}

/// What one representation of the file holds.
class _Shape {
  final List<int> faces = <int>[];
  final List<int> edges = <int>[];

  /// Loops of a faceted solid, which has corners and no edge curves.
  final List<int> polyLoops = <int>[];

  bool get isEmpty => faces.isEmpty && edges.isEmpty && polyLoops.isEmpty;
}

/// A shape where the assembly puts it, in millimetres.
class _Instance {
  _Instance(this.shape, this.placement, this.scale);

  final _Shape shape;
  final _Affine placement;
  final double scale;
}

class _Link {
  _Link(this.child, this.parent, this.placement);

  final int child;
  final int parent;
  final _Affine placement;
}

class _Loop {
  _Loop(this.points, {required this.outer});

  final List<CadPoint3> points;
  final bool outer;
}

/// Reads the boundary representation out of a STEP file.
///
/// 1. Units: the length unit of the geometry's own context (`LENGTH_UNIT`,
///    `SI_UNIT` with its prefix, `CONVERSION_BASED_UNIT` such as the inch),
///    so every figure leaves here in millimetres. A file that merely mentions
///    an inch somewhere is not thereby in inches.
/// 2. Placement: an assembly's parts are each drawn at their own origin and
///    put in place by the assembly (`ITEM_DEFINED_TRANSFORMATION` between two
///    `AXIS2_PLACEMENT_3D`, or a `MAPPED_ITEM`). The same part placed four
///    times is four parts here.
/// 3. Edges: `EDGE_CURVE` from vertex to vertex along its own curve. A line
///    is a line; a circle, an ellipse and a spline become short chords, so a
///    hole is round and a fillet curved.
/// 4. Faces: `ADVANCED_FACE`, its bounds and loops, cut into triangles on a
///    plane, a cylinder, a cone, a sphere or a torus, holes left open. A face
///    on any other surface is filled when it is flat and otherwise shown by
///    its edges alone.
///
/// A file with no edges at all (a bare list of points) still gives its points
/// and their envelope, as it did before this reader.
class _StepReader {
  _StepReader(Uint8List bytes) : _f = _StepFile(bytes);

  final _StepFile _f;

  /// How fine the curves are cut: an index into the tables below, raised for
  /// a file with so many curves that the finest would not draw smoothly.
  int _detail = 0;

  static const List<double> _arcSteps = <double>[
    math.pi / 24, // 7.5°: 48 chords to a circle
    math.pi / 12,
    math.pi / 8,
    math.pi / 6,
    math.pi / 4,
  ];
  static const List<int> _spanSteps = <int>[8, 5, 4, 3, 2];
  static const List<double> _facetSteps = <double>[
    math.pi / 12, // 15°: 24 facets round a cylinder
    math.pi / 12,
    math.pi / 8,
    math.pi / 6,
    math.pi / 4,
  ];
  static const int _maxInstances = 4096;
  static const int _maxFaceCorners = 6000;

  static const Map<String, double> _prefixes = <String, double>{
    'EXA': 1e18,
    'PETA': 1e15,
    'TERA': 1e12,
    'GIGA': 1e9,
    'MEGA': 1e6,
    'KILO': 1e3,
    'HECTO': 1e2,
    'DECA': 1e1,
    'DECI': 1e-1,
    'CENTI': 1e-2,
    'MILLI': 1e-3,
    'MICRO': 1e-6,
    'NANO': 1e-9,
    'PICO': 1e-12,
  };

  /// Millimetres in a unit a file names without saying how long it is.
  static const Map<String, double> _namedLengths = <String, double>{
    'INCH': 25.4,
    'INCHES': 25.4,
    'IN': 25.4,
    'FOOT': 304.8,
    'FEET': 304.8,
    'FT': 304.8,
    'MILLIMETRE': 1,
    'MILLIMETER': 1,
    'MM': 1,
    'CENTIMETRE': 10,
    'CENTIMETER': 10,
    'CM': 10,
    'METRE': 1000,
    'METER': 1000,
    'M': 1000,
  };

  /// What holds faces and edges, between a representation and a face.
  static const Set<String> _containers = <String>{
    'MANIFOLD_SOLID_BREP',
    'BREP_WITH_VOIDS',
    'FACETED_BREP',
    'SHELL_BASED_SURFACE_MODEL',
    'FACE_BASED_SURFACE_MODEL',
    'CLOSED_SHELL',
    'OPEN_SHELL',
    'ORIENTED_CLOSED_SHELL',
    'ORIENTED_OPEN_SHELL',
    'CONNECTED_FACE_SET',
    'ORIENTED_FACE',
    'EDGE_BASED_WIREFRAME_MODEL',
    'SHELL_BASED_WIREFRAME_MODEL',
    'CONNECTED_EDGE_SET',
    'WIRE_SHELL',
    'EDGE_LOOP',
    'ORIENTED_EDGE',
  };

  final HashMap<int, CadPoint3> _points = HashMap<int, CadPoint3>();
  final HashMap<int, List<CadPoint3>> _edges = HashMap<int, List<CadPoint3>>();
  final HashMap<int, _Arc> _arcs = HashMap<int, _Arc>();

  /// For each edge, the face it bounds, or -1 once it bounds more than one;
  /// and the edges some face runs along twice. An edge that one face alone
  /// runs along both ways is a seam: where a cylinder's surface meets itself,
  /// which is no edge of the part, and is not drawn as one.
  final HashMap<int, int> _edgeFace = HashMap<int, int>();
  final HashSet<int> _twice = HashSet<int>();

  /// For a face with more holes than can be cut out in time, how many of
  /// them are left filled.
  final HashMap<int, int> _closed = HashMap<int, int>();
  final HashMap<int, _Curve?> _curves = HashMap<int, _Curve?>();
  final HashMap<int, _Surface?> _surfaces = HashMap<int, _Surface?>();
  final HashMap<int, _FaceMesh?> _meshes = HashMap<int, _FaceMesh?>();
  final HashMap<int, double?> _contexts = HashMap<int, double?>();
  double? _fileScale;
  double? _fileAngle;

  // ── parameters ───────────────────────────────────────────────────────────

  static Object? _arg(List<Object?>? args, int i) =>
      args != null && i < args.length ? args[i] : null;

  static int? _ref(Object? value) => value is _StepRef ? value.id : null;

  static List<Object?> _list(Object? value) =>
      value is List<Object?> ? value : const <Object?>[];

  /// A number, bare or inside its type: `2.54E1` or `LENGTH_MEASURE(2.54E1)`.
  static double? _number(Object? value) {
    if (value is double) return value;
    if (value is _StepTyped && value.args.isNotEmpty) {
      final inner = value.args.first;
      if (inner is double) return inner;
    }
    return null;
  }

  /// `.T.` unless the file says `.F.`.
  static bool _flag(Object? value) =>
      !(value is _StepEnum && value.name == 'F');

  // ── units ────────────────────────────────────────────────────────────────

  /// The parameters of a `…_MEASURE_WITH_UNIT`: its value and its unit.
  static List<Object?>? _measure(_StepEntity? entity) {
    if (entity == null) return null;
    for (final part in entity.parts) {
      if (part.args.length >= 2) return part.args;
    }
    return null;
  }

  /// Millimetres in one of unit [id]; null when it is not a length.
  double? _lengthUnit(int? id, [int depth = 0]) {
    final entity = _f.entity(id);
    if (entity == null || depth > 6) return null;
    final si = entity.part('SI_UNIT');
    if (si != null) {
      final a = si.args;
      final name = a.isEmpty ? null : a.last;
      if (name is! _StepEnum || name.name != 'METRE') return null;
      final prefix = a.length >= 2 ? a[a.length - 2] : null;
      return 1000 * (prefix is _StepEnum ? (_prefixes[prefix.name] ?? 1) : 1);
    }
    final converted = entity.part('CONVERSION_BASED_UNIT');
    if (converted != null) {
      if (entity.has('PLANE_ANGLE_UNIT') || entity.has('SOLID_ANGLE_UNIT')) {
        return null;
      }
      final measure = _measure(_f.entity(_ref(_arg(converted.args, 1))));
      final value = _number(_arg(measure, 0));
      final unit = _lengthUnit(_ref(_arg(measure, 1)), depth + 1);
      if (value != null && unit != null && value > 0) return value * unit;
      final name = _arg(converted.args, 0);
      if (name is String) return _namedLengths[name.trim().toUpperCase()];
    }
    return null;
  }

  /// Radians in one of unit [id]; null when it is not a plane angle.
  double? _angleUnit(int? id, [int depth = 0]) {
    final entity = _f.entity(id);
    if (entity == null || depth > 6) return null;
    final si = entity.part('SI_UNIT');
    if (si != null) {
      final a = si.args;
      final name = a.isEmpty ? null : a.last;
      if (name is! _StepEnum || name.name != 'RADIAN') return null;
      final prefix = a.length >= 2 ? a[a.length - 2] : null;
      return prefix is _StepEnum ? (_prefixes[prefix.name] ?? 1) : 1;
    }
    final converted = entity.part('CONVERSION_BASED_UNIT');
    if (converted != null) {
      if (entity.has('LENGTH_UNIT') || entity.has('SOLID_ANGLE_UNIT')) {
        return null;
      }
      final measure = _measure(_f.entity(_ref(_arg(converted.args, 1))));
      final value = _number(_arg(measure, 0));
      final unit = _angleUnit(_ref(_arg(measure, 1)), depth + 1);
      if (value != null && unit != null && value > 0) return value * unit;
      final name = _arg(converted.args, 0);
      if (name is String && name.trim().toUpperCase().startsWith('DEG')) {
        return math.pi / 180;
      }
    }
    return null;
  }

  /// Millimetres in one length unit of geometric context [id].
  double? _contextScale(int? id) {
    if (id == null) return null;
    if (_contexts.containsKey(id)) return _contexts[id];
    double? scale;
    final units = _f.entity(id)?.part('GLOBAL_UNIT_ASSIGNED_CONTEXT')?.args;
    for (final unit in _list(_arg(units, 0))) {
      final s = _lengthUnit(_ref(unit));
      if (s != null && s > 0) {
        scale = s;
        break;
      }
    }
    _contexts[id] = scale;
    return scale;
  }

  /// The length unit of the file's first context: for geometry that names no
  /// context of its own.
  double get _defaultScale {
    final known = _fileScale;
    if (known != null) return known;
    var scale = 1.0;
    for (final id in _f.complexWith('GLOBAL_UNIT_ASSIGNED_CONTEXT')) {
      final s = _contextScale(id);
      if (s != null) {
        scale = s;
        break;
      }
    }
    return _fileScale = scale;
  }

  /// Radians in the file's plane angle unit (a cone states its half angle).
  double get _angle {
    final known = _fileAngle;
    if (known != null) return known;
    var angle = 1.0;
    outer:
    for (final id in _f.complexWith('GLOBAL_UNIT_ASSIGNED_CONTEXT')) {
      final units = _f.entity(id)?.part('GLOBAL_UNIT_ASSIGNED_CONTEXT')?.args;
      for (final unit in _list(_arg(units, 0))) {
        final a = _angleUnit(_ref(unit));
        if (a != null && a > 0) {
          angle = a;
          break outer;
        }
      }
    }
    return _fileAngle = angle;
  }

  static String _unitLabel(double scale) {
    bool near(double v) => (scale - v).abs() <= 1e-9 * v;
    if (near(1)) return 'mm';
    if (near(25.4)) return 'in→mm';
    if (near(304.8)) return 'ft→mm';
    if (near(10)) return 'cm→mm';
    if (near(1000)) return 'm→mm';
    return '×${scale.toStringAsPrecision(4)}→mm';
  }

  // ── points, directions, placements ───────────────────────────────────────

  CadPoint3? _point(int? id) {
    if (id == null) return null;
    final known = _points[id];
    if (known != null) return known;
    final c = _list(_arg(_f.entity(id)?.part('CARTESIAN_POINT')?.args, 1));
    if (c.length < 2) return null;
    final x = c[0];
    final y = c[1];
    final z = c.length > 2 ? c[2] : 0.0;
    if (x is! double || y is! double || z is! double) return null;
    return _points[id] = CadPoint3(x, y, z);
  }

  CadPoint3? _direction(int? id) {
    final c = _list(_arg(_f.entity(id)?.part('DIRECTION')?.args, 1));
    if (c.length < 2) return null;
    final x = c[0];
    final y = c[1];
    final z = c.length > 2 ? c[2] : 0.0;
    if (x is! double || y is! double || z is! double) return null;
    return CadPoint3(x, y, z);
  }

  _Frame? _frame(int? id) {
    final a = _f.entity(id)?.part('AXIS2_PLACEMENT_3D')?.args;
    final origin = _point(_ref(_arg(a, 1)));
    if (origin == null) return null;
    return _Frame.of(
      origin,
      _direction(_ref(_arg(a, 2))),
      _direction(_ref(_arg(a, 3))),
    );
  }

  CadPoint3? _vertex(int? id) =>
      _point(_ref(_arg(_f.entity(id)?.part('VERTEX_POINT')?.args, 1)));

  // ── curves and edges ─────────────────────────────────────────────────────

  _Curve? _curve(int? id, [int depth = 0]) {
    if (id == null || depth > 6) return null;
    if (_curves.containsKey(id)) return _curves[id];
    final curve = _readCurve(id, depth);
    _curves[id] = curve;
    return curve;
  }

  _Curve? _readCurve(int id, int depth) {
    final entity = _f.entity(id);
    if (entity == null) return null;
    final circle = entity.part('CIRCLE');
    if (circle != null) {
      final frame = _frame(_ref(_arg(circle.args, 1)));
      final r = _number(_arg(circle.args, 2));
      if (frame == null || r == null || r <= 0) return null;
      return _ConicCurve(frame, r, r);
    }
    final ellipse = entity.part('ELLIPSE');
    if (ellipse != null) {
      final frame = _frame(_ref(_arg(ellipse.args, 1)));
      final a = _number(_arg(ellipse.args, 2));
      final b = _number(_arg(ellipse.args, 3));
      if (frame == null || a == null || b == null || a <= 0 || b <= 0) {
        return null;
      }
      return _ConicCurve(frame, a, b);
    }
    // A curve stated through another: where two surfaces meet, or a stretch
    // of a longer curve. The edge's own vertices say which stretch.
    for (final wrapper in const <String>[
      'SURFACE_CURVE',
      'SEAM_CURVE',
      'INTERSECTION_CURVE',
      'BOUNDED_SURFACE_CURVE',
      'TRIMMED_CURVE',
    ]) {
      final part = entity.part(wrapper);
      if (part != null) return _curve(_ref(_arg(part.args, 1)), depth + 1);
    }
    final polyline = entity.part('POLYLINE');
    if (polyline != null) {
      final points = <CadPoint3>[
        for (final item in _list(_arg(polyline.args, 1))) ?_point(_ref(item)),
      ];
      return points.length >= 2 ? _PointsCurve(points) : null;
    }
    return _spline(entity);
  }

  _Curve? _spline(_StepEntity entity) {
    // Complex: B_SPLINE_CURVE(degree, (points), …) beside its knots and
    // weights. Simple: one instance, its name first.
    var base = entity.part('B_SPLINE_CURVE')?.args;
    var knotArgs = entity.part('B_SPLINE_CURVE_WITH_KNOTS')?.args;
    var kind = 'quasi';
    if (base == null) {
      for (final type in const <String>[
        'B_SPLINE_CURVE_WITH_KNOTS',
        'BEZIER_CURVE',
        'QUASI_UNIFORM_CURVE',
        'UNIFORM_CURVE',
        'RATIONAL_B_SPLINE_CURVE',
      ]) {
        final part = entity.part(type);
        if (part != null && part.args.length >= 3) {
          base = part.args;
          break;
        }
      }
      if (base == null) return null;
      knotArgs = null;
    }
    final lead = base.isNotEmpty && base.first is! double ? 1 : 0; // a name
    final degree = _number(_arg(base, lead))?.round();
    final control = <CadPoint3>[
      for (final item in _list(_arg(base, lead + 1))) ?_point(_ref(item)),
    ];
    if (degree == null || control.length < 2) return null;

    List<Object?> multiplicities = const <Object?>[];
    List<Object?> values = const <Object?>[];
    if (knotArgs != null) {
      multiplicities = _list(_arg(knotArgs, 0));
      values = _list(_arg(knotArgs, 1));
      kind = 'knots';
    } else if (entity.type == 'B_SPLINE_CURVE_WITH_KNOTS') {
      multiplicities = _list(_arg(base, lead + 5));
      values = _list(_arg(base, lead + 6));
      kind = 'knots';
    } else if (entity.has('BEZIER_CURVE')) {
      kind = 'bezier';
    } else if (entity.has('UNIFORM_CURVE')) {
      kind = 'uniform';
    }

    final n = control.length;
    final p = degree;
    final knots = _knotVector(kind, n, p, multiplicities, values);
    // Knots this reader cannot make sense of: the control points still run
    // along the curve, which is better than a straight line across it.
    if (knots == null) return _PointsCurve(control);

    List<double>? weights;
    final rational = entity.part('RATIONAL_B_SPLINE_CURVE')?.args;
    if (rational != null) {
      final raw = _list(rational.isEmpty ? null : rational.last);
      if (raw.length == n && raw.every((w) => w is double && w > 0)) {
        weights = <double>[for (final w in raw) w as double];
      }
    }
    return _SplineCurve(p, control, knots, weights);
  }

  /// The knots of a spline of [n] control points and degree [p]: as the file
  /// lists them (each value and how many times it repeats), or as its kind
  /// implies them. Null when they do not fit the spline.
  static List<double>? _knotVector(
    String kind,
    int n,
    int p,
    List<Object?> multiplicities,
    List<Object?> values,
  ) {
    if (p < 1 || n < p + 1) return null;
    List<double>? knots;
    switch (kind) {
      case 'knots':
        final expanded = <double>[];
        if (multiplicities.length == values.length) {
          for (var i = 0; i < values.length; i++) {
            final value = values[i];
            final times = multiplicities[i];
            if (value is! double || times is! double) continue;
            // No knot is repeated more often than there are knots in all. A
            // damaged count is not taken at its word: a file must not be
            // able to ask for a list of a thousand million numbers.
            if (!(times >= 0 && times <= n + p + 1)) return null;
            for (var k = times.round(); k > 0; k--) {
              expanded.add(value);
            }
            if (expanded.length > n + p + 1) return null;
          }
        }
        if (expanded.length == n + p + 1) knots = expanded;
      case 'bezier':
        if ((n - 1) % p == 0) {
          final pieces = (n - 1) ~/ p;
          knots = <double>[
            for (var k = 0; k <= p; k++) 0,
            for (var piece = 1; piece < pieces; piece++)
              for (var k = 0; k < p; k++) piece.toDouble(),
            for (var k = 0; k <= p; k++) pieces.toDouble(),
          ];
        }
      case 'uniform':
        knots = <double>[
          for (var i = 0; i < n + p + 1; i++) (i - p).toDouble(),
        ];
      default:
        knots = <double>[
          for (var k = 0; k <= p; k++) 0,
          for (var i = 1; i < n - p; i++) i.toDouble(),
          for (var k = 0; k <= p; k++) (n - p).toDouble(),
        ];
    }
    if (knots == null) return null;
    for (var i = 1; i < knots.length; i++) {
      if (knots[i] < knots[i - 1]) return null;
    }
    return knots;
  }

  /// The points of edge [id] from its first vertex to its second.
  List<CadPoint3> _edgePoints(int id) => _edges[id] ??= _readEdge(id);

  List<CadPoint3> _readEdge(int id) {
    final a = _f.entity(id)?.part('EDGE_CURVE')?.args;
    if (a == null) return const <CadPoint3>[];
    final v1 = _ref(_arg(a, 1));
    final v2 = _ref(_arg(a, 2));
    final p1 = _vertex(v1);
    final p2 = _vertex(v2);
    if (p1 == null || p2 == null) return const <CadPoint3>[];
    final closed =
        v1 == v2 ||
        (p1 - p2).length <= 1e-7 * (1 + math.max(p1.length, p2.length));
    return _edgeAlong(
      id,
      _curve(_ref(_arg(a, 3))),
      p1,
      p2,
      closed: closed,
      forward: _flag(_arg(a, 4)),
    );
  }

  /// Edge [id] as points from [p1] to [p2] along [curve]: the way the curve
  /// itself runs when [forward], once round when [closed].
  List<CadPoint3> _edgeAlong(
    int id,
    _Curve? curve,
    CadPoint3 p1,
    CadPoint3 p2, {
    required bool closed,
    required bool forward,
  }) {
    if (curve is _ConicCurve) {
      _arcs[id] = _Arc(curve, p1, p2, closed: closed, forward: forward);
    }
    final points = curve?.between(
      p1,
      p2,
      closed: closed,
      forward: forward,
      arcStep: _arcSteps[_detail],
      spanSteps: _spanSteps[_detail],
    );
    if (points != null && points.length >= 2) return points;
    return closed ? <CadPoint3>[p1] : <CadPoint3>[p1, p2];
  }

  /// The corners of loop [id], once round, in the loop's own direction.
  /// Null when an edge of it cannot be read.
  List<CadPoint3>? _loopPoints(int? id) {
    final entity = _f.entity(id);
    if (entity == null) return null;
    final poly = entity.part('POLY_LOOP');
    if (poly != null) {
      return <CadPoint3>[
        for (final item in _list(_arg(poly.args, 1))) ?_point(_ref(item)),
      ];
    }
    if (entity.has('VERTEX_LOOP')) return const <CadPoint3>[];
    final loop = entity.part('EDGE_LOOP');
    if (loop == null) return null;
    final out = <CadPoint3>[];
    for (final item in _list(_arg(loop.args, 1))) {
      final oriented = _f.entity(_ref(item))?.part('ORIENTED_EDGE')?.args;
      final edge = _ref(_arg(oriented, 3));
      if (edge == null) return null;
      final points = _edgePoints(edge);
      if (points.isEmpty) return null;
      final forward = _flag(_arg(oriented, 4));
      final n = points.length;
      for (var i = 0; i < n; i++) {
        final p = forward ? points[i] : points[n - 1 - i];
        if (out.isEmpty || !_samePoint(out.last, p)) out.add(p);
      }
    }
    while (out.length > 1 && _samePoint(out.first, out.last)) {
      out.removeLast();
    }
    return out;
  }

  // ── surfaces and faces ───────────────────────────────────────────────────

  _Surface? _surface(int? id, [int depth = 0]) {
    if (id == null) return null;
    if (_surfaces.containsKey(id)) return _surfaces[id];
    return _surfaces[id] = _readSurface(id, depth);
  }

  _Surface? _readSurface(int id, int depth) {
    final entity = _f.entity(id);
    if (entity == null) return null;
    final a = entity.args;
    switch (entity.type) {
      case 'PLANE' ||
          'CYLINDRICAL_SURFACE' ||
          'CONICAL_SURFACE' ||
          'SPHERICAL_SURFACE' ||
          'TOROIDAL_SURFACE':
        final frame = _frame(_ref(_arg(a, 1)));
        if (frame == null) return null;
        final r = _number(_arg(a, 2));
        switch (entity.type) {
          case 'PLANE':
            return _PlaneSurface(frame);
          case 'CYLINDRICAL_SURFACE':
            return r != null && r > 0 ? _CylinderSurface(frame, r) : null;
          case 'CONICAL_SURFACE':
            final half = _number(_arg(a, 3));
            if (r == null || half == null || r < 0) return null;
            final slope = math.tan(half * _angle);
            return slope.isFinite ? _ConeSurface(frame, r, slope) : null;
          case 'SPHERICAL_SURFACE':
            return r != null && r > 0 ? _SphereSurface(frame, r) : null;
          default:
            final minor = _number(_arg(a, 3));
            if (r == null || minor == null || minor <= 0 || r <= minor) {
              return null;
            }
            return _TorusSurface(frame, r, minor);
        }
      // A stretch of another surface: the face's own edges say which.
      case 'RECTANGULAR_TRIMMED_SURFACE' || 'CURVE_BOUNDED_SURFACE':
        return depth > 4 ? null : _surface(_ref(_arg(a, 1)), depth + 1);
    }
    return _splineSurface(entity);
  }

  _Surface? _splineSurface(_StepEntity entity) {
    // Complex: B_SPLINE_SURFACE(degrees, ((points)), …) beside its knots and
    // weights. Simple: one instance, its name first.
    var base = entity.part('B_SPLINE_SURFACE')?.args;
    var knotArgs = entity.part('B_SPLINE_SURFACE_WITH_KNOTS')?.args;
    if (base == null) {
      for (final type in const <String>[
        'B_SPLINE_SURFACE_WITH_KNOTS',
        'BEZIER_SURFACE',
        'QUASI_UNIFORM_SURFACE',
        'UNIFORM_SURFACE',
        'RATIONAL_B_SPLINE_SURFACE',
      ]) {
        final part = entity.part(type);
        if (part != null && part.args.length >= 4) {
          base = part.args;
          break;
        }
      }
      if (base == null) return null;
      knotArgs = null;
    }
    final lead = base.isNotEmpty && base.first is! double ? 1 : 0; // a name
    final degreeU = _number(_arg(base, lead))?.round();
    final degreeV = _number(_arg(base, lead + 1))?.round();
    if (degreeU == null || degreeV == null) return null;
    final net = <List<CadPoint3>>[];
    for (final row in _list(_arg(base, lead + 2))) {
      final points = <CadPoint3>[];
      for (final item in _list(row)) {
        final point = _point(_ref(item));
        if (point == null) return null;
        points.add(point);
      }
      net.add(points);
    }
    if (net.length < 2 || net.first.length < 2) return null;

    var kind = 'quasi';
    var multiplicitiesU = const <Object?>[];
    var multiplicitiesV = const <Object?>[];
    var valuesU = const <Object?>[];
    var valuesV = const <Object?>[];
    if (knotArgs != null || entity.type == 'B_SPLINE_SURFACE_WITH_KNOTS') {
      final from = knotArgs ?? base;
      final at = knotArgs != null ? 0 : lead + 7;
      multiplicitiesU = _list(_arg(from, at));
      multiplicitiesV = _list(_arg(from, at + 1));
      valuesU = _list(_arg(from, at + 2));
      valuesV = _list(_arg(from, at + 3));
      kind = 'knots';
    } else if (entity.has('BEZIER_SURFACE')) {
      kind = 'bezier';
    } else if (entity.has('UNIFORM_SURFACE')) {
      kind = 'uniform';
    }
    final knotsU = _knotVector(
      kind,
      net.length,
      degreeU,
      multiplicitiesU,
      valuesU,
    );
    final knotsV = _knotVector(
      kind,
      net.first.length,
      degreeV,
      multiplicitiesV,
      valuesV,
    );
    if (knotsU == null || knotsV == null) return null;

    List<List<double>>? weights;
    final rational = entity.part('RATIONAL_B_SPLINE_SURFACE')?.args;
    if (rational != null && rational.isNotEmpty) {
      final rows = <List<double>>[];
      for (final row in _list(rational.last)) {
        final cells = _list(row);
        if (!cells.every((w) => w is double && w > 0)) return null;
        rows.add(<double>[for (final w in cells) w as double]);
      }
      weights = rows;
    }
    return _SplineSurface.of(
      degreeU: degreeU,
      degreeV: degreeV,
      net: net,
      weights: weights,
      knotsU: knotsU,
      knotsV: knotsV,
    );
  }

  /// A curve as a spline, whatever the file wrote it as: what sweeping it
  /// into a surface needs. Null for a straight line, which has no ends of its
  /// own, and for a curve this reader does not know.
  _SplineCurve? _profile(int? id) {
    final curve = _curve(id);
    if (curve is _SplineCurve) return curve;
    if (curve is _ConicCurve) {
      // A whole circle or ellipse as four quarter arcs.
      const w = 0.7071067811865476;
      const cos = <double>[1, 1, 0, -1, -1, -1, 0, 1, 1];
      const sin = <double>[0, 1, 1, 1, 0, -1, -1, -1, 0];
      return _SplineCurve(
        2,
        <CadPoint3>[
          for (var i = 0; i < 9; i++)
            curve.frame.at(curve.rx * cos[i], curve.ry * sin[i], 0),
        ],
        const <double>[0, 0, 0, 0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1, 1, 1],
        const <double>[1, w, 1, w, 1, w, 1, w, 1],
      );
    }
    if (curve is _PointsCurve && curve.points.length >= 2) {
      final n = curve.points.length;
      return _SplineCurve(1, curve.points, <double>[
        0,
        for (var i = 0; i < n; i++) i.toDouble(),
        n - 1.0,
      ], null);
    }
    return null;
  }

  /// A surface made by moving a curve: straight along a direction
  /// (`SURFACE_OF_LINEAR_EXTRUSION`) or round an axis
  /// (`SURFACE_OF_REVOLUTION`), written out as the spline surface it is.
  /// Such a surface has no ends along a straight sweep, so it is made as long
  /// as the face on it, whose boundary is [loops].
  _Surface? _sweptSurface(int? id, List<_Loop> loops) {
    final entity = _f.entity(id);
    if (entity == null || loops.isEmpty) return null;
    final a = entity.args;
    switch (entity.type) {
      case 'SURFACE_OF_LINEAR_EXTRUSION':
        final profile = _profile(_ref(_arg(a, 1)));
        final along = _direction(
          _ref(_arg(_f.entity(_ref(_arg(a, 2)))?.part('VECTOR')?.args, 1)),
        );
        if (profile == null || along == null || along.length < 1e-12) {
          return null;
        }
        return _extruded(profile, along, loops);
      case 'SURFACE_OF_REVOLUTION':
        final axis = _f.entity(_ref(_arg(a, 2)))?.part('AXIS1_PLACEMENT')?.args;
        final origin = _point(_ref(_arg(axis, 1)));
        final turn =
            _direction(_ref(_arg(axis, 2))) ?? const CadPoint3(0, 0, 1);
        if (origin == null || turn.length < 1e-12) return null;
        final z = turn.normalized();
        var profile = _profile(_ref(_arg(a, 1)));
        if (profile == null) {
          final line = _f.entity(_ref(_arg(a, 1)))?.part('LINE')?.args;
          final start = _point(_ref(_arg(line, 1)));
          final way = _direction(
            _ref(_arg(_f.entity(_ref(_arg(line, 2)))?.part('VECTOR')?.args, 1)),
          );
          if (start == null || way == null || way.length < 1e-12) return null;
          profile = _lineProfile(start, way, origin, z, loops);
          if (profile == null) return null;
        }
        return _revolved(profile, origin, z);
    }
    return null;
  }

  /// [profile] moved straight along [along]: as long as the face on it,
  /// whose boundary is [loops], since such a surface has no ends of its own.
  _Surface? _extruded(
    _SplineCurve profile,
    CadPoint3 along,
    List<_Loop> loops,
  ) {
    final d = along.normalized();
    // How far the face reaches along the sweep, measured from the curve.
    var faceLo = double.infinity;
    var faceHi = double.negativeInfinity;
    for (final loop in loops) {
      for (final p in loop.points) {
        final h = p.dot(d);
        if (h < faceLo) faceLo = h;
        if (h > faceHi) faceHi = h;
      }
    }
    var curveLo = double.infinity;
    var curveHi = double.negativeInfinity;
    for (final q in profile.control) {
      final h = q.dot(d);
      if (h < curveLo) curveLo = h;
      if (h > curveHi) curveHi = h;
    }
    final pad = 1e-9 * (1 + (faceHi - faceLo).abs());
    final lo = faceLo - curveHi - pad;
    final hi = faceHi - curveLo + pad;
    if (!(hi - lo > 1e-9)) return null;
    final weights = profile.weights;
    return _SplineSurface.of(
      degreeU: profile.degree,
      degreeV: 1,
      net: <List<CadPoint3>>[
        for (final q in profile.control) <CadPoint3>[q + d * lo, q + d * hi],
      ],
      weights: weights == null
          ? null
          : <List<double>>[
              for (final w in weights) <double>[w, w],
            ],
      knotsU: profile.knots,
      knotsV: const <double>[0, 0, 1, 1],
    );
  }

  /// A straight line turned round an axis (a cone, a cylinder) has no ends of
  /// its own either: as much of the line from [start] along [way] as the face
  /// bounded by [loops] is tall, measured along the axis [z] through [origin].
  _SplineCurve? _lineProfile(
    CadPoint3 start,
    CadPoint3 way,
    CadPoint3 origin,
    CadPoint3 z,
    List<_Loop> loops,
  ) {
    final w = way.normalized();
    final rise = w.dot(z);
    // Flat to the axis it sweeps a plane, which needs no surface.
    if (rise.abs() < 1e-9) return null;
    final base = (start - origin).dot(z);
    var lo = double.infinity;
    var hi = double.negativeInfinity;
    for (final loop in loops) {
      for (final p in loop.points) {
        final t = ((p - origin).dot(z) - base) / rise;
        if (t < lo) lo = t;
        if (t > hi) hi = t;
      }
    }
    if (!(hi - lo > 1e-12)) return null;
    return _SplineCurve(
      1,
      <CadPoint3>[start + w * lo, start + w * hi],
      const <double>[0, 0, 1, 1],
      null,
    );
  }

  /// [profile] turned once round the axis [z] through [origin]: u is the
  /// angle, v runs along the profile.
  _Surface? _revolved(_SplineCurve profile, CadPoint3 origin, CadPoint3 z) {
    // Each point of the curve goes round the axis in four quarter arcs.
    const w = 0.7071067811865476;
    const cos = <double>[1, 1, 0, -1, -1, -1, 0, 1, 1];
    const sin = <double>[0, 1, 1, 1, 0, -1, -1, -1, 0];
    final weights = profile.weights;
    final net = <List<CadPoint3>>[for (var i = 0; i < 9; i++) <CadPoint3>[]];
    final netWeights = <List<double>>[for (var i = 0; i < 9; i++) <double>[]];
    for (var j = 0; j < profile.control.length; j++) {
      final q = profile.control[j];
      final foot = origin + z * (q - origin).dot(z);
      final out = q - foot;
      final r = out.length;
      final x = r < 1e-12 ? const CadPoint3(0, 0, 0) : out * (1 / r);
      final y = z.cross(x);
      for (var i = 0; i < 9; i++) {
        net[i].add(foot + x * (r * cos[i]) + y * (r * sin[i]));
        netWeights[i].add(
          (weights == null ? 1.0 : weights[j]) * (i.isOdd ? w : 1),
        );
      }
    }
    return _SplineSurface.of(
      degreeU: 2,
      degreeV: profile.degree,
      net: net,
      weights: netWeights,
      knotsU: const <double>[
        0, 0, 0, 0.25, 0.25, 0.5, 0.5, 0.75, 0.75, 1, 1, 1, //
      ],
      knotsV: profile.knots,
    );
  }

  _FaceMesh? _faceMesh(int id) {
    if (_meshes.containsKey(id)) return _meshes[id];
    _FaceMesh? mesh;
    try {
      mesh = _readFace(id);
    } on Object {
      // One face this reader cannot cut is one face shown by its edges.
      mesh = null;
    }
    return _meshes[id] = mesh;
  }

  _FaceMesh? _readFace(int id) {
    final entity = _f.entity(id);
    final a =
        (entity?.part('ADVANCED_FACE') ?? entity?.part('FACE_SURFACE'))?.args;
    if (a == null) return null;
    final loops = <_Loop>[];
    var corners = 0;
    for (final item in _list(_arg(a, 1))) {
      final bound = _f.entity(_ref(item));
      if (bound == null) return null;
      final outer = bound.part('FACE_OUTER_BOUND');
      final part = outer ?? bound.part('FACE_BOUND');
      if (part == null) return null;
      final points = _loopPoints(_ref(_arg(part.args, 1)));
      if (points == null) return null;
      if (points.length < 3) continue; // a single vertex, or nothing round
      corners += points.length;
      loops.add(
        _Loop(
          _flag(_arg(part.args, 2)) ? points : points.reversed.toList(),
          outer: outer != null,
        ),
      );
    }
    return _faceOn(id, loops, corners, _ref(_arg(a, 2)), _flag(_arg(a, 3)));
  }

  /// The triangles of face [id], whose boundary is [loops] with [corners]
  /// corners in all, on surface [surfaceId]; [same] when the face looks the
  /// way the surface's own normal does.
  _FaceMesh? _faceOn(
    int id,
    List<_Loop> loops,
    int corners,
    int? surfaceId,
    bool same,
  ) {
    // A hole costs its corners and two triangles more.
    if (corners + 2 * (loops.length - 1) > _maxFaceCorners &&
        loops.length > 1) {
      corners = _lighten(id, loops, corners);
    }
    if (corners > _maxFaceCorners) return null;
    final surface = _surface(surfaceId) ?? _sweptSurface(surfaceId, loops);
    if (surface == null) return _flatMesh(loops);
    final mesh = _mesh(surface, loops, same != surface.flipped);
    // A face whose holes were left filled covers more than its loops say.
    if (mesh != null && ((_closed[id] ?? 0) > 0 || _fits(mesh, loops))) {
      return mesh;
    }
    // A ball has no axis of its own. One whose loops pass by the ends of the
    // axis it was written with is meshed about another.
    if (surface is! _SphereSurface) return null;
    final turned = _turnedBall(surface, loops);
    if (turned == null) return null;
    final again = _mesh(turned, loops, same != surface.flipped);
    return again != null && _fits(again, loops) ? again : null;
  }

  /// [ball] about the axis that keeps both its ends farthest from [loops], or
  /// null when the axis it has is already as good as any.
  static _SphereSurface? _turnedBall(_SphereSurface ball, List<_Loop> loops) {
    final centre = ball.frame.o;
    final towards = <CadPoint3>[];
    for (final loop in loops) {
      final step = math.max(1, loop.points.length ~/ 64);
      for (var i = 0; i < loop.points.length; i += step) {
        final d = loop.points[i] - centre;
        if (d.length > 1e-12) towards.add(d.normalized());
      }
    }
    if (towards.isEmpty) return null;
    double near(CadPoint3 axis) {
      var worst = 0.0;
      for (final d in towards) {
        final along = d.dot(axis).abs();
        if (along > worst) worst = along;
      }
      return worst;
    }

    final now = near(ball.frame.z);
    var best = now;
    CadPoint3? axis;
    for (final c in _ballAxes) {
      final a = c.normalized();
      final n = near(a);
      if (n < best) {
        best = n;
        axis = a;
      }
    }
    // Worth turning only when the ends get clearly farther from the loops.
    if (axis == null ||
        math.acos(best.clamp(0, 1)) < math.acos(now.clamp(0, 1)) + 0.05) {
      return null;
    }
    return _SphereSurface(_Frame.of(centre, axis, null), ball.radius);
  }

  /// Axes to try a ball about: through the faces, edges and corners of a cube.
  static const List<CadPoint3> _ballAxes = <CadPoint3>[
    CadPoint3(1, 0, 0),
    CadPoint3(0, 1, 0),
    CadPoint3(0, 0, 1),
    CadPoint3(1, 1, 0),
    CadPoint3(1, -1, 0),
    CadPoint3(1, 0, 1),
    CadPoint3(1, 0, -1),
    CadPoint3(0, 1, 1),
    CadPoint3(0, 1, -1),
    CadPoint3(1, 1, 1),
    CadPoint3(1, 1, -1),
    CadPoint3(1, -1, 1),
    CadPoint3(-1, 1, 1),
  ];

  /// Whether [mesh] covers what [loops] go round. The area of a piece of any
  /// surface, taken as a vector, is half the sum of r × dr round its
  /// boundary; a mesh on the wrong side of a loop, or folded over itself
  /// where the surface comes to a point, does not add up to that, and is
  /// better left out: the face then shows by its edges.
  ///
  /// The loops are chords and the mesh follows the surface between them, so
  /// the two differ by the slivers between each chord and its arc, which on a
  /// narrow face (a chamfer round a wide hole) is much of the face: that much
  /// is allowed for.
  static bool _fits(_FaceMesh mesh, List<_Loop> loops) {
    var lx = 0.0;
    var ly = 0.0;
    var lz = 0.0;
    var slivers = 0.0;
    for (final loop in loops) {
      final p = loop.points;
      for (var i = 0; i < p.length; i++) {
        final a = p[i];
        final b = p[i + 1 == p.length ? 0 : i + 1];
        lx += a.y * b.z - a.z * b.y;
        ly += a.z * b.x - a.x * b.z;
        lz += a.x * b.y - a.y * b.x;
        final cx = b.x - a.x;
        final cy = b.y - a.y;
        final cz = b.z - a.z;
        // Two thirds of a chord times how far its arc bows, for an arc of
        // the widest step a curve is ever cut in.
        slivers += 0.07 * (cx * cx + cy * cy + cz * cz);
      }
    }
    var mx = 0.0;
    var my = 0.0;
    var mz = 0.0;
    final t = mesh.points;
    for (var i = 0; i + 2 < t.length; i += 3) {
      final a = t[i];
      final ux = t[i + 1].x - a.x;
      final uy = t[i + 1].y - a.y;
      final uz = t[i + 1].z - a.z;
      final vx = t[i + 2].x - a.x;
      final vy = t[i + 2].y - a.y;
      final vz = t[i + 2].z - a.z;
      mx += uy * vz - uz * vy;
      my += uz * vx - ux * vz;
      mz += ux * vy - uy * vx;
    }
    final dx = (mx - lx) / 2;
    final dy = (my - ly) / 2;
    final dz = (mz - lz) / 2;
    final loop = math.sqrt(lx * lx + ly * ly + lz * lz) / 2;
    final slack = 0.15 * math.max(mesh.area, loop) + slivers;
    return dx * dx + dy * dy + dz * dz <= slack * slack;
  }

  /// Cuts a face with hundreds of holes down to what can be filled in the
  /// time a preview has, and returns the corners it is left with.
  ///
  /// First every hole is given fewer corners. If that is not enough, the
  /// smallest holes are left filled: all holes of the size that has to go
  /// together, since a sheet with every other hole open would look like a
  /// fault. The edges are untouched, so each hole still shows, round, as its
  /// outline.
  int _lighten(int face, List<_Loop> loops, int corners) {
    final extent = Float64List(loops.length);
    var outline = 0;
    for (var i = 0; i < loops.length; i++) {
      final box = _BoundsTracker();
      loops[i].points.forEach(box.add);
      final b = box.bounds;
      extent[i] = b == null
          ? 0
          : math.sqrt(
              b.sizeX * b.sizeX + b.sizeY * b.sizeY + b.sizeZ * b.sizeZ,
            );
      if (extent[i] > extent[outline]) outline = i;
    }
    final fixed = loops[outline].points.length;
    final holes = loops.length - 1;
    final step =
        ((corners - fixed) / math.max(_maxFaceCorners - fixed - 2 * holes, 1))
            .ceil();
    var total = 2 * holes;
    for (var i = 0; i < loops.length; i++) {
      final loop = loops[i];
      final n = loop.points.length;
      final keep = math.max(4, n ~/ step);
      if (i != outline && keep < n) {
        loops[i] = _Loop(<CadPoint3>[
          for (var k = 0; k < keep; k++) loop.points[k * n ~/ keep],
        ], outer: loop.outer);
      }
      total += loops[i].points.length;
    }
    if (total <= _maxFaceCorners) return total;

    final order = <int>[
      for (var i = 0; i < loops.length; i++)
        if (i != outline) i,
    ]..sort((a, b) => extent[b].compareTo(extent[a]));
    var kept = fixed;
    var cut = 0;
    while (cut < order.length &&
        kept + loops[order[cut]].points.length + 2 <= _maxFaceCorners) {
      kept += loops[order[cut]].points.length + 2;
      cut++;
    }
    if (cut < order.length) {
      final size = extent[order[cut]] * (1 + 1e-6);
      while (cut > 0 && extent[order[cut - 1]] <= size) {
        cut--;
      }
    }
    final stay = HashSet<int>.of(order.take(cut))..add(outline);
    final left = <_Loop>[
      for (var i = 0; i < loops.length; i++)
        if (stay.contains(i)) loops[i],
    ];
    _closed[face] = loops.length - left.length;
    loops
      ..clear()
      ..addAll(left);
    total = 0;
    for (final loop in loops) {
      total += loop.points.length;
    }
    return total;
  }

  /// A face on a surface this reader has no formula for, when its boundary
  /// happens to lie in one plane: a flat face all the same.
  _FaceMesh? _flatMesh(List<_Loop> loops) {
    if (loops.isEmpty) return null;
    // Newell's normal of the widest loop: the way its corners turn.
    _Loop? widest;
    var widestArea = 0.0;
    CadPoint3 normal = const CadPoint3(0, 0, 1);
    for (final loop in loops) {
      var nx = 0.0;
      var ny = 0.0;
      var nz = 0.0;
      final pts = loop.points;
      for (var i = 0; i < pts.length; i++) {
        final p = pts[i];
        final q = pts[(i + 1) % pts.length];
        nx += (p.y - q.y) * (p.z + q.z);
        ny += (p.z - q.z) * (p.x + q.x);
        nz += (p.x - q.x) * (p.y + q.y);
      }
      final area = math.sqrt(nx * nx + ny * ny + nz * nz);
      if (area > widestArea &&
          (loop.outer || widest == null || !widest.outer)) {
        widestArea = area;
        widest = loop;
        normal = CadPoint3(nx, ny, nz);
      }
    }
    if (widest == null || widestArea <= 0) return null;
    final frame = _Frame.of(widest.points.first, normal, null);
    var reach = 0.0;
    var off = 0.0;
    for (final loop in loops) {
      for (final p in loop.points) {
        final l = frame.local(p);
        reach = math.max(reach, math.max(l.x.abs(), l.y.abs()));
        off = math.max(off, l.z.abs());
      }
    }
    if (off > 1e-6 * reach) return null;
    // The standard runs an outer loop anticlockwise about the face's own
    // normal, so the normal found from it already points out of the part.
    return _mesh(_PlaneSurface(frame), loops, true);
  }

  /// One boundary in the parameters of [surface].
  _Ring? _ringOn(_Surface surface, List<CadPoint3> points) {
    final n = points.length;
    final us = List<double>.filled(n, 0);
    final vs = List<double>.filled(n, 0);
    final defined = List<bool>.filled(n, true);
    final uv = Float64List(2);
    var poles = 0;
    for (var i = 0; i < n; i++) {
      defined[i] = surface.param(points[i], uv);
      us[i] = uv[0];
      vs[i] = uv[1];
      if (!defined[i]) poles++;
    }
    if (poles == n) return null;
    if (poles == 0 || surface.wrapsV) {
      final windU = surface.wrapsU ? _unroll(us) : 0;
      final windV = surface.wrapsV ? _unroll(vs) : 0;
      return _Ring(us, vs, windU: windU, windV: windV);
    }
    // The ring passes through a point where u means nothing (the tip of a
    // cone, the pole of a sphere). In parameters that point is a whole line:
    // the ring arrives at one u and leaves at another. Walk it from just
    // after such a point, one stretch at a time.
    var start = 0;
    while (defined[start]) {
      start++;
    }
    final ou = <double>[];
    final ov = <double>[];
    double? previous; // u of the last point of the stretch being walked
    double? arrived; // u at which the stretch before met its pole
    var poleV = vs[start];
    for (var k = 1; k <= n; k++) {
      final i = (start + k) % n;
      if (defined[i]) {
        var u = us[i];
        final anchor = previous ?? arrived;
        if (anchor != null && surface.wrapsU) {
          u += _twoPi * ((anchor - u) / _twoPi).roundToDouble();
        }
        if (previous == null) {
          ou.add(u);
          ov.add(poleV);
        }
        ou.add(u);
        ov.add(vs[i]);
        previous = u;
      } else {
        if (previous != null) {
          ou.add(previous);
          ov.add(vs[i]);
          arrived = previous;
          previous = null;
        }
        poleV = vs[i];
      }
    }
    return _Ring(ou, ov);
  }

  /// The triangles of a face on [surface] bounded by [loops]; [sense] says
  /// whether the face looks the way the surface's own normal does.
  _FaceMesh? _mesh(_Surface surface, List<_Loop> loops, bool sense) {
    final rings = <_Ring>[];
    for (final loop in loops) {
      final ring = _ringOn(surface, loop.points);
      if (ring == null) return null;
      ring
        ..outer = loop.outer
        ..tidy();
      rings.add(ring);
    }
    final winding = <_Ring>[
      for (final r in rings)
        if (r.winds) r,
    ];
    final plain = <_Ring>[
      for (final r in rings)
        if (!r.winds && r.length >= 3 && r.area2.abs() > 1e-12) r,
    ];
    if (winding.any((r) => r.windU.abs() > 1 || r.windV.abs() > 1)) return null;

    // A ring that goes round the other way (round the tube of a torus) is the
    // same case with the two parameters changed over.
    var swapped = false;
    if (winding.any((r) => r.windV != 0)) {
      if (winding.any((r) => r.windU != 0)) return null;
      swapped = true;
      for (final ring in rings) {
        ring.swapAxes();
      }
    }
    final periodU = (swapped ? surface.wrapsV : surface.wrapsU) ? _twoPi : 0.0;
    final periodV = (swapped ? surface.wrapsU : surface.wrapsV) ? _twoPi : 0.0;

    _Ring outline;
    var holes = plain;
    if (winding.isEmpty) {
      if (plain.isEmpty) {
        // No boundary with an inside: the whole of a closed surface.
        final whole = surface.whole;
        if (whole == null || rings.any((r) => r.winds)) return null;
        outline = _Ring(
          <double>[whole[0], whole[2], whole[2], whole[0]],
          <double>[whole[1], whole[1], whole[3], whole[3]],
        );
        holes = const <_Ring>[];
      } else {
        final flagged = <_Ring>[
          for (final r in plain)
            if (r.outer) r,
        ];
        outline = flagged.length == 1
            ? flagged.single
            : plain.reduce((a, b) => a.area2.abs() >= b.area2.abs() ? a : b);
        holes = <_Ring>[
          for (final r in plain)
            if (!identical(r, outline)) r,
        ];
        if (surface.whole != null) {
          // On a closed surface a loop has two sides, and only the way it
          // runs says which one is the face: anticlockwise round the face,
          // seen from outside it. The other side is not a patch this cuts.
          final anticlockwise = outline.area2 > 0;
          if (anticlockwise != (sense != swapped)) return null;
        }
      }
    } else if (winding.length == 2) {
      var from = winding[0];
      var to = winding[1];
      if (periodV != 0 && from.windU.sign != to.windU.sign) {
        // Round a tube two rings cut off two bands, one each way round, and
        // only the way the rings run says which is the face: it lies to the
        // left of its boundary seen from outside, so toward rising v from
        // the ring that runs with u when the face looks out as the surface
        // does.
        if ((from.windU > 0) != (sense != swapped)) {
          final other = from;
          from = to;
          to = other;
        }
        double mean(_Ring r) => r.vs.reduce((a, b) => a + b) / r.length;
        final gap = mean(to) - mean(from);
        final turns = (gap / periodV).ceil() - 1;
        final shift = gap > 0 && gap <= periodV ? 0.0 : -turns * periodV;
        if (shift != 0) {
          for (var i = 0; i < to.vs.length; i++) {
            to.vs[i] += shift;
          }
        }
      }
      outline = _band(from, to, holes);
    } else if (winding.length == 1) {
      final ring = winding.single;
      // The face lies to the left of the way its boundary runs, seen from
      // outside: toward rising v when the ring runs with u, and the face
      // looks out the way the surface does.
      final pole = surface.pole(rising: (ring.windU > 0) == sense);
      if (pole == null || swapped) return null;
      if (ring.windU < 0) ring.reverse();
      _startClear(ring, holes);
      final u0 = ring.us.first;
      outline = _Ring(
        <double>[...ring.us, u0 + _twoPi, u0 + _twoPi, u0],
        <double>[...ring.vs, ring.vs.first, pole, pole],
      );
    } else {
      return null;
    }
    outline.tidy();
    if (outline.length < 3) return null;

    // A hole is known up to whole turns: bring it to where the outline is.
    for (final hole in holes) {
      if (!_bringInside(hole, outline, periodU, periodV)) return null;
    }

    final xs = <double>[...outline.us];
    final ys = <double>[...outline.vs];
    final starts = <int>[0];
    for (final hole in holes) {
      starts.add(xs.length);
      xs.addAll(hole.us);
      ys.addAll(hole.vs);
    }
    final triangles = _triangulate(xs, ys, starts);
    if (triangles.isEmpty) return null;

    // Back onto the surface. Anticlockwise in (u, v) is anticlockwise about
    // the surface's normal; the face may look the other way, and changing the
    // parameters over turns it round once more.
    final flip = sense == swapped;
    final step = _facetSteps[_detail];
    final cutU = surface.bendsU ? step : 0.0;
    final cutV = surface.bendsV ? step : 0.0;
    final round = surface.bendsU || surface.bendsV;
    final points = <CadPoint3>[];
    final normals = round ? <CadPoint3>[] : null;
    var area = 0.0;

    void emit(
      double u0,
      double v0,
      double u1,
      double v1,
      double u2,
      double v2,
    ) {
      final a = surface.point(u0, v0);
      var b = surface.point(u1, v1);
      var c = surface.point(u2, v2);
      final ab = b - a;
      final ac = c - a;
      final size = ab.cross(ac).length;
      // Two corners in one place: a cut that ran through a corner.
      if (size <= 1e-10 * (ab.dot(ab) + ac.dot(ac))) return;
      area += size / 2;
      if (flip) {
        final keep = b;
        b = c;
        c = keep;
      }
      points
        ..add(a)
        ..add(b)
        ..add(c);
      if (normals != null) {
        var na = surface.normal(u0, v0);
        var nb = surface.normal(u1, v1);
        var nc = surface.normal(u2, v2);
        if (flip) {
          final keep = nb;
          nb = nc;
          nc = keep;
        }
        if (!sense) {
          na = na * -1.0;
          nb = nb * -1.0;
          nc = nc * -1.0;
        }
        normals
          ..add(na)
          ..add(nb)
          ..add(nc);
      }
    }

    for (var t = 0; t + 2 < triangles.length; t += 3) {
      final i = triangles[t];
      final j = triangles[t + 1];
      final k = triangles[t + 2];
      // In (u, v) again, whichever way round the triangulator saw them.
      final corner = swapped
          ? <double>[ys[i], xs[i], ys[j], xs[j], ys[k], xs[k]]
          : <double>[xs[i], ys[i], xs[j], ys[j], xs[k], ys[k]];
      if (!round) {
        emit(corner[0], corner[1], corner[2], corner[3], corner[4], corner[5]);
        continue;
      }
      var pieces = <List<double>>[corner];
      if (cutU > 0) {
        pieces = <List<double>>[
          for (final piece in pieces) ..._facets(piece, 0, cutU),
        ];
      }
      if (cutV > 0) {
        pieces = <List<double>>[
          for (final piece in pieces) ..._facets(piece, 1, cutV),
        ];
      }
      for (final piece in pieces) {
        for (var m = 2; m + 3 < piece.length; m += 2) {
          emit(
            piece[0],
            piece[1],
            piece[m],
            piece[m + 1],
            piece[m + 2],
            piece[m + 3],
          );
        }
      }
    }
    if (points.isEmpty) return null;
    if (surface.whole == null) return _FaceMesh(points, normals, area);
    return _FaceMesh(
      points,
      normals,
      area,
      surface: surface,
      region: _Region(
        outline,
        holes,
        swapped: swapped,
        periodU: periodU,
        periodV: periodV,
      ),
    );
  }

  /// The strip between two rings that each go once round: one outline, cut
  /// open where the first ring starts.
  static _Ring _band(_Ring first, _Ring second, List<_Ring> holes) {
    if (first.windU < 0) first.reverse(); // u rising
    if (second.windU > 0) second.reverse(); // u falling
    _startClear(first, holes);
    final end = first.us.first + _twoPi;
    // Start the way back at the corner of the second ring nearest the cut.
    final m = second.length;
    var at = 0;
    var nearest = double.infinity;
    for (var i = 0; i < m; i++) {
      final off = second.us[i] - end;
      final d = (off - _twoPi * (off / _twoPi).roundToDouble()).abs();
      if (d < nearest) {
        nearest = d;
        at = i;
      }
    }
    final us = <double>[...first.us, end];
    final vs = <double>[...first.vs, first.vs.first];
    final lead = second.us[at];
    final turns = _twoPi * ((end - lead) / _twoPi).roundToDouble();
    for (var k = 0; k < m; k++) {
      final i = (at + k) % m;
      // Past its own join the second ring is a turn further on (falling).
      us.add(second.us[i] + turns - (i < at ? _twoPi : 0));
      vs.add(second.vs[i]);
    }
    us.add(lead + turns - _twoPi);
    vs.add(second.vs[at]);
    return _Ring(us, vs);
  }

  /// Starts [ring], which goes once round, clear of every hole. The outline
  /// is cut open where the ring starts, and a file with no seam of its own
  /// (a hole drilled across a whole tube) may have a hole lying across that
  /// cut, which then has no place inside the outline.
  static void _startClear(_Ring ring, List<_Ring> holes) {
    if (holes.isEmpty || ring.length < 2) return;
    final mids = <double>[];
    final halves = <double>[];
    for (final hole in holes) {
      var lo = double.infinity;
      var hi = -double.infinity;
      for (final u in hole.us) {
        if (u < lo) lo = u;
        if (u > hi) hi = u;
      }
      mids.add((lo + hi) / 2);
      halves.add((hi - lo) / 2);
    }
    double clear(double u) {
      var least = double.infinity;
      for (var h = 0; h < mids.length; h++) {
        final off = u - mids[h];
        final round = (off - _twoPi * (off / _twoPi).roundToDouble()).abs();
        least = math.min(least, round - halves[h]);
      }
      return least;
    }

    // Room for the cut, which leans by up to a step of the other ring.
    var most = clear(ring.us.first);
    if (most > 0.15) return;
    var at = 0;
    for (var i = 1; i < ring.length; i++) {
      final room = clear(ring.us[i]);
      if (room > most) {
        most = room;
        at = i;
      }
    }
    ring.startAt(at);
  }

  /// Moves [hole] by whole turns until it lies inside [outline].
  static bool _bringInside(
    _Ring hole,
    _Ring outline,
    double periodU,
    double periodV,
  ) {
    if (outline.contains(hole.us.first, hole.vs.first)) return true;
    if (periodU == 0 && periodV == 0) return false;
    final shiftsU = periodU > 0
        ? const <double>[0, 1, -1, 2, -2]
        : const <double>[0];
    final shiftsV = periodV > 0
        ? const <double>[0, 1, -1, 2, -2]
        : const <double>[0];
    for (final ku in shiftsU) {
      for (final kv in shiftsV) {
        if (ku == 0 && kv == 0) continue;
        final du = ku * periodU;
        final dv = kv * periodV;
        if (outline.contains(hole.us.first + du, hole.vs.first + dv)) {
          hole.shift(du, dv);
          return true;
        }
      }
    }
    return false;
  }

  // ── what the file holds, and where ───────────────────────────────────────

  static bool _isShapeRepresentation(String type) =>
      type.endsWith('SHAPE_REPRESENTATION') &&
      type != 'CONTEXT_DEPENDENT_SHAPE_REPRESENTATION';

  /// The items and context of representation [id]: (name, (items), context).
  List<Object?>? _representation(int? id) {
    final entity = _f.entity(id);
    if (entity == null) return null;
    if (entity.parts.length == 1) return entity.args;
    return entity.part('REPRESENTATION')?.args ??
        entity.parts
            .firstWhere(
              (p) => p.args.length >= 3,
              orElse: () => entity.parts.first,
            )
            .args;
  }

  void _collect(int? id, _Shape shape, Set<int> seen, int depth) {
    if (id == null || depth > 24 || !seen.add(id)) return;
    final entity = _f.entity(id);
    if (entity == null) return;
    for (final part in entity.parts) {
      switch (part.type) {
        case 'ADVANCED_FACE' || 'FACE_SURFACE':
          shape.faces.add(id);
          final met = HashSet<int>();
          for (final item in _list(_arg(part.args, 1))) {
            final bound = _f.entity(_ref(item));
            final loop = _ref(
              _arg(
                (bound?.part('FACE_OUTER_BOUND') ?? bound?.part('FACE_BOUND'))
                    ?.args,
                1,
              ),
            );
            final loopEntity = _f.entity(loop);
            if (loopEntity == null) continue;
            if (loopEntity.has('POLY_LOOP')) {
              if (seen.add(loop!)) shape.polyLoops.add(loop);
              continue;
            }
            for (final edge in _list(
              _arg(loopEntity.part('EDGE_LOOP')?.args, 1),
            )) {
              final oriented = _f.entity(_ref(edge))?.part('ORIENTED_EDGE');
              final curve = _ref(_arg(oriented?.args, 3));
              if (curve != null) {
                if (!met.add(curve)) _twice.add(curve);
                final first = _edgeFace[curve];
                if (first == null) {
                  _edgeFace[curve] = id;
                } else if (first != id) {
                  _edgeFace[curve] = -1;
                }
              }
              _collect(_ref(edge), shape, seen, depth + 1);
            }
          }
          return;
        case 'EDGE_CURVE':
          shape.edges.add(id);
          return;
      }
    }
    if (!entity.parts.any((p) => _containers.contains(p.type))) return;
    void follow(Object? value) {
      if (value is _StepRef) {
        _collect(value.id, shape, seen, depth + 1);
      } else if (value is List<Object?>) {
        value.forEach(follow);
      }
    }

    for (final part in entity.parts) {
      part.args.forEach(follow);
    }
  }

  /// Every shape of the file, each as many times and in each place the
  /// assembly puts it.
  List<_Instance> _instances() {
    final reps = <int>{
      for (final type in _f.types)
        if (_isShapeRepresentation(type)) ..._f.idsOf(type),
    };
    for (final type in const <String>[
      'SHAPE_REPRESENTATION',
      'ADVANCED_BREP_SHAPE_REPRESENTATION',
      'MANIFOLD_SURFACE_SHAPE_REPRESENTATION',
      'FACETED_BREP_SHAPE_REPRESENTATION',
    ]) {
      reps.addAll(_f.complexWith(type));
    }

    // Representations that are one shape in one coordinate system.
    final group = HashMap<int, int>();
    int find(int id) {
      var root = id;
      while (true) {
        final up = group[root];
        if (up == null || up == root) break;
        root = up;
      }
      var at = id;
      while (at != root) {
        final up = group[at]!;
        group[at] = root;
        at = up;
      }
      return root;
    }

    void union(int a, int b) {
      final ra = find(a);
      final rb = find(b);
      if (ra != rb) group[ra] = rb;
    }

    for (final id in _f.idsOf('SHAPE_REPRESENTATION_RELATIONSHIP')) {
      final a = _f.entity(id)?.args;
      final r1 = _ref(_arg(a, 2));
      final r2 = _ref(_arg(a, 3));
      if (r1 != null && r2 != null) union(r1, r2);
    }
    final relations = _f.complexWith('REPRESENTATION_RELATIONSHIP');
    for (final id in relations) {
      final entity = _f.entity(id)!;
      if (entity.has('REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION') ||
          !entity.has('SHAPE_REPRESENTATION_RELATIONSHIP')) {
        continue;
      }
      final a = entity.part('REPRESENTATION_RELATIONSHIP')!.args;
      final r1 = _ref(_arg(a, 2));
      final r2 = _ref(_arg(a, 3));
      if (r1 != null && r2 != null) union(r1, r2);
    }

    double scaleOf(int? rep) =>
        _contextScale(_ref(_arg(_representation(rep), 2))) ?? _defaultScale;

    // Which representation is which product's: a relationship may name its
    // two ends either way round, and the product structure says which is the
    // assembly and which the part.
    final productRep = HashMap<int, int>();
    for (final id in _f.idsOf('SHAPE_DEFINITION_REPRESENTATION')) {
      final a = _f.entity(id)?.args;
      final definition = _f.entity(_ref(_arg(a, 0)));
      final rep = _ref(_arg(a, 1));
      if (rep == null || definition?.type != 'PRODUCT_DEFINITION_SHAPE') {
        continue;
      }
      final of = _ref(_arg(definition!.args, 2));
      final product = _f.entity(of)?.type ?? '';
      if (of != null &&
          (product == 'PRODUCT_DEFINITION' ||
              product == 'PRODUCT_DEFINITION_WITH_ASSOCIATED_DOCUMENTS')) {
        productRep[of] = rep;
      }
    }
    final reversed = <int>{};
    for (final id in _f.idsOf('CONTEXT_DEPENDENT_SHAPE_REPRESENTATION')) {
      final a = _f.entity(id)?.args;
      final relation = _ref(_arg(a, 0));
      final usage = _f.entity(_ref(_arg(_f.entity(_ref(_arg(a, 1)))?.args, 2)));
      if (relation == null ||
          usage == null ||
          !usage.type.endsWith('USAGE_OCCURRENCE')) {
        continue;
      }
      final parent = productRep[_ref(_arg(usage.args, 3))];
      final child = productRep[_ref(_arg(usage.args, 4))];
      final ends = _f.entity(relation)?.part('REPRESENTATION_RELATIONSHIP');
      final r1 = _ref(_arg(ends?.args, 2));
      final r2 = _ref(_arg(ends?.args, 3));
      if (parent == null || child == null || r1 == null || r2 == null) {
        continue;
      }
      if (find(r1) != find(r2) &&
          find(child) == find(r2) &&
          find(parent) == find(r1)) {
        reversed.add(relation);
      }
    }

    // Where each part sits in its assembly.
    final links = <_Link>[];
    for (final id in relations) {
      final entity = _f.entity(id)!;
      final operator = entity.part(
        'REPRESENTATION_RELATIONSHIP_WITH_TRANSFORMATION',
      );
      if (operator == null) continue;
      final a = entity.part('REPRESENTATION_RELATIONSHIP')!.args;
      final r1 = _ref(_arg(a, 2));
      final r2 = _ref(_arg(a, 3));
      if (r1 == null || r2 == null) continue;
      var placement = _Affine.identity;
      final t = _f.entity(_ref(_arg(operator.args, 0)));
      if (t != null && t.type == 'ITEM_DEFINED_TRANSFORMATION') {
        // The transformation that carries the first placement onto the
        // second: out of the part's own frame, into its place.
        final from = _frame(_ref(_arg(t.args, 2)));
        final to = _frame(_ref(_arg(t.args, 3)));
        if (from != null && to != null) {
          placement =
              _Affine.ofFrame(to, scaleOf(r2)) *
              _Affine.ofFrame(from, scaleOf(r1)).inverse;
        }
      }
      links.add(
        reversed.contains(id)
            ? _Link(r2, r1, placement.inverse)
            : _Link(r1, r2, placement),
      );
    }
    for (final rep in reps) {
      for (final item in _list(_arg(_representation(rep), 1))) {
        final mapped = _f.entity(_ref(item))?.part('MAPPED_ITEM')?.args;
        if (mapped == null) continue;
        final map = _f
            .entity(_ref(_arg(mapped, 1)))
            ?.part('REPRESENTATION_MAP');
        final child = _ref(_arg(map?.args, 1));
        if (child == null) continue;
        var placement = _Affine.identity;
        final from = _frame(_ref(_arg(map?.args, 0)));
        final to = _frame(_ref(_arg(mapped, 2)));
        if (from != null && to != null) {
          placement =
              _Affine.ofFrame(to, scaleOf(rep)) *
              _Affine.ofFrame(from, scaleOf(child)).inverse;
        }
        links.add(_Link(child, rep, placement));
      }
    }

    final up = HashMap<int, List<_Link>>();
    final touching = HashMap<int, List<int>>();
    for (final link in links) {
      final child = find(link.child);
      final parent = find(link.parent);
      if (child == parent) continue;
      (up[child] ??= <_Link>[]).add(link);
      (touching[child] ??= <int>[]).add(parent);
      (touching[parent] ??= <int>[]).add(child);
    }

    // A file may also carry representations that belong to no product (the
    // same solid listed again for a property, say). With a product structure
    // to go by, only what it reaches is the part.
    Set<int>? wanted;
    if (productRep.isNotEmpty) {
      wanted = <int>{};
      final queue = <int>[for (final rep in productRep.values) find(rep)];
      while (queue.isNotEmpty) {
        final node = queue.removeLast();
        if (!wanted.add(node)) continue;
        queue.addAll(touching[node] ?? const <int>[]);
      }
    }

    final members = <int, List<int>>{};
    for (final rep in reps) {
      (members[find(rep)] ??= <int>[]).add(rep);
    }

    final placements = HashMap<int, List<_Affine>>();
    var placed = 0;
    List<_Affine> placementsOf(int node, Set<int> path) {
      final known = placements[node];
      if (known != null) return known;
      final out = <_Affine>[];
      final parents = up[node];
      if (parents == null || !path.add(node)) {
        out.add(_Affine.identity);
      } else {
        for (final link in parents) {
          for (final above in placementsOf(find(link.parent), path)) {
            if (placed++ > _maxInstances) break;
            out.add(above * link.placement);
          }
        }
        path.remove(node);
        if (out.isEmpty) out.add(_Affine.identity);
      }
      return placements[node] = out;
    }

    final instances = <_Instance>[];
    for (final entry in members.entries) {
      if (wanted != null && !wanted.contains(entry.key)) continue;
      final shape = _Shape();
      final seen = <int>{};
      var scale = _defaultScale;
      var scaled = false;
      for (final rep in entry.value) {
        final before = shape.faces.length + shape.edges.length;
        for (final item in _list(_arg(_representation(rep), 1))) {
          _collect(_ref(item), shape, seen, 0);
        }
        if (!scaled && shape.faces.length + shape.edges.length > before) {
          scale = scaleOf(rep);
          scaled = true;
        }
      }
      if (shape.isEmpty) continue;
      for (final placement in placementsOf(entry.key, <int>{})) {
        instances.add(_Instance(shape, placement.scaled(scale), scale));
      }
    }
    if (instances.isNotEmpty) return instances;

    // Edges and faces no representation this reader knows leads to: shown
    // where they are drawn, in the file's unit.
    final loose = _Shape();
    final seen = <int>{};
    for (final type in const <String>['ADVANCED_FACE', 'FACE_SURFACE']) {
      for (final id in _f.idsOf(type)) {
        _collect(id, loose, seen, 0);
      }
    }
    for (final id in _f.idsOf('EDGE_CURVE')) {
      _collect(id, loose, seen, 0);
    }
    if (loose.isEmpty) return instances;
    return <_Instance>[
      _Instance(loose, _Affine.identity.scaled(_defaultScale), _defaultScale),
    ];
  }

  // ── the model ────────────────────────────────────────────────────────────

  /// What the model says it was read from.
  String get _format => 'STEP';

  /// Whether the file has anything joining its points.
  bool get _hasEdges =>
      _f.idsOf('EDGE_CURVE').isNotEmpty || _f.idsOf('POLY_LOOP').isNotEmpty;

  int get _vertexCount => _f.idsOf('VERTEX_POINT').length;

  /// The unit the file is in, for a shape placed at [scale].
  String _unitOf(double scale) => _unitLabel(scale);

  CadModel read(
    String fileName, {
    required int maxSegments,
    required int maxTriangles,
    required int maxPoints,
  }) {
    if (!_hasEdges) return _cloud(fileName, maxPoints);
    final instances = _instances();
    if (instances.isEmpty) return _cloud(fileName, maxPoints);

    // How fine to cut the curves: as fine as the limits a screen redraws
    // smoothly within allow. The count at the finest cut gives a first guess;
    // a count of what that guess makes settles it.
    var straight = 0;
    var curved = 0;
    for (final instance in instances) {
      for (final id in instance.shape.edges) {
        final n = _edgePoints(id).length - 1;
        if (n == 1) {
          straight++;
        } else if (n > 1) {
          curved += n;
        }
      }
    }
    final coarsest = _arcSteps.length - 1;
    final room = math.max((maxTriangles * 0.6).round() - straight, 1500);
    var detail = 0;
    while (detail < coarsest) {
      final chords = curved * _arcSteps[0] / _arcSteps[detail];
      if (chords <= room && straight + chords <= maxSegments) break;
      detail++;
    }
    while (true) {
      if (detail != _detail) {
        _detail = detail;
        _edges.clear();
        _arcs.clear();
        _meshes.clear();
        _closed.clear();
      }
      if (detail == coarsest) break;
      var chords = 0;
      var facets = 0;
      final costs = <int>[];
      final sizes = <double>[];
      for (final instance in instances) {
        for (final id in instance.shape.edges) {
          chords += math.max(0, _edgePoints(id).length - 1);
        }
        for (final id in instance.shape.faces) {
          final mesh = _faceMesh(id);
          if (mesh == null) continue;
          facets += mesh.triangles;
          costs.add(mesh.triangles);
          sizes.add(mesh.area * instance.scale * instance.scale);
        }
      }
      if (chords <= maxSegments) {
        if (facets <= maxTriangles) break;
        // A few faces that cost thousands of triangles each (a thread, a
        // sculpted patch) are no reason to draw every circle of the part as
        // an octagon: when what fits still fills nearly all of the part,
        // the cut stays this fine and those few show by their edges.
        final order = List<int>.generate(costs.length, (i) => i)
          ..sort(
            (a, b) => (sizes[b] / math.max(costs[b], 1)).compareTo(
              sizes[a] / math.max(costs[a], 1),
            ),
          );
        var used = 0;
        var filled = 0.0;
        var all = 0.0;
        for (final i in order) {
          all += sizes[i];
          if (used + costs[i] > maxTriangles) continue;
          used += costs[i];
          filled += sizes[i];
        }
        if (filled >= 0.9 * all) break;
      }
      detail++;
    }

    final tracker = _BoundsTracker();

    // Edges.
    final runs = <List<CadPoint3>>[];
    final lengths = <double>[];
    var segmentTotal = 0;
    var edgeTotal = 0;
    void run(List<CadPoint3> local, _Affine placement, {bool close = false}) {
      if (local.length < 2) return;
      final out = <CadPoint3>[
        for (final p in local) placement.apply(p),
        if (close) placement.apply(local.first),
      ];
      var length = 0.0;
      for (var i = 0; i < out.length; i++) {
        tracker.add(out[i]);
        if (i > 0) length += (out[i] - out[i - 1]).length;
      }
      runs.add(out);
      lengths.add(length);
      segmentTotal += out.length - 1;
    }

    for (final instance in instances) {
      for (final id in instance.shape.edges) {
        edgeTotal++;
        final points = _edgePoints(id);
        final seam = _twice.contains(id) && (_edgeFace[id] ?? -1) >= 0;
        if (!seam) run(points, instance.placement);
        final arc = _arcs[id];
        arc?.curve.extremes(
          arc.a,
          arc.b,
          closed: arc.closed,
          forward: arc.forward,
          placement: instance.placement,
          into: tracker.add,
        );
      }
      for (final id in instance.shape.polyLoops) {
        final corners = _loopPoints(id);
        if (corners != null) run(corners, instance.placement, close: true);
      }
    }

    // Faces.
    final meshes = <_FaceMesh>[];
    final meshPlacements = <_Affine>[];
    final meshAreas = <double>[];
    final meshClosed = <int>[];
    var triangleTotal = 0;
    var faceTotal = 0;
    for (final instance in instances) {
      for (final id in instance.shape.faces) {
        faceTotal++;
        final mesh = _faceMesh(id);
        if (mesh == null) continue;
        final surface = mesh.surface;
        final region = mesh.region;
        if (surface != null && region != null) {
          // A ball reaches furthest where it faces straight along an axis,
          // which need not be a corner of any of its facets.
          final placement = instance.placement;
          for (var axis = 0; axis < 3; axis++) {
            final toward = placement.onto(axis).normalized();
            for (final d in <CadPoint3>[toward, toward * -1.0]) {
              final at = surface.facing(d);
              for (var k = 0; k + 1 < at.length; k += 2) {
                if (!region.holds(at[k], at[k + 1])) continue;
                tracker.add(placement.apply(surface.point(at[k], at[k + 1])));
              }
            }
          }
        }
        meshes.add(mesh);
        meshPlacements.add(instance.placement);
        meshAreas.add(mesh.area * instance.scale * instance.scale);
        meshClosed.add(_closed[id] ?? 0);
        triangleTotal += mesh.triangles;
      }
    }

    if (runs.isEmpty && meshes.isEmpty) return _cloud(fileName, maxPoints);

    // Over the limits a screen redraws smoothly: the longest edges and the
    // widest faces stay, since those are what the eye reads a part by.
    final segments = <CadSegment>[];
    final edgeOrder = List<int>.generate(runs.length, (i) => i);
    if (segmentTotal > maxSegments) {
      edgeOrder.sort((a, b) => lengths[b].compareTo(lengths[a]));
      // Where the limit falls among edges of one length (the holes of a
      // perforated sheet), keeping some and not the rest would leave a patch
      // of holes without outlines. They all stay, each in fewer pieces.
      var used = 0;
      var at = 0;
      while (at < edgeOrder.length &&
          used + runs[edgeOrder[at]].length - 1 <= maxSegments) {
        used += runs[edgeOrder[at]].length - 1;
        at++;
      }
      if (at < edgeOrder.length) {
        final size = lengths[edgeOrder[at]];
        var from = at;
        while (from > 0 && lengths[edgeOrder[from - 1]] <= size * (1 + 1e-6)) {
          from--;
          used -= runs[edgeOrder[from]].length - 1;
        }
        var to = at;
        while (to + 1 < edgeOrder.length &&
            lengths[edgeOrder[to + 1]] >= size * (1 - 1e-6)) {
          to++;
        }
        if (to > from) {
          final each = (maxSegments - used) ~/ (to - from + 1);
          for (var g = from; g <= to; g++) {
            final points = runs[edgeOrder[g]];
            final n = points.length - 1;
            final round = (points.first - points.last).length <= size * 1e-6;
            final keep = math.max(round ? 3 : 1, math.min(n, each));
            if (keep < n) {
              runs[edgeOrder[g]] = <CadPoint3>[
                for (var i = 0; i <= keep; i++) points[(i * n / keep).round()],
              ];
            }
          }
        }
      }
    }
    for (final i in edgeOrder) {
      final points = runs[i];
      if (segments.length + points.length - 1 > maxSegments) continue;
      for (var k = 0; k + 1 < points.length; k++) {
        segments.add(CadSegment(points[k], points[k + 1]));
      }
    }

    final triangles = <CadTriangle>[];
    final faceOrder = List<int>.generate(meshes.length, (i) => i);
    final passed = HashSet<int>();
    if (triangleTotal > maxTriangles) {
      // What is filled is what covers the most of the part for its
      // triangles: a wide flat side costs two, a thread thousands for a
      // sliver, and the thread is the one to leave to its edges.
      final worth = <double>[
        for (var i = 0; i < meshes.length; i++)
          meshAreas[i] / math.max(meshes[i].triangles, 1),
      ];
      faceOrder.sort((a, b) {
        final byWorth = worth[b].compareTo(worth[a]);
        return byWorth != 0 ? byWorth : meshAreas[b].compareTo(meshAreas[a]);
      });
      // The same for faces of one size, such as the walls of those holes:
      // when fewer than half of them fit, none is filled, and the part is
      // not left with a patch of filled walls among empty ones.
      var used = 0;
      var at = 0;
      while (at < faceOrder.length &&
          used + meshes[faceOrder[at]].triangles <= maxTriangles) {
        used += meshes[faceOrder[at]].triangles;
        at++;
      }
      if (at < faceOrder.length) {
        final size = worth[faceOrder[at]];
        var from = at;
        while (from > 0 && worth[faceOrder[from - 1]] <= size * (1 + 1e-6)) {
          from--;
        }
        var to = at;
        while (to + 1 < faceOrder.length &&
            worth[faceOrder[to + 1]] >= size * (1 - 1e-6)) {
          to++;
        }
        if ((at - from) * 2 < to - from + 1) {
          for (var g = from; g <= to; g++) {
            passed.add(faceOrder[g]);
          }
        }
      }
    }
    var shaded = 0;
    var closed = 0;
    for (final i in faceOrder) {
      final mesh = meshes[i];
      final placement = meshPlacements[i];
      final keep =
          !passed.contains(i) &&
          triangles.length + mesh.triangles <= maxTriangles;
      final normals = mesh.normals;
      // A round face reaches past its own edges (the belly of a sphere), so
      // its points count toward the envelope whether or not it is drawn.
      if (!keep && normals == null) continue;
      final points = <CadPoint3>[
        for (final p in mesh.points) placement.apply(p),
      ];
      if (normals != null) points.forEach(tracker.add);
      if (!keep) continue;
      shaded++;
      if (meshClosed[i] > 0) closed++;
      for (var t = 0; t + 2 < points.length; t += 3) {
        final a = points[t];
        final b = points[t + 1];
        final c = points[t + 2];
        final normal = (b - a).cross(c - a).normalized();
        if (normals == null) {
          triangles.add(CadTriangle(a, b, c, normal));
        } else {
          triangles.add(
            CadTriangle(
              a,
              b,
              c,
              normal,
              na: placement.turn(normals[t]).normalized(),
              nb: placement.turn(normals[t + 1]).normalized(),
              nc: placement.turn(normals[t + 2]).normalized(),
            ),
          );
        }
      }
    }

    final unshaded = faceTotal - shaded;
    final note = StringBuffer(
      '${faceTotal == 1 ? '1 face' : '$faceTotal faces'} · '
      '${edgeTotal == 1 ? '1 edge' : '$edgeTotal edges'}',
    );
    if (unshaded > 0 && faceTotal > 0) {
      note.write(
        unshaded == 1
            ? ' · 1 face shown by its edges'
            : ' · $unshaded faces shown by their edges',
      );
    }
    if (closed > 0) {
      note.write(
        closed == 1
            ? ' · holes of 1 face shown by their outlines'
            : ' · holes of $closed faces shown by their outlines',
      );
    }
    return CadModel(
      format: _format,
      fileName: fileName,
      unitLabel: _unitOf(instances.first.scale),
      bounds: tracker.bounds,
      triangles: triangles,
      segments: segments,
      triangleCount: triangleTotal,
      pointCount: _vertexCount,
      faceCount: faceTotal,
      edgeCount: edgeTotal,
      summaryNote: note.toString(),
    );
  }

  /// A file with points and nothing joining them: the points, and the box
  /// they fill.
  CadModel _cloud(String fileName, int maxPoints) {
    final scale = _defaultScale;
    final tracker = _BoundsTracker();
    final all = <CadPoint3>[];
    for (final id in _f.idsOf('CARTESIAN_POINT')) {
      final c = _list(_arg(_f.entity(id)?.args, 1));
      if (c.length < 3) continue; // a point of a 2D curve is not in space
      final x = c[0];
      final y = c[1];
      final z = c[2];
      if (x is! double || y is! double || z is! double) continue;
      final p = CadPoint3(x * scale, y * scale, z * scale);
      all.add(p);
      tracker.add(p);
    }
    final stride = math.max(1, (all.length / maxPoints).ceil());
    return CadModel(
      format: 'STEP',
      fileName: fileName,
      unitLabel: _unitLabel(scale),
      bounds: tracker.bounds,
      points: <CadPoint3>[for (var i = 0; i < all.length; i += stride) all[i]],
      pointCount: all.length,
      summaryNote: all.isEmpty
          ? 'STEP file stored; no Cartesian geometry entities found.'
          : 'Envelope & point cloud extracted from STEP geometry (${all.length} points).',
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Parasolid — transmit files, text (.x_t, .xmt_txt) and binary (.x_b, .xmt_bin)
//
// A Parasolid file is the same kind of thing as a STEP file, a boundary
// representation, written the other way round: not named instances but a run
// of numbered nodes, each a node type followed by that type's fields in a
// fixed order with nothing to say where one stops. So a reader has to know
// every node type's layout, including those it has no use for, to get past
// them. The layouts changed from one version of the modeller to the next;
// [_xtHistory] holds them all, and a newer file carries its own as a list of
// changes to the layouts of one old version.
//
// Lengths are metres. A face's surface, an edge's curve and the places of the
// vertices are read into the same shapes the STEP reader makes, and cut into
// triangles and chords by the same code.
// ─────────────────────────────────────────────────────────────────────────────

/// Why a Parasolid file is not shown, in words for whoever dropped it in.
class _XtRefused implements Exception {
  const _XtRefused(this.why);

  final String why;
}

/// One field of a node type.
class _XtField {
  const _XtField(this.name, this.type, this.count, {required this.sent});

  /// `name:f`, `name:p2`, `name:f*`; a leading `!` for a field the layout has
  /// and a file does not carry.
  factory _XtField.parse(String code) {
    final hidden = code.startsWith('!');
    final colon = code.indexOf(':');
    if (colon < 1 || colon + 1 >= code.length) {
      throw const FormatException('field');
    }
    final many = code.substring(colon + 2);
    return _XtField(
      code.substring(hidden ? 1 : 0, colon),
      code.codeUnitAt(colon + 1),
      many.isEmpty ? 0 : (many == '*' ? 1 : int.parse(many)),
      sent: !hidden,
    );
  }

  final String name;

  /// The letter the format gives a kind of value: `p` a pointer to another
  /// node, `f` a real, `d` an integer, `v` a vector, `c` a character, `l` a
  /// yes or no.
  final int type;

  /// 0: one value. 1: as many as the node says it has. More: that many.
  final int count;
  final bool sent;
}

/// The fields of one node type, in the order a file writes them.
class _XtLayout {
  _XtLayout(this.fields, int type)
    : variable = fields.any((f) => f.count == 1),
      // The nodes an application can see carry its own extra integers, when a
      // file has any: those with an id of their own, and two without.
      visible =
          type == 17 ||
          type == 80 ||
          (type != 59 &&
              fields.isNotEmpty &&
              (fields.first.name == 'node_id' ||
                  fields.first.name == 'highest_node_id')) {
    var slot = 0;
    for (final field in fields) {
      if (field.sent) slots[field.name] = slot++;
    }
  }

  final List<_XtField> fields;
  final bool variable;
  final bool visible;

  /// Where each field's value is in a node's values.
  final Map<String, int> slots = <String, int>{};
}

class _XtNode {
  _XtNode(this.type, this.layout, this.values);

  final int type;
  final _XtLayout layout;
  final List<Object?> values;
}

/// The layouts of every node type as version [schema] of the modeller wrote
/// them: [_xtHistory] replayed up to that version.
Map<int, List<_XtField>> _xtLayouts(int schema) {
  final table = <int, List<_XtField>>{};
  for (final line in const LineSplitter().convert(_xtHistory)) {
    if (line.isEmpty) continue;
    if (line.startsWith('@')) {
      if (int.parse(line.substring(1)) > schema) break;
      continue;
    }
    final space = line.indexOf(' ');
    final type = int.parse(line.substring(0, space));
    final rest = line.substring(space + 1);
    if (rest == '!') {
      table.remove(type);
    } else if (rest.startsWith('=')) {
      table[type] = <_XtField>[
        for (final word in rest.split(' ').skip(1))
          if (word.isNotEmpty) _XtField.parse(word),
      ];
    } else if (!rest.startsWith('@')) {
      final fields = table[type]!;
      for (final word in rest.split(' ')) {
        if (word.startsWith('-')) {
          fields.removeAt(int.parse(word.substring(1)));
        } else {
          final comma = word.indexOf(',');
          fields.insert(
            int.parse(word.substring(1, comma)),
            _XtField.parse(word.substring(comma + 1)),
          );
        }
      }
    }
  }
  return table;
}

/// The values of a file, one after another, in whichever way it writes them.
abstract class _XtSource {
  static const FormatException cut = FormatException('Parasolid: cut short');
  static const FormatException wrong = FormatException(
    'Parasolid: not a value',
  );

  /// What an integer no one set is written as.
  static const int unset = -32764;

  /// How much of the file is left: no field holds more values than that.
  int get left;

  /// A count of fields, 0 to 255.
  int byte();

  /// A node type, or a small integer.
  int short();
  int int4();

  /// The number of a node, 0 for none; also any count that cannot be
  /// negative.
  int pointer();

  /// NaN for a real no one set.
  double real();
  String chars(int count);

  /// A name inside a layout.
  String name();
  bool logical();

  /// Whether what comes next is a list of changes to a layout, not a name.
  bool get atChanges;

  /// Past [count] values of kind [type].
  void skip(int type, int count);

  CadPoint3? vector() {
    final x = real();
    if (x.isNaN) return null;
    final y = real();
    final z = real();
    return CadPoint3(x, y, z);
  }
}

class _XtText extends _XtSource {
  _XtText(Uint8List bytes, int from, {required this.escapes})
    : _s = _joined(bytes, from);

  /// A text file is one run of characters cut into records of about eighty:
  /// the line ends mean nothing, and neither do spaces a system padded a
  /// record with.
  static Uint8List _joined(Uint8List b, int from) {
    final out = Uint8List(b.length - from);
    var n = 0;
    var record = 0;
    for (var i = from; i < b.length; i++) {
      final c = b[i];
      if (c == 0x0A || c == 0x0D) {
        while (n > record && out[n - 1] == 0x20) {
          n--;
        }
        record = n;
      } else {
        out[n++] = c;
      }
    }
    return Uint8List.sublistView(out, 0, n);
  }

  final Uint8List _s;

  /// Whether a backslash in a run of characters stands for the one after it
  /// (files of version 12.1 on).
  final bool escapes;
  int _i = 0;

  @override
  int get left => _s.length - _i;

  int _integer() {
    final s = _s;
    final n = s.length;
    var j = _i;
    if (j >= n) throw _XtSource.cut;
    if (s[j] == 0x3F) {
      _i = j + 1;
      return _XtSource.unset;
    }
    var negative = false;
    if (s[j] == 0x2D) {
      negative = true;
      j++;
    } else if (s[j] == 0x2B) {
      j++;
    }
    var value = 0;
    final first = j;
    while (j < n) {
      final d = s[j] - 0x30;
      if (d < 0 || d > 9) break;
      value = value * 10 + d;
      j++;
    }
    if (j == first || j - first > 15) throw _XtSource.wrong;
    if (j < n) {
      if (s[j] != 0x20) throw _XtSource.wrong;
      j++;
    }
    _i = j;
    return negative ? -value : value;
  }

  @override
  int byte() => _integer();

  @override
  int short() => _integer();

  @override
  int int4() => _integer();

  @override
  int pointer() {
    final v = _integer();
    if (v < 0) throw _XtSource.wrong;
    return v;
  }

  @override
  double real() {
    final s = _s;
    final n = s.length;
    var j = _i;
    if (j >= n) throw _XtSource.cut;
    if (s[j] == 0x3F) {
      _i = j + 1;
      return double.nan;
    }
    while (j < n && s[j] != 0x20) {
      j++;
    }
    if (j - _i > 40) throw _XtSource.wrong;
    final value = double.tryParse(String.fromCharCodes(s, _i, j));
    if (value == null) throw _XtSource.wrong;
    _i = j < n ? j + 1 : j;
    return value;
  }

  void _pastNumber() {
    final s = _s;
    final n = s.length;
    var j = _i;
    if (j >= n) throw _XtSource.cut;
    if (s[j] == 0x3F) {
      _i = j + 1;
      return;
    }
    while (j < n && s[j] != 0x20) {
      j++;
    }
    _i = j < n ? j + 1 : j;
  }

  @override
  String chars(int count) {
    final s = _s;
    if (count < 0 || count > left) throw _XtSource.cut;
    if (!escapes) {
      final at = _i;
      _i = at + count;
      return String.fromCharCodes(s, at, at + count);
    }
    final out = Uint8List(count);
    var j = _i;
    for (var k = 0; k < count; k++) {
      if (j >= s.length) throw _XtSource.cut;
      var c = s[j++];
      if (c == 0x5C && j < s.length) {
        c = switch (s[j++]) {
          0x30 => 0,
          0x6E => 0x0A,
          0x72 => 0x0D,
          final other => other,
        };
      }
      out[k] = c;
    }
    _i = j;
    return String.fromCharCodes(out);
  }

  @override
  String name() => chars(pointer());

  @override
  bool logical() {
    if (_i >= _s.length) throw _XtSource.cut;
    final c = _s[_i++];
    if (c == 0x54) return true;
    if (c == 0x46) return false;
    throw _XtSource.wrong;
  }

  @override
  bool get atChanges {
    if (_i >= _s.length) return false;
    final c = _s[_i];
    return c == 0x43 || c == 0x44 || c == 0x49 || c == 0x41 || c == 0x5A;
  }

  @override
  void skip(int type, int count) {
    switch (type) {
      case 0x63: // c
        if (escapes) {
          chars(count);
        } else {
          if (count > left) throw _XtSource.cut;
          _i += count;
        }
      case 0x6C: // l
        if (count > left) throw _XtSource.cut;
        _i += count;
      case 0x76 || 0x68: // v h
        for (var k = 0; k < count; k++) {
          if (_i < _s.length && _s[_i] == 0x3F) {
            _i++;
          } else {
            _pastNumber();
            _pastNumber();
            _pastNumber();
          }
        }
      case 0x69: // i
        for (var k = 0; k < count * 2; k++) {
          _pastNumber();
        }
      case 0x62: // b
        for (var k = 0; k < count * 6; k++) {
          _pastNumber();
        }
      default:
        for (var k = 0; k < count; k++) {
          _pastNumber();
        }
    }
  }

  @override
  CadPoint3? vector() {
    if (_i < _s.length && _s[_i] == 0x3F) {
      _i++;
      return null;
    }
    final x = real();
    final y = real();
    final z = real();
    return CadPoint3(x, y, z);
  }
}

class _XtBinary extends _XtSource {
  _XtBinary(this._b, this._i, this._endian) : _d = ByteData.sublistView(_b);

  final Uint8List _b;
  final ByteData _d;
  final Endian _endian;
  int _i;

  @override
  int get left => _b.length - _i;

  int _take(int n) {
    final at = _i;
    if (n < 0 || at + n > _b.length) throw _XtSource.cut;
    _i = at + n;
    return at;
  }

  @override
  int byte() => _b[_take(1)];

  @override
  int short() => _d.getInt16(_take(2), _endian);

  @override
  int int4() => _d.getInt32(_take(4), _endian);

  @override
  int pointer() {
    var r = short();
    var q = 0;
    if (r < 0) {
      q = short();
      r = -r;
    }
    final v = q * 32767 + r - 1;
    if (v < 0) throw _XtSource.wrong;
    return v;
  }

  @override
  double real() {
    final v = _d.getFloat64(_take(8), _endian);
    return v == -3.14158e13 ? double.nan : v;
  }

  @override
  String chars(int count) {
    final at = _take(count);
    return String.fromCharCodes(_b, at, at + count);
  }

  @override
  String name() => chars(byte());

  @override
  bool logical() {
    final v = byte();
    if (v > 1) throw _XtSource.wrong;
    return v == 1;
  }

  @override
  bool get atChanges {
    if (_i >= _b.length) return false;
    final c = _b[_i];
    return c == 0x43 || c == 0x44 || c == 0x49 || c == 0x41 || c == 0x5A;
  }

  @override
  void skip(int type, int count) {
    switch (type) {
      case 0x70: // p
        for (var k = 0; k < count; k++) {
          pointer();
        }
      case 0x63 || 0x75 || 0x6C: // c u l
        _take(count);
      case 0x6E || 0x77: // n w
        _take(count * 2);
      case 0x64 || 0x74: // d t
        _take(count * 4);
      case 0x66: // f
        _take(count * 8);
      case 0x76 || 0x68: // v h
        _take(count * 24);
      case 0x69: // i
        _take(count * 16);
      case 0x62: // b
        _take(count * 48);
      default:
        throw _XtSource.wrong;
    }
  }
}

/// The nodes of a Parasolid file.
class _XtFile {
  _XtFile(Uint8List bytes) {
    _read(bytes);
  }

  /// The node types this reader has a use for: the parts and what places
  /// them, the faces, loops, edges and vertices, and the curves and surfaces
  /// those lie on. A node of any other type is passed over.
  static const Set<int> _kept = <int>{
    10, 11, 12, 13, 14, 15, 16, 17, 18, 19, // parts and topology
    29, 30, 31, 32, 38, 40, 45, // points and curves
    50, 51, 52, 53, 54, 60, 67, 68, // surfaces
    100, 124, 126, 127, 128, 133, 134, 136, 137,
  };

  /// By node number, in the order the file has them.
  final Map<int, _XtNode> nodes = <int, _XtNode>{};

  static int _find(Uint8List b, String what, int from, int to) {
    final w = what.codeUnits;
    final end = math.min(to, b.length) - w.length;
    for (var i = from; i <= end; i++) {
      var k = 0;
      while (k < w.length && b[i + k] == w[k]) {
        k++;
      }
      if (k == w.length) return i;
    }
    return -1;
  }

  void _read(Uint8List b) {
    // A few lines for people come first, when a system wrote the file.
    var from = 0;
    final header = _find(b, '**END_OF_HEADER', 0, 1 << 16);
    if (header >= 0) {
      from = b.indexOf(0x0A, header) + 1;
      if (from == 0) throw _XtSource.cut;
    }
    while (from < b.length &&
        (b[from] == 0x0A || b[from] == 0x0D || b[from] == 0x20)) {
      from++;
    }
    if (b.length - from < 16) throw _XtSource.cut;

    const notOne = _XtRefused(
      'This is not a Parasolid file: it does not start the way one does.',
    );
    late final _XtSource s;
    late final String version;
    final flag = b[from];
    if (flag == 0x54) {
      // 'T': text. Which modeller wrote it says how a backslash is read, and
      // that is in the first line.
      final probe = _XtText(b, from + 1, escapes: false);
      final escapes = _modeller(probe.chars(probe.pointer())) >= 1201000;
      final text = _XtText(b, from + 1, escapes: escapes);
      version = text.chars(text.pointer());
      s = text;
    } else if (flag == 0x50 && b[from + 1] == 0x53 && b[from + 2] == 0) {
      // "PS": binary, in an order the file names.
      if (b[from + 3] == 0) {
        final binary = _XtBinary(b, from + 4, Endian.big);
        version = binary.chars(binary.short());
        s = binary;
      } else if (b[from + 3] == 1) {
        if (b[from + 5] != 0 || b[from + 6] != 0) {
          throw const _XtRefused(
            'This Parasolid file was written in the number format of a '
            'machine this reader does not know. Saving it as text (.x_t) '
            'will show it.',
          );
        }
        final endian = b[from + 4] == 1 ? Endian.little : Endian.big;
        final at = _find(b, ': TRANSMIT', from + 7, from + 31);
        if (at < 0) throw notOne;
        final binary = _XtBinary(b, at, endian);
        version = binary.chars(_headLength(b, from + 7, at, endian));
        s = binary;
      } else {
        throw notOne;
      }
    } else if (flag == 0x42) {
      // 'B': binary as the machine that wrote it keeps numbers. The length
      // of the first line says which way round that is.
      final at = _find(b, ': TRANSMIT', from + 1, from + 25);
      if (at < 0 || at == from + 1) throw notOne;
      final endian = b[from + 1] != 0 ? Endian.little : Endian.big;
      final binary = _XtBinary(b, at, endian);
      version = binary.chars(_headLength(b, from + 1, at, endian));
      s = binary;
    } else {
      throw notOne;
    }
    if (!version.contains('TRANSMIT')) throw notOne;
    if (version.contains('partition') || version.contains('delta')) {
      throw const _XtRefused(
        'This is a Parasolid partition file, a whole session and not a '
        'part. Export the part itself as .x_t to see it.',
      );
    }

    // SCH_<modeller>_<schema>, and for a file that carries its own layouts
    // the schema those are changes to.
    final schema = s is _XtBinary ? s.chars(s.int4()) : s.chars(s.pointer());
    final bits = schema.split('_');
    final number = bits.length >= 3 ? int.tryParse(bits[2]) : null;
    if (bits.first != 'SCH' || number == null) throw notOne;
    final embedded = bits.length >= 4;
    final baseNumber = embedded ? int.tryParse(bits[3]) : number;
    if (baseNumber == null) throw notOne;
    if (baseNumber < 8000) {
      throw const _XtRefused(
        'This Parasolid file is from before version 8 of the modeller, '
        'older than this reader goes. Saving it again from any current CAD '
        'system will show it.',
      );
    }
    if (embedded) s.short(); // how many node types there are
    final userFields = s.int4();
    if (userFields < 0 || userFields > 64) throw _XtSource.wrong;

    final base = _xtLayouts(baseNumber);
    final layouts = <int, _XtLayout>{};
    try {
      _nodes(s, base, layouts, embedded: embedded, userFields: userFields);
    } on FormatException {
      // A file that does not carry its layouts, from a modeller newer than
      // the layouts here: it may well have fields this reader cannot place.
      if (!embedded && number > _newest) {
        throw const _XtRefused(
          'This Parasolid file is from a newer modeller than this reader '
          'knows, and was saved without its own layout. Exporting it as an '
          'older Parasolid version, or as STEP, will show it.',
        );
      }
      rethrow;
    }
  }

  /// The newest schema whose layouts are known without the file's help.
  static const int _newest = 37102;

  /// The digits at the end of "… created by modeller version 3301260".
  static int _modeller(String version) {
    var end = version.length;
    while (end > 0 && version.codeUnitAt(end - 1) == 0x20) {
      end--;
    }
    var start = end;
    while (start > 0) {
      final d = version.codeUnitAt(start - 1) - 0x30;
      if (d < 0 || d > 9) break;
      start--;
    }
    if (start == end || end - start > 9) return 0;
    return int.parse(version.substring(start, end));
  }

  static int _headLength(Uint8List b, int from, int to, Endian endian) {
    if (to - from < 1 || to - from > 8) throw _XtSource.wrong;
    var value = 0;
    for (var k = 0; k < to - from; k++) {
      final at = endian == Endian.little ? to - 1 - k : from + k;
      value = value * 256 + b[at];
    }
    return value;
  }

  static _XtField _fieldOf(_XtSource s) {
    final name = s.name();
    final kind = s.short();
    final count = s.pointer();
    // A pointer says what it may point to and needs no type; anything else
    // names its type.
    var type = 0x70;
    if (kind == 0) {
      final code = s.name();
      if (code.length != 1) throw _XtSource.wrong;
      type = code.codeUnitAt(0);
    }
    final sent = count != 1 || s.logical();
    return _XtField(name, type, count, sent: sent);
  }

  void _nodes(
    _XtSource s,
    Map<int, List<_XtField>> base,
    Map<int, _XtLayout> layouts, {
    required bool embedded,
    required int userFields,
  }) {
    while (true) {
      final type = s.short();
      if (type == 1) break; // the end: no node has this type
      var layout = layouts[type];
      if (layout == null) {
        final known = base[type];
        List<_XtField> fields;
        if (!embedded) {
          if (known == null) throw _XtSource.wrong;
          fields = known;
        } else {
          // The first node of a type says how that type is laid out: as it
          // was, as a list of changes to how it was, or in full when it is
          // new.
          final count = s.byte();
          if (count == 255) {
            if (known == null) throw _XtSource.wrong;
            fields = known;
          } else if (known == null || !s.atChanges) {
            s.name();
            s.name();
            fields = <_XtField>[for (var k = 0; k < count; k++) _fieldOf(s)];
          } else {
            fields = <_XtField>[];
            var k = 0;
            changes:
            while (true) {
              switch (s.chars(1)) {
                case 'C': // carried over
                  if (k >= known.length) throw _XtSource.wrong;
                  fields.add(known[k++]);
                case 'D': // dropped
                  k++;
                case 'I' || 'A': // put in, or added at the end
                  fields.add(_fieldOf(s));
                case 'Z':
                  break changes;
                default:
                  throw _XtSource.wrong;
              }
              if (fields.length > 255) throw _XtSource.wrong;
            }
            if (fields.length != count) throw _XtSource.wrong;
          }
        }
        layout = layouts[type] = _XtLayout(fields, type);
      }
      var length = 0;
      if (layout.variable) {
        length = s is _XtBinary ? s.int4() : s.pointer();
        if (length < 0 || length > s.left) throw _XtSource.cut;
      }
      final index = s.pointer();
      if (_kept.contains(type)) {
        final values = <Object?>[];
        for (final field in layout.fields) {
          if (!field.sent) continue;
          values.add(
            _value(
              s,
              field.type,
              field.count == 0 ? -1 : (field.count == 1 ? length : field.count),
            ),
          );
        }
        nodes[index] = _XtNode(type, layout, values);
      } else {
        for (final field in layout.fields) {
          if (!field.sent) continue;
          s.skip(
            field.type,
            field.count == 0 ? 1 : (field.count == 1 ? length : field.count),
          );
        }
      }
      if (userFields > 0 && layout.visible) s.skip(0x64, userFields);
    }
  }

  /// One value when [count] is negative, else that many.
  static Object? _value(_XtSource s, int type, int count) {
    if (count > s.left) throw _XtSource.cut;
    switch (type) {
      case 0x70: // p: the number of another node
        if (count < 0) return s.pointer();
        final out = Int32List(count);
        for (var k = 0; k < count; k++) {
          out[k] = s.pointer();
        }
        return out;
      case 0x66: // f: a real
        if (count < 0) return s.real();
        final out = Float64List(count);
        for (var k = 0; k < count; k++) {
          out[k] = s.real();
        }
        return out;
      case 0x64 || 0x74 || 0x6E || 0x77 || 0x75: // d t n w u: integers
        int one() => switch (type) {
          0x64 || 0x74 => s.int4(),
          0x75 => s.byte(),
          _ => s.short(),
        };
        if (count < 0) return one();
        final out = Int32List(count);
        for (var k = 0; k < count; k++) {
          out[k] = one();
        }
        return out;
      case 0x6C: // l: yes or no
        if (count < 0) return s.logical();
        return <bool>[for (var k = 0; k < count; k++) s.logical()];
      case 0x63: // c: characters
        return s.chars(count < 0 ? 1 : count);
      case 0x76 || 0x68: // v h: a place or a direction
        if (count < 0) return s.vector();
        return <CadPoint3?>[for (var k = 0; k < count; k++) s.vector()];
      case 0x69 || 0x62: // i b: a range, a box
        final each = type == 0x69 ? 2 : 6;
        final out = Float64List((count < 0 ? 1 : count) * each);
        for (var k = 0; k < out.length; k++) {
          out[k] = s.real();
        }
        return out;
    }
    throw _XtSource.wrong;
  }
}

/// A place on a surface from the two numbers the file knows it by.
typedef _XtAt = CadPoint3? Function(double u, double v);

/// A curve drawn on a surface, in the surface's own two numbers: where a
/// face's edge is known only as a line across that face.
class _XtLiftedCurve extends _Curve {
  _XtLiftedCurve(this.flat, this.onto);

  /// The curve in (u, v), as x and y.
  final _SplineCurve flat;
  final _XtAt onto;
  final Map<int, List<CadPoint3>> _sampled = <int, List<CadPoint3>>{};

  @override
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  }) => _PointsCurve.trim(
    _sampled[spanSteps] ??= _lift(spanSteps, arcStep),
    a,
    b,
    closed: closed,
    forward: forward,
  );

  CadPoint3? _at(int k, double t) {
    final uv = flat._at(k, t);
    return onto(uv.x, uv.y);
  }

  /// A span that is straight in (u, v) may go right round a cylinder in
  /// space, so the chords each span gets come from how far it turns there.
  List<CadPoint3> _lift(int perSpan, double arcStep) {
    final n = flat.control.length;
    final p = flat.degree;
    final knots = flat.knots;
    final out = <CadPoint3>[];
    void add(CadPoint3? q) {
      if (q != null && q.x.isFinite && q.y.isFinite && q.z.isFinite) out.add(q);
    }

    var last = -1;
    for (var k = p; k < n; k++) {
      final t0 = knots[k];
      final t1 = knots[k + 1];
      if (t1 - t0 <= 1e-12 * (1 + t0.abs() + t1.abs())) continue;
      const probes = 12;
      var turn = 0.0;
      var from = _at(k, t0);
      CadPoint3? heading;
      for (var s = 1; s <= probes; s++) {
        final to = _at(k, t0 + (t1 - t0) * s / probes);
        if (from == null || to == null) {
          from = to;
          continue;
        }
        final chord = to - from;
        from = to;
        if (chord.dot(chord) <= 0) continue;
        final was = heading;
        if (was != null) {
          turn += math.atan2(was.cross(chord).length, was.dot(chord));
        }
        heading = chord;
      }
      final steps = math.max(
        p > 1 ? perSpan : 1,
        math.min(math.max(perSpan * 6, 48), (turn / arcStep).ceil()),
      );
      for (var s = 0; s < steps; s++) {
        add(_at(k, t0 + (t1 - t0) * s / steps));
      }
      last = k;
    }
    if (last >= 0) add(_at(last, knots[last + 1]));
    return out;
  }
}

/// Where two surfaces meet. The file gives points along the meeting, as far
/// apart as a chord between them may stray from it, and drawn as they stand
/// they show as corners: twenty to a circle. So the curve is taken smoothly
/// through them, and each point put in between is then moved onto both
/// surfaces, when they are ones a point can simply be dropped onto.
class _XtMeetingCurve extends _Curve {
  _XtMeetingCurve(this.points, this.first, this.second);

  /// As the file has them, no two the same.
  final List<CadPoint3> points;

  /// What drops a point onto each of the two surfaces.
  final CadPoint3 Function(CadPoint3)? first;
  final CadPoint3 Function(CadPoint3)? second;
  final Map<int, List<CadPoint3>> _sampled = <int, List<CadPoint3>>{};

  @override
  List<CadPoint3>? between(
    CadPoint3 a,
    CadPoint3 b, {
    required bool closed,
    required bool forward,
    required double arcStep,
    required int spanSteps,
  }) => _PointsCurve.trim(
    _sampled[spanSteps] ??= _filled(arcStep),
    a,
    b,
    closed: closed,
    forward: forward,
  );

  /// A smooth curve through four points in a row, between the middle two:
  /// [f] of the way from [b] to [c]. Each stretch counts for the square root
  /// of its length, which keeps the curve from looping where the points are
  /// unevenly spread.
  static CadPoint3 _through(
    CadPoint3 a,
    CadPoint3 b,
    CadPoint3 c,
    CadPoint3 d,
    double f,
  ) {
    final t1 = math.sqrt((b - a).length);
    final t2 = t1 + math.sqrt((c - b).length);
    final t3 = t2 + math.sqrt((d - c).length);
    if (!(t1 > 0) || !(t2 > t1) || !(t3 > t2)) return b + (c - b) * f;
    final t = t1 + (t2 - t1) * f;
    final a1 = a * ((t1 - t) / t1) + b * (t / t1);
    final a2 = b * ((t2 - t) / (t2 - t1)) + c * ((t - t1) / (t2 - t1));
    final a3 = c * ((t3 - t) / (t3 - t2)) + d * ((t - t2) / (t3 - t2));
    final b1 = a1 * ((t2 - t) / t2) + a2 * (t / t2);
    final b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1));
    return b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1));
  }

  /// [q] moved onto both surfaces, by dropping it onto each in turn; left
  /// where it is when that takes it further than [reach].
  CadPoint3 _settled(CadPoint3 q, double reach) {
    final a = first;
    final b = second;
    if (a == null || b == null) return q;
    var at = q;
    for (var k = 0; k < 12; k++) {
      final next = b(a(at));
      final moved = (next - at).length;
      at = next;
      if (moved <= 1e-10 * (1 + reach)) break;
    }
    if (!at.x.isFinite || !at.y.isFinite || !at.z.isFinite) return q;
    return (at - q).length <= reach ? at : q;
  }

  List<CadPoint3> _filled(double arcStep) {
    final p = points;
    final n = p.length;
    if (n < 3) return p;
    final loops = _samePoint(p.first, p.last);
    final before = loops ? p[n - 2] : p[0] * 2.0 - p[1];
    final after = loops ? p[1] : p[n - 1] * 2.0 - p[n - 2];
    CadPoint3 at(int i) => i < 0 ? before : (i >= n ? after : p[i]);
    // How far the curve turns at each point the file gives.
    final turn = Float64List(n);
    for (var i = 0; i < n; i++) {
      final a = at(i) - at(i - 1);
      final b = at(i + 1) - at(i);
      turn[i] = math.atan2(a.cross(b).length, a.dot(b));
    }
    // And how far each surface does between one point and the next: a curve
    // can run nearly straight a third of the way round a cone, and the face
    // beside it is cut as if the curve followed the cone between its points.
    double round(
      CadPoint3 Function(CadPoint3)? drop,
      CadPoint3 a,
      CadPoint3 b,
    ) {
      if (drop == null) return 0;
      final mid = (a + b) * 0.5;
      final chord = (b - a).length;
      // How far the middle of the chord is from the surface, as the angle of
      // the arc that would bow that far.
      final bow = (drop(mid) - mid).length;
      return chord <= 0 ? 0 : 4 * math.atan2(2 * bow, chord);
    }

    final out = <CadPoint3>[p.first];
    for (var i = 0; i + 1 < n; i++) {
      final bend = math.max(
        math.max(turn[i], turn[i + 1]),
        math.max(round(first, p[i], p[i + 1]), round(second, p[i], p[i + 1])),
      );
      final steps = (bend / arcStep).ceil().clamp(1, 12);
      final reach = (p[i + 1] - p[i]).length / 2;
      for (var s = 1; s < steps; s++) {
        final q = _through(at(i - 1), p[i], p[i + 1], at(i + 2), s / steps);
        out.add(_settled(q, reach));
      }
      out.add(p[i + 1]);
    }
    return out;
  }
}

/// Reads the boundary representation out of a Parasolid file, into the shapes
/// [_StepReader] cuts into chords and triangles.
///
/// 1. Parts: every body, where the assemblies of the file put it; a body no
///    assembly places is shown where it was drawn.
/// 2. Edges: from one vertex to the other along the edge's curve — a line, a
///    circle, an ellipse, a spline, the meeting of two surfaces (which the
///    file gives as points along it), or a curve drawn on a face.
/// 3. Faces: on a plane, a cylinder, a cone, a sphere, a torus, a spline
///    surface, or a curve moved along a line or turned round an axis. A face
///    on a surface that is an offset or a blend of others is shown by its
///    edges alone.
class _XtReader extends _StepReader {
  _XtReader(this._x) : super(Uint8List(0)) {
    _sort();
  }

  final _XtFile _x;

  /// A Parasolid file is in metres whatever the part was drawn in.
  static const double _mm = 1000;

  /// What each body is made of, by the body's node number; under 0, faces
  /// and edges that belong to no body.
  final Map<int, _Shape> _shapes = <int, _Shape>{};
  final HashMap<int, _XtAt?> _places = HashMap<int, _XtAt?>();
  int _vertices = 0;

  /// What following the file's rings may still cost: a damaged file can make
  /// a ring that never comes back to its start.
  int _steps = 0;

  @override
  String get _format => 'PARASOLID';

  @override
  bool get _hasEdges => _shapes.values.any((shape) => !shape.isEmpty);

  @override
  int get _vertexCount => _vertices;

  @override
  String _unitOf(double scale) => 'm→mm';

  // ── fields ───────────────────────────────────────────────────────────────

  _XtNode? _xNode(int index) => index <= 0 ? null : _x.nodes[index];

  static Object? _xGet(_XtNode? node, String field) {
    if (node == null) return null;
    final slot = node.layout.slots[field];
    return slot == null ? null : node.values[slot];
  }

  /// The node number in [field], 0 for none.
  static int _xPtr(_XtNode? node, String field) {
    final v = _xGet(node, field);
    return v is int && v > 0 ? v : 0;
  }

  static double? _xNum(_XtNode? node, String field) {
    final v = _xGet(node, field);
    return v is double && v.isFinite ? v : null;
  }

  static int? _xInt(_XtNode? node, String field) {
    final v = _xGet(node, field);
    return v is int && v != _XtSource.unset ? v : null;
  }

  /// A direction.
  static CadPoint3? _xVec(_XtNode? node, String field) {
    final v = _xGet(node, field);
    return v is CadPoint3 && v.x.isFinite && v.y.isFinite && v.z.isFinite
        ? v
        : null;
  }

  /// A place, in millimetres.
  static CadPoint3? _xPlace(_XtNode? node, String field) {
    final v = _xVec(node, field);
    return v == null ? null : v * _mm;
  }

  /// `+` unless the file says `-`.
  static bool _xPlus(_XtNode? node) => _xGet(node, 'sense') != '-';

  _Frame? _xFrame(_XtNode node, String origin, String axis) {
    final o = _xPlace(node, origin);
    return o == null
        ? null
        : _Frame.of(o, _xVec(node, axis), _xVec(node, 'x_axis'));
  }

  // ── what the file holds, and where ───────────────────────────────────────

  /// The body a shell is part of: through its region, or directly in a file
  /// from before bodies had regions.
  int _bodyOfShell(int index) {
    final shell = _xNode(index);
    if (shell == null || shell.type != 13) return 0;
    final region = _xNode(_xPtr(shell, 'region'));
    final body = region != null && region.type == 19
        ? _xPtr(region, 'body')
        : 0;
    return body != 0 ? body : _xPtr(shell, 'body');
  }

  _Shape _shapeOf(int body) {
    final node = _xNode(body);
    return _shapes[node != null && node.type == 12 ? body : 0] ??= _Shape();
  }

  /// Sorts every face and edge of the file under the body it belongs to.
  void _sort() {
    final faces = <int>[];
    final edges = <int>[];
    _x.nodes.forEach((index, node) {
      switch (node.type) {
        case 14:
          faces.add(index);
        case 16:
          edges.add(index);
        case 18:
          _vertices++;
      }
    });
    _steps = 8 * _x.nodes.length + 10000;
    final owner = HashMap<int, int>();
    for (final index in faces) {
      final face = _x.nodes[index]!;
      var body = _bodyOfShell(_xPtr(face, 'shell'));
      if (body == 0) body = _bodyOfShell(_xPtr(face, 'front_shell'));
      _shapeOf(body).faces.add(index);
      // The edges round it: each loop's ring of fins, each fin an edge.
      final met = HashSet<int>();
      final loops = HashSet<int>();
      var loop = _xPtr(face, 'loop');
      while (loop != 0 && loops.add(loop)) {
        final ring = _xNode(loop);
        if (ring == null || ring.type != 15) break;
        final first = _xPtr(ring, 'halfedge');
        var fin = first;
        while (fin != 0 && _steps-- > 0) {
          final node = _xNode(fin);
          if (node == null || node.type != 17) break;
          final edge = _xPtr(node, 'edge');
          if (edge != 0) {
            if (!met.add(edge)) _twice.add(edge);
            final was = _edgeFace[edge];
            if (was == null) {
              _edgeFace[edge] = index;
            } else if (was != index) {
              _edgeFace[edge] = -1;
            }
            owner.putIfAbsent(edge, () => body);
          }
          fin = _xPtr(node, 'forward');
          if (fin == first) break;
        }
        loop = _xPtr(ring, 'next');
      }
    }
    for (final index in edges) {
      var body = owner[index];
      if (body == null) {
        // An edge of a wire, which bounds no face: its shell or body says.
        final holder = _xPtr(_x.nodes[index], 'owner');
        body = _xNode(holder)?.type == 12 ? holder : _bodyOfShell(holder);
      }
      _shapeOf(body).edges.add(index);
    }
  }

  /// What an instance does to the part it places: turn, shift and scale, with
  /// the scale on its own.
  (_Affine, double)? _xTransform(int index) {
    final node = _xNode(index);
    if (node == null || node.type != 100) return null;
    final m = _xGet(node, 'rotation_matrix');
    if (m is! Float64List || m.length != 9 || m.any((v) => !v.isFinite)) {
      return null;
    }
    final t = _xPlace(node, 'translation_vector') ?? const CadPoint3(0, 0, 0);
    final scale = _xNum(node, 'scale') ?? 1;
    if (!(scale > 0)) return null;
    return (
      _Affine(
        m[0] * scale,
        m[1] * scale,
        m[2] * scale,
        m[3] * scale,
        m[4] * scale,
        m[5] * scale,
        m[6] * scale,
        m[7] * scale,
        m[8] * scale,
        t.x * scale,
        t.y * scale,
        t.z * scale,
      ),
      scale,
    );
  }

  @override
  List<_Instance> _instances() {
    // Each assembly's instances, and the parts some instance places: a part
    // none does stands on its own.
    final within = HashMap<int, List<_XtNode>>();
    final placed = HashSet<int>();
    final parts = <int>[];
    _x.nodes.forEach((index, node) {
      if (node.type == 10 || node.type == 12) {
        parts.add(index);
      } else if (node.type == 11) {
        final part = _xPtr(node, 'part');
        if (part == 0) return;
        (within[_xPtr(node, 'assembly')] ??= <_XtNode>[]).add(node);
        placed.add(part);
      }
    });
    final out = <_Instance>[];
    var budget = 200000;
    void place(int part, _Affine at, double scale, Set<int> path) {
      if (out.length >= _StepReader._maxInstances || budget-- <= 0) return;
      final node = _xNode(part);
      if (node == null) return;
      if (node.type == 12) {
        final shape = _shapes[part];
        if (shape != null && !shape.isEmpty) {
          out.add(_Instance(shape, at, scale));
        }
        return;
      }
      if (node.type != 10 || path.length > 24 || !path.add(part)) return;
      for (final instance in within[part] ?? const <_XtNode>[]) {
        final moved = _xTransform(_xPtr(instance, 'transform'));
        place(
          _xPtr(instance, 'part'),
          moved == null ? at : at * moved.$1,
          moved == null ? scale : scale * moved.$2,
          path,
        );
      }
      path.remove(part);
    }

    for (final part in parts) {
      if (!placed.contains(part)) place(part, _Affine.identity, 1, <int>{});
    }
    final loose = _shapes[0];
    if (loose != null && !loose.isEmpty) {
      out.add(_Instance(loose, _Affine.identity, 1));
    }
    if (out.isEmpty) {
      // Parts that only place one another, round in a ring: each where it
      // was drawn.
      for (final shape in _shapes.values) {
        if (!shape.isEmpty) out.add(_Instance(shape, _Affine.identity, 1));
      }
    }
    return out;
  }

  // ── curves and edges ─────────────────────────────────────────────────────

  CadPoint3? _xVertex(int index) {
    final vertex = _xNode(index);
    if (vertex == null || vertex.type != 18) return null;
    final point = _xNode(_xPtr(vertex, 'point'));
    return point == null || point.type != 29 ? null : _xPlace(point, 'pvec');
  }

  /// The knots of a spline written out in full, each as often as it counts.
  /// The file may keep room for more than the [distinct] it has.
  List<double>? _xKnots(int counts, int values, int? distinct, int total) {
    final mult = _xGet(_xNode(counts), 'mult');
    final knots = _xGet(_xNode(values), 'knots');
    if (mult is! Int32List || knots is! Float64List) return null;
    final count = distinct ?? math.min(mult.length, knots.length);
    if (count < 2 || count > mult.length || count > knots.length) return null;
    if (total > 1 << 20) return null;
    final out = <double>[];
    for (var i = 0; i < count; i++) {
      final m = mult[i];
      final k = knots[i];
      if (m < 1 || out.length + m > total || !k.isFinite) return null;
      if (out.isNotEmpty && k < out.last) return null;
      for (var j = 0; j < m; j++) {
        out.add(k);
      }
    }
    return out.length == total ? out : null;
  }

  /// A spline curve (node type 134): in space, or when [flat] in the (u, v)
  /// of a surface, as x and y.
  _SplineCurve? _xSpline(_XtNode? curve, {required bool flat}) {
    if (curve == null || curve.type != 134) return null;
    final nurbs = _xNode(_xPtr(curve, 'nurbs'));
    if (nurbs == null || nurbs.type != 136) return null;
    final degree = _xInt(nurbs, 'degree');
    final n = _xInt(nurbs, 'n_vertices');
    final dim = _xInt(nurbs, 'vertex_dim');
    final v = _xGet(_xNode(_xPtr(nurbs, 'bspline_vertices')), 'vertices');
    if (degree == null || n == null || dim == null || v is! Float64List) {
      return null;
    }
    if (degree < 1 || degree > 24 || n < degree + 1) return null;
    // A weighted point is written already multiplied by its weight, which
    // comes last.
    final plain = flat ? 2 : 3;
    if (dim != plain && dim != plain + 1) return null;
    if (v.length < n * dim) return null;
    final knots = _xKnots(
      _xPtr(nurbs, 'knot_mult'),
      _xPtr(nurbs, 'knots'),
      _xInt(nurbs, 'n_knots'),
      n + degree + 1,
    );
    if (knots == null) return null;
    final scale = flat ? 1.0 : _mm;
    final control = <CadPoint3>[];
    final weights = dim == plain ? null : <double>[];
    for (var i = 0; i < n; i++) {
      final at = i * dim;
      var w = 1.0;
      if (weights != null) {
        w = v[at + plain];
        if (!(w > 0)) return null;
        weights.add(w);
      }
      final x = v[at] / w * scale;
      final y = v[at + 1] / w * scale;
      final z = flat ? 0.0 : v[at + 2] / w * scale;
      if (!x.isFinite || !y.isFinite || !z.isFinite) return null;
      control.add(CadPoint3(x, y, z));
    }
    return _SplineCurve(degree, control, knots, weights);
  }

  @override
  _Curve? _readCurve(int id, int depth) {
    final node = _xNode(id);
    if (node == null || depth > 6) return null;
    switch (node.type) {
      case 31: // a circle
        final frame = _xFrame(node, 'centre', 'normal');
        final r = _xNum(node, 'radius');
        if (frame == null || r == null) return null;
        return _ConicCurve(frame, r * _mm, r * _mm);
      case 32: // an ellipse
        final frame = _xFrame(node, 'centre', 'normal');
        final major = _xNum(node, 'major_radius');
        final minor = _xNum(node, 'minor_radius');
        if (frame == null || major == null || minor == null) return null;
        return _ConicCurve(frame, major * _mm, minor * _mm);
      case 133: // a stretch of another curve
        return _curve(_xPtr(node, 'basis_curve'), depth + 1);
      case 134:
        return _xSpline(node, flat: false);
      case 38: // where two surfaces meet: the file gives points along it
        final chart = _xGet(_xNode(_xPtr(node, 'chart')), 'hvec');
        if (chart is! List<CadPoint3?>) return null;
        final points = <CadPoint3>[];
        for (final p in chart) {
          if (p == null || !p.x.isFinite || !p.y.isFinite || !p.z.isFinite) {
            continue;
          }
          final q = p * _mm;
          if (points.isEmpty || !_samePoint(points.last, q)) points.add(q);
        }
        if (points.length < 2) return null;
        final pair = _xGet(node, 'surface');
        final both = pair is Int32List && pair.length == 2;
        return _XtMeetingCurve(
          points,
          both ? _xDropOnto(pair[0]) : null,
          both ? _xDropOnto(pair[1]) : null,
        );
      case 137: // a curve drawn on a surface
        final flat = _xSpline(_xNode(_xPtr(node, 'b_curve')), flat: true);
        final onto = _xPlaceOn(_xPtr(node, 'surface'));
        if (flat != null && onto != null) return _XtLiftedCurve(flat, onto);
        final original = _xPtr(node, 'original');
        return original == 0 ? null : _curve(original, depth + 1);
    }
    // A line (30) is straight, which is what no curve means here.
    return null;
  }

  /// Somewhere on a curve that has no ends: where an edge with no vertex,
  /// a ring, is taken to start.
  CadPoint3? _xStart(_Curve? curve) {
    if (curve is _ConicCurve) return curve.frame.at(curve.rx, 0, 0);
    if (curve is _PointsCurve) return curve.points.first;
    if (curve is _XtMeetingCurve) return curve.points.first;
    List<CadPoint3>? points;
    if (curve is _SplineCurve) {
      points = curve._sample(1, math.pi);
    } else if (curve is _XtLiftedCurve) {
      points = curve._lift(1, math.pi);
    }
    return points == null || points.isEmpty ? null : points.first;
  }

  @override
  List<CadPoint3> _readEdge(int id) {
    final edge = _xNode(id);
    if (edge == null || edge.type != 16) return const <CadPoint3>[];
    // An edge has a fin that runs its way and one that runs against it; the
    // edge ends where the first points and starts where the second does.
    final fin = _xNode(_xPtr(edge, 'halfedge'));
    final back = _xNode(_xPtr(fin, 'other'));
    var p1 = _xVertex(_xPtr(back, 'vertex'));
    var p2 = _xVertex(_xPtr(fin, 'vertex'));

    // The curve is the edge's own. An edge that only nearly meets its faces
    // has none: each of its fins has a curve drawn on that fin's face, which
    // runs the way the fin does.
    var curveId = _xPtr(edge, 'curve');
    var withEdge = true;
    if (curveId == 0) {
      var at = fin;
      for (var k = 0; k < 8 && at != null && at.type == 17; k++) {
        final own = _xPtr(at, 'curve');
        if (own != 0) {
          curveId = own;
          withEdge = _xPlus(at);
          break;
        }
        at = _xNode(_xPtr(at, 'other'));
      }
    }
    var node = _xNode(curveId);
    CadPoint3? from;
    if (node != null && node.type == 133) {
      // A stretch of a curve says where it starts; which way the edge runs
      // along it is the whole curve's to say.
      from = _xPlace(node, 'point_1');
      node = _xNode(_xPtr(node, 'basis_curve'));
    }
    final curve = _curve(curveId);
    final forward = _xPlus(node);

    // A ring has no vertex: it starts wherever its curve does.
    p1 ??= p2;
    p2 ??= p1;
    if (p1 == null || p2 == null) {
      final start = from ?? _xStart(curve);
      if (start == null) return const <CadPoint3>[];
      p1 = p2 = start;
    }
    final closed =
        (p1 - p2).length <= 1e-7 * (1 + math.max(p1.length, p2.length));
    final points = withEdge
        ? _edgeAlong(id, curve, p1, p2, closed: closed, forward: forward)
        : _edgeAlong(
            id,
            curve,
            p2,
            p1,
            closed: closed,
            forward: forward,
          ).reversed.toList();
    if (closed && points.length > 2 && !_samePoint(points.first, points.last)) {
      points.add(points.first);
    }
    return points;
  }

  /// The corners of loop [id], once round, the way the loop runs: each fin
  /// its edge's points, forwards or backwards as the fin says. Null when an
  /// edge of it cannot be read.
  @override
  List<CadPoint3>? _loopPoints(int? id) {
    final loop = _xNode(id ?? 0);
    if (loop == null || loop.type != 15) return null;
    final out = <CadPoint3>[];
    final first = _xPtr(loop, 'halfedge');
    var fin = first;
    var count = 0;
    while (fin != 0) {
      final node = _xNode(fin);
      if (node == null || node.type != 17 || count++ > 100000) return null;
      final edge = _xPtr(node, 'edge');
      // A fin with no edge is a lone vertex in the face: no boundary.
      if (edge == 0) return const <CadPoint3>[];
      final points = _edgePoints(edge);
      if (points.isEmpty) return null;
      final forward = _xPlus(node);
      final n = points.length;
      for (var i = 0; i < n; i++) {
        final p = forward ? points[i] : points[n - 1 - i];
        if (out.isEmpty || !_samePoint(out.last, p)) out.add(p);
      }
      fin = _xPtr(node, 'forward');
      if (fin == first) break;
    }
    while (out.length > 1 && _samePoint(out.first, out.last)) {
      out.removeLast();
    }
    return out;
  }

  // ── surfaces and faces ───────────────────────────────────────────────────

  /// A spline surface (node type 124). The file writes its control points a
  /// row for each step along u, v running fastest, and a weighted point
  /// already multiplied by its weight.
  _SplineSurface? _xSplineSurface(_XtNode node, {required bool asWritten}) {
    final nurbs = _xNode(_xPtr(node, 'nurbs'));
    if (nurbs == null || nurbs.type != 126) return null;
    final p = _xInt(nurbs, 'u_degree');
    final q = _xInt(nurbs, 'v_degree');
    final nu = _xInt(nurbs, 'n_u_vertices');
    final nv = _xInt(nurbs, 'n_v_vertices');
    final dim = _xInt(nurbs, 'vertex_dim');
    final v = _xGet(_xNode(_xPtr(nurbs, 'bspline_vertices')), 'vertices');
    if (p == null || q == null || nu == null || nv == null || dim == null) {
      return null;
    }
    if (v is! Float64List || (dim != 3 && dim != 4)) return null;
    if (nu < 2 || nv < 2 || nu > 1 << 16 || nv > 1 << 16) return null;
    if (v.length < nu * nv * dim) return null;
    if (p < 1 || q < 1 || p > 24 || q > 24) return null;
    final knotsU = _xKnots(
      _xPtr(nurbs, 'u_knot_mult'),
      _xPtr(nurbs, 'u_knots'),
      _xInt(nurbs, 'n_u_knots'),
      nu + p + 1,
    );
    final knotsV = _xKnots(
      _xPtr(nurbs, 'v_knot_mult'),
      _xPtr(nurbs, 'v_knots'),
      _xInt(nurbs, 'n_v_knots'),
      nv + q + 1,
    );
    if (knotsU == null || knotsV == null) return null;
    final net = <List<CadPoint3>>[];
    final weights = dim == 4 ? <List<double>>[] : null;
    for (var i = 0; i < nu; i++) {
      final row = <CadPoint3>[];
      final weightRow = <double>[];
      for (var j = 0; j < nv; j++) {
        final at = (i * nv + j) * dim;
        final w = dim == 4 ? v[at + 3] : 1.0;
        if (!(w > 0)) return null;
        final x = v[at] / w * _mm;
        final y = v[at + 1] / w * _mm;
        final z = v[at + 2] / w * _mm;
        if (!x.isFinite || !y.isFinite || !z.isFinite) return null;
        row.add(CadPoint3(x, y, z));
        weightRow.add(w);
      }
      net.add(row);
      weights?.add(weightRow);
    }
    return asWritten
        ? _SplineSurface._make(p, q, net, weights, knotsU, knotsV, false)
        : _SplineSurface.of(
            degreeU: p,
            degreeV: q,
            net: net,
            weights: weights,
            knotsU: knotsU,
            knotsV: knotsV,
          );
  }

  @override
  _Surface? _readSurface(int id, int depth) {
    final node = _xNode(id);
    if (node == null) return null;
    switch (node.type) {
      case 50:
        final frame = _xFrame(node, 'pvec', 'normal');
        return frame == null ? null : _PlaneSurface(frame);
      case 51:
        final frame = _xFrame(node, 'pvec', 'axis');
        final r = _xNum(node, 'radius');
        if (frame == null || r == null || r <= 0) return null;
        return _CylinderSurface(frame, r * _mm);
      case 52:
        final frame = _xFrame(node, 'pvec', 'axis');
        final r = _xNum(node, 'radius');
        final sin = _xNum(node, 'sin_half_angle');
        final cos = _xNum(node, 'cos_half_angle');
        if (frame == null || r == null || sin == null || cos == null) {
          return null;
        }
        if (r < 0 || cos.abs() < 1e-9) return null;
        return _ConeSurface(frame, r * _mm, sin / cos);
      case 53:
        final frame = _xFrame(node, 'centre', 'axis');
        final r = _xNum(node, 'radius');
        if (frame == null || r == null || r <= 0) return null;
        return _SphereSurface(frame, r * _mm);
      case 54:
        final frame = _xFrame(node, 'centre', 'axis');
        final major = _xNum(node, 'major_radius');
        final minor = _xNum(node, 'minor_radius');
        if (frame == null || major == null || minor == null) return null;
        if (minor <= 0 || major <= -minor) return null;
        return major > minor
            ? _TorusSurface(frame, major * _mm, minor * _mm)
            : _SpindleSurface(frame, major * _mm, minor * _mm);
      case 124:
        return _xSplineSurface(node, asWritten: false);
    }
    return null;
  }

  @override
  _Surface? _sweptSurface(int? id, List<_Loop> loops) {
    final node = _xNode(id ?? 0);
    if (node == null || loops.isEmpty) return null;
    switch (node.type) {
      case 67: // a curve moved along a line
        final profile = _profile(_xPtr(node, 'section'));
        final along = _xVec(node, 'sweep');
        if (profile == null || along == null || along.length < 1e-12) {
          return null;
        }
        return _extruded(profile, along, loops);
      case 68: // a curve turned round an axis
        final origin = _xPlace(node, 'base');
        final axis = _xVec(node, 'axis');
        if (origin == null || axis == null || axis.length < 1e-12) return null;
        final z = axis.normalized();
        final section = _xPtr(node, 'profile');
        var profile = _profile(section);
        if (profile == null) {
          var line = _xNode(section);
          if (line != null && line.type == 133) {
            line = _xNode(_xPtr(line, 'basis_curve'));
          }
          if (line == null || line.type != 30) return null;
          final start = _xPlace(line, 'pvec');
          final way = _xVec(line, 'direction');
          if (start == null || way == null || way.length < 1e-12) return null;
          profile = _lineProfile(start, way, origin, z, loops);
          if (profile == null) return null;
        }
        return _revolved(profile, origin, z);
    }
    return null;
  }

  @override
  _FaceMesh? _readFace(int id) {
    final face = _xNode(id);
    if (face == null || face.type != 14) return null;
    final loops = <_Loop>[];
    final seen = HashSet<int>();
    var corners = 0;
    var loop = _xPtr(face, 'loop');
    while (loop != 0 && seen.add(loop)) {
      final points = _loopPoints(loop);
      if (points == null) return null;
      if (points.length >= 3) {
        corners += points.length;
        // Nothing says which loop is the outline and which a hole: the
        // widest is the outline.
        loops.add(_Loop(points, outer: false));
      }
      loop = _xPtr(_xNode(loop), 'next');
    }
    final surfaceId = _xPtr(face, 'surface');
    final surface = _xNode(surfaceId);
    // The face looks the way its surface does when the two agree. A curve
    // turned round an axis is built here with its two directions the other
    // way about, which turns its own normal over.
    final same = (_xPlus(face) == _xPlus(surface)) != (surface?.type == 68);
    return _faceOn(id, loops, corners, surfaceId, same);
  }

  // ── the nearest place on a surface ───────────────────────────────────────

  /// What moves a point onto surface [surface] by the shortest way, for the
  /// surfaces where that is a line of arithmetic.
  CadPoint3 Function(CadPoint3)? _xDropOnto(int surface) {
    final node = _xNode(surface);
    if (node == null) return null;
    switch (node.type) {
      case 50:
        final frame = _xFrame(node, 'pvec', 'normal');
        if (frame == null) return null;
        return (q) => q - frame.z * (q - frame.o).dot(frame.z);
      case 51:
        final frame = _xFrame(node, 'pvec', 'axis');
        final radius = _xNum(node, 'radius');
        if (frame == null || radius == null) return null;
        final r = radius * _mm;
        return (q) {
          final l = frame.local(q);
          final h = math.sqrt(l.x * l.x + l.y * l.y);
          return h < 1e-12 ? q : frame.at(l.x * r / h, l.y * r / h, l.z);
        };
      case 52:
        final frame = _xFrame(node, 'pvec', 'axis');
        final radius = _xNum(node, 'radius');
        final sin = _xNum(node, 'sin_half_angle');
        final cos = _xNum(node, 'cos_half_angle');
        if (frame == null || radius == null || sin == null || cos == null) {
          return null;
        }
        if (cos.abs() < 1e-9) return null;
        final r = radius * _mm;
        final slope = sin / cos;
        return (q) {
          // Onto the cone's straight side, in the half plane through q.
          final l = frame.local(q);
          final h = math.sqrt(l.x * l.x + l.y * l.y);
          if (h < 1e-12) return q;
          final t = ((h - r) * slope + l.z) / (slope * slope + 1);
          final out = r + t * slope;
          return out <= 0 ? q : frame.at(l.x * out / h, l.y * out / h, t);
        };
      case 53:
        final centre = _xPlace(node, 'centre');
        final radius = _xNum(node, 'radius');
        if (centre == null || radius == null) return null;
        final r = radius * _mm;
        return (q) {
          final d = q - centre;
          final far = d.length;
          return far < 1e-12 ? q : centre + d * (r / far);
        };
      case 54:
        final frame = _xFrame(node, 'centre', 'axis');
        final major = _xNum(node, 'major_radius');
        final minor = _xNum(node, 'minor_radius');
        if (frame == null || major == null || minor == null) return null;
        final a = major * _mm;
        final b = minor * _mm;
        return (q) {
          // Onto the tube's own circle, in the half plane through q.
          final l = frame.local(q);
          final h = math.sqrt(l.x * l.x + l.y * l.y);
          final far = math.sqrt((h - a) * (h - a) + l.z * l.z);
          if (h < 1e-12 || far < 1e-12) return q;
          final out = a + (h - a) * b / far;
          return frame.at(l.x * out / h, l.y * out / h, l.z * b / far);
        };
    }
    return null;
  }

  // ── a place on a surface from its two numbers ────────────────────────────

  _XtAt? _xPlaceOn(int surface) {
    if (surface == 0) return null;
    if (_places.containsKey(surface)) return _places[surface];
    _places[surface] = null; // a surface made from itself is no surface
    return _places[surface] = _readPlaceOn(surface);
  }

  /// A place on a curve from its one number.
  CadPoint3? Function(double t)? _xAlong(int curve, [int depth = 0]) {
    final node = _xNode(curve);
    if (node == null || depth > 4) return null;
    switch (node.type) {
      case 30:
        final start = _xPlace(node, 'pvec');
        final way = _xVec(node, 'direction');
        if (start == null || way == null) return null;
        return (t) => start + way * (t * _mm);
      case 31 || 32:
        final frame = _xFrame(node, 'centre', 'normal');
        final a = _xNum(node, node.type == 31 ? 'radius' : 'major_radius');
        final b = _xNum(node, node.type == 31 ? 'radius' : 'minor_radius');
        if (frame == null || a == null || b == null) return null;
        return (t) => frame.at(a * _mm * math.cos(t), b * _mm * math.sin(t), 0);
      case 133:
        return _xAlong(_xPtr(node, 'basis_curve'), depth + 1);
      case 134:
        final spline = _xSpline(node, flat: false);
        if (spline == null) return null;
        final knots = spline.knots;
        final p = spline.degree;
        final n = spline.control.length;
        return (t) {
          final lo = knots[p];
          final hi = knots[n];
          final at = t < lo ? lo : (t > hi ? hi : t);
          var k = p;
          while (k < n - 1 && knots[k + 1] <= at) {
            k++;
          }
          return spline._at(k, at);
        };
    }
    return null;
  }

  _XtAt? _readPlaceOn(int surface) {
    final node = _xNode(surface);
    if (node == null) return null;
    switch (node.type) {
      case 50:
        final frame = _xFrame(node, 'pvec', 'normal');
        if (frame == null) return null;
        return (u, v) => frame.at(u * _mm, v * _mm, 0);
      case 51:
        final frame = _xFrame(node, 'pvec', 'axis');
        final radius = _xNum(node, 'radius');
        if (frame == null || radius == null) return null;
        final r = radius * _mm;
        return (u, v) => frame.at(r * math.cos(u), r * math.sin(u), v * _mm);
      case 52:
        final frame = _xFrame(node, 'pvec', 'axis');
        final radius = _xNum(node, 'radius');
        final sin = _xNum(node, 'sin_half_angle');
        final cos = _xNum(node, 'cos_half_angle');
        if (frame == null || radius == null || sin == null || cos == null) {
          return null;
        }
        if (cos.abs() < 1e-9) return null;
        final slope = sin / cos;
        return (u, v) {
          final r = (radius + v * slope) * _mm;
          return frame.at(r * math.cos(u), r * math.sin(u), v * _mm);
        };
      case 53:
        final frame = _xFrame(node, 'centre', 'axis');
        final radius = _xNum(node, 'radius');
        if (frame == null || radius == null) return null;
        final r = radius * _mm;
        return (u, v) => frame.at(
          r * math.cos(v) * math.cos(u),
          r * math.cos(v) * math.sin(u),
          r * math.sin(v),
        );
      case 54:
        final frame = _xFrame(node, 'centre', 'axis');
        final major = _xNum(node, 'major_radius');
        final minor = _xNum(node, 'minor_radius');
        if (frame == null || major == null || minor == null) return null;
        return (u, v) {
          final r = (major + minor * math.cos(v)) * _mm;
          return frame.at(
            r * math.cos(u),
            r * math.sin(u),
            minor * _mm * math.sin(v),
          );
        };
      case 124:
        final spline = _xSplineSurface(node, asWritten: true);
        return spline?.own;
      case 67:
        final section = _xAlong(_xPtr(node, 'section'));
        final sweep = _xVec(node, 'sweep');
        if (section == null || sweep == null) return null;
        return (u, v) {
          final q = section(u);
          return q == null ? null : q + sweep * (v * _mm);
        };
      case 68:
        final profile = _xAlong(_xPtr(node, 'profile'));
        final base = _xPlace(node, 'base');
        final axis = _xVec(node, 'axis');
        if (profile == null || base == null || axis == null) return null;
        final z = axis.normalized();
        return (u, v) {
          final q = profile(u);
          if (q == null) return null;
          final foot = base + z * (q - base).dot(z);
          final out = q - foot;
          return foot + out * math.cos(v) + z.cross(out) * math.sin(v);
        };
    }
    return null;
  }

  // ── a file with nothing to join its points ───────────────────────────────

  @override
  CadModel _cloud(String fileName, int maxPoints) {
    final tracker = _BoundsTracker();
    final all = <CadPoint3>[];
    for (final node in _x.nodes.values) {
      if (node.type != 29) continue;
      final p = _xPlace(node, 'pvec');
      if (p == null) continue;
      all.add(p);
      tracker.add(p);
    }
    final stride = math.max(1, (all.length / maxPoints).ceil());
    return CadModel(
      format: _format,
      fileName: fileName,
      unitLabel: 'm→mm',
      bounds: tracker.bounds,
      points: <CadPoint3>[for (var i = 0; i < all.length; i += stride) all[i]],
      pointCount: all.length,
      summaryNote: all.isEmpty
          ? 'Parasolid file stored; it holds no faces or edges to draw.'
          : 'Parasolid file with points and no faces or edges '
                '(${all.length} points).',
    );
  }
}

/// How every node type is laid out, and how that changed.
///
/// `@8000` starts the changes that came in with that version of the layouts.
/// `12 =BODY name:f …` is a whole node type: its number, its name, its fields
/// in order. `12 !` takes one away, `12 @NAME` renames one, and
/// `12 -5 +5,name:p` drops field 5 and then puts a field in at 5. A field is
/// `name:` and a letter for its kind (see [_XtField.type]), then `*` when the
/// node says how many it has or a number when it always has that many.
const String _xtHistory = r'''
@8000
10 =ASSEMBLY highest_node_id:d attributes_features:p attribute_chains:p list:p surface:p curve:p point:p key:p res_size:f res_linear:f ref_instance:p next:p previous:p state:u owner:p type:u sub_instance:p
11 =INSTANCE node_id:d attributes_features:p type:u part:p transform:p assembly:p next_in_part:p prev_in_part:p next_of_part:p prev_of_part:p
12 =BODY highest_node_id:d attributes_features:p attribute_chains:p surface:p curve:p point:p key:p res_size:f res_linear:f ref_instance:p next:p previous:p state:u owner:p body_type:u shell:p boundary_surface:p boundary_curve:p boundary_point:p region:p edge:p vertex:p
13 =SHELL node_id:d attributes_features:p body:p next:p face:p edge:p vertex:p region:p front_face:p
14 =FACE node_id:d attributes_features:p tolerance:f next:p previous:p loop:p shell:p surface:p sense:c next_on_surface:p previous_on_surface:p next_front:p previous_front:p front_shell:p
15 =LOOP node_id:d attributes_features:p halfedge:p face:p next:p
16 =EDGE node_id:d attributes_features:p tolerance:f halfedge:p previous:p next:p curve:p next_on_curve:p previous_on_curve:p owner:p
17 =HALFEDGE loop:p forward:p backward:p vertex:p other:p edge:p curve:p next_at_vx:p sense:c
18 =VERTEX node_id:d attributes_features:p halfedge:p previous:p next:p point:p tolerance:f owner:p
19 =REGION node_id:d attributes_features:p body:p next:p previous:p shell:p type:c
29 =POINT node_id:d attributes_features:p owner:p next:p previous:p pvec:v
30 =LINE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c pvec:v direction:v
31 =CIRCLE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c centre:v normal:v x_axis:v radius:f
32 =ELLIPSE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c centre:v normal:v x_axis:v major_radius:f minor_radius:f
33 =PARABOLA node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c origin:v normal:v x_axis:v focal_length:f
34 =HYPERBOLA node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c origin:v normal:v x_axis:v transverse_radius:f conjugate_radius:f
35 =PARACURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c seg:n cpc:p
36 =OBSOLETE_CPC node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c vertex_dimension:n segment_count:n order:n segment:p*
37 =PATCH_BOUND node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c boundary:c lh_patch:p rh_patch:p
38 =INTERSECTION node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c surface:p2 chart:p start:p end:p
39 =SILHOUETTE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c analytic_root:c from_infinity:l surface:p start:p end:p eye:v
40 =CHART base_parameter:f base_scale:f chart_count:n chordal_error:f angular_error:f parameter_error:f2 hvec:h*
41 =LIMIT type:c hvec:h*
42 =BASIC_SEGMENT t_length:f bezier_vertices:f*
43 =BSPLINE_CURVE knot_vector:p vertex_dimension:n vertex_count:n order:n bspline_vertices:p
44 =KNOT_VECTOR periodic:l knot_count:n knots:f*
45 =BSPLINE_VERTICES vertices:f*
46 =OFFSET_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c surface:p curve:p offset:f
47 =SUPER_SEGMENT split:f first:p last:p t_length:f
48 =CPC node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c bezier:p bspline:p
49 =OBSOLETE_SP_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c const_param:l segment_count:n order:n surface:p bezier_vertices:f*
50 =PLANE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c pvec:v normal:v x_axis:v
51 =CYLINDER node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c pvec:v axis:v radius:f x_axis:v
52 =CONE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c pvec:v axis:v radius:f sin_half_angle:f cos_half_angle:f x_axis:v
53 =SPHERE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c centre:v radius:f axis:v x_axis:v
54 =TORUS node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c centre:v axis:v major_radius:f minor_radius:f x_axis:v
55 =PIPE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c spine:p radius:f
56 =BLENDED_EDGE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c blend_type:c surface:p2 spine:p range:f2 thumb_weight:f2 boundary:p2 start:p end:p
57 =BLENDED_VERTEX node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c blend_type:c surface:p3 sub_surface:p3 boundary:p3 range:f3 thumb_weight:f3 centre:v
58 =BLEND_OVERLAP node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c surface:p2 sub_surface:p4 range:f4 thumb_weight:f4 blend_type:c2 overlap_type:c swap_u_v:l
59 =BLEND_BOUND node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c boundary:n blend:p
60 =OFFSET_SURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c check:c true_offset:l surface:p offset:f scale:f
61 =PARASURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c col:n row:n cps:p
62 =OBSOLETE_CPS node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c vertex_dimension:n col_count:n row_count:n u_order:n v_order:n patch:p*
63 =SILH_SURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c from_infinity:l surface:p eye:v
64 =BASIC_PATCH u_length:f v_length:f bezier_vertices:f*
66 =BSPLINE_SURF row_knots:p col_knots:p vertex_dimension:n col_count:n row_count:n u_order:n v_order:n bspline_vertices:p
67 =SWEPT_SURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c section:p sweep:v scale:f
68 =SPUN_SURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c profile:p base:v axis:v start:v end:v start_param:f end_param:f x_axis:v scale:f
69 =CPS node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c bezier:p bspline:p
70 =LIST node_id:d owner:p next:p previous:p list_type:d list_length:d block_length:d size_of_entry:d list_block:p finger_block:p finger_index:d
71 =REAL_LIS_BLOCK n_entries:d next_block:p entries:f*
72 =INTEGER_LIS_BLOCK n_entries:d next_block:p entries:d*
73 =TAG_LIS_BLOCK n_entries:d next_block:p entries:d*
74 =POINTER_LIS_BLOCK n_entries:d next_block:p entries:p*
79 =ATT_DEF_ID string:c*
80 =ATTRIB_DEF next:p identifier:p type_id:d actions:u8 legal_owners:l13 fields:u*
81 =ATTRIBUTE node_id:d definition:p owner:p next:p previous:p next_of_type:p previous_of_type:p fields:p*
82 =INT_VALUES values:d*
83 =REAL_VALUES values:f*
84 =CHAR_VALUES values:c*
85 =POINT_VALUES values:v*
86 =VECTOR_VALUES values:v*
87 =AXIS_VALUES values:v*
88 =TAG_VALUES values:d*
89 =DIRECTION_VALUES values:v*
90 =FEATURE node_id:d attributes_features:p owner:p next:p previous:p type:u first_member:p
91 =MEMBER_OF_FEATURE dummy_node_id:d owning_feature:p owner:p next:p previous:p next_member:p previous_member:p
96 =SHORT_VALUES values:n*
97 =BOX_VALUES values:b*
100 =TRANSFORM node_id:d owner:p next:p previous:p rotation_matrix:f9 translation_vector:v scale:f flag:d
101 =WORLD assembly:p attribute:p body:p list:p transform:p surface:p curve:p point:p roll_data:p alive:l
102 =KEY string:c*
103 =BEZIER_CURVE vertex_dimension:n segment_count:n order:n check:c segment:p*
104 =BEZIER_SURF vertex_dimension:n col_count:n row_count:n u_order:n v_order:n check:c patch:p*
105 =SUPER_PATCH split:f split_dir:c first:p last:p u_length:f v_length:f
106 =EVENT_FILTER face:l edge:l vertex:l loop:l shell:l region:l instance:l body:l assembly:l point:l curve:l surface:l transform:l feature:l att_def:l
107 =BULLETIN_BOARD create:p delete:p change:p transform:p split:p merge:p copy:p transfer:p change_attribute:p event:p entities:p n_entities:p entity_nt:p entity_usfld:p
110 =SET_ELEMENT_TAG next:p forward:p backward:p class:d set:p node:p
111 =FACE_SET tag:p next:p class:d he_set:p surfaces:p
112 =HALFEDGE_SET tag:p next:p previous:p class:d fa_set:p co_he_set:p
120 =PE_SURF node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c type:c data:p tf:p internal_geom:p*
121 =INT_PE_DATA geom_type:d real_array:p int_array:p
122 =EXT_PE_DATA key:p real_array:p int_array:p !data:f*
124 =B_SURFACE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c nurbs:p data:p
125 =SURFACE_DATA original_uint:i original_vint:i extended_uint:i extended_vint:i self_int:u original_u_start:c original_u_end:c original_v_start:c original_v_end:c extended_u_start:c extended_u_end:c extended_v_start:c extended_v_end:c analytic_form_type:c swept_form_type:c spun_form_type:c blend_form_type:c analytic_form:p swept_form:p spun_form:p blend_form:p
126 =NURBS_SURF u_periodic:l v_periodic:l u_degree:n v_degree:n n_u_vertices:n n_v_vertices:n u_knot_type:u v_knot_type:u n_u_knots:n n_v_knots:n rational:l u_closed:l v_closed:l surface_form:u vertex_dim:n bspline_vertices:p u_knot_mult:p v_knot_mult:p u_knots:p v_knots:p
127 =KNOT_MULT mult:n*
128 =KNOT_SET knots:f*
130 =PE_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c type:c data:p tf:p internal_geom:p*
132 =PCURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c bsp_parms:l surface:p bspline:p
133 =TRIMMED_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c basis_curve:p point_1:v point_2:v parm_1:f parm_2:f
134 =B_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c nurbs:p data:p
135 =CURVE_DATA self_int:u
136 =NURBS_CURVE degree:n n_vertices:n vertex_dim:n n_knots:n knot_type:u periodic:l closed:l rational:l curve_form:u bspline_vertices:p knot_mult:p knots:p
137 =SP_CURVE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c surface:p b_curve:p
141 =GEOMETRIC_OWNER owner:p next:p previous:p shared_geometry:p
150 =PLANE_FORM pvec:v normal:v
151 =CYLINDER_FORM pvec:v axis:v radius:f sense:c
152 =CONE_FORM pvec:v axis:v radius:f sin_half_angle:f cos_half_angle:f sense:c
153 =SPHERE_FORM centre:v radius:f sense:c
154 =TORUS_FORM centre:v axis:v major_radius:f minor_radius:f sense:c
155 =SWEPT_FORM sweep:v subtype:c
156 =SWEPT_UV_FORM sweep_u:v sweep_v:v subtype_u:c subtype_v:c
157 =SPUN_FORM base:v axis:v subtype:c
158 =VAR_RADIUS_PIPE_FORM max_radius:f min_radius:f max_radius_bdry:c min_radius_bdry:c
171 =ROLL_DATA current_partition:p bulletin_board:p linear_prec:f angular_prec:f receive_user_fld:l local_check_on:l data_check_on:l self_int_check_on:l generated_surfs_on:l general_topology_on:l bulletin_board_on:d binary_text:d snapshot_binary_text:d continuity_check:d
172 =SESSION_DATA attrib_def:p parameter_check_on:l journal_on:l roll_forward:l journal_open:d rollback_size:d tag_limit:d
@8002
100 +8,perspective_vector:v
101 -8
@8008
168 =CHAIN_HEAD dummy:c
169 =PMARK_ARRAY_INTERNAL pmarks:p*
170 =PMARK_ARRAY length:d size:d array:p
@8101
137 +9,original:p +10,tolerance_to_original:f
@9001
106 !
107 !
168 !
169 !
170 !
171 !
172 !
@9003
73 -2 +2,entries:t*
88 -0 +0,values:t*
@9008
42 !
47 !
64 !
70 +11,notransmit:l
71 !
72 !
73 !
101 -3 +8,attrib_def:p +9,highest_id:d +10,current_id:d
105 !
@10004
12 +15,nom_geom_state:u
@11003
17 +0,attributes_features:p
35 -7 +7,seg:d
40 -2 +2,chart_count:d
43 -2 +2,vertex_count:d
44 -1 +1,knot_count:d
61 -8 -7 +7,col:d +8,row:d
66 -4 -3 +3,col_count:d +4,row_count:d
103 -1 +1,segment_count:d
104 -2 -1 +1,col_count:d +2,row_count:d
126 -9 -8 -5 -4 +4,n_u_vertices:d +5,n_v_vertices:d +8,n_u_knots:d +9,n_v_knots:d
136 -3 -1 +1,n_vertices:d +3,n_knots:d
@11004
80 -4 +4,legal_owners:l14
@12006
135 +1,analytic_form:p
163 =HELIX_SU_FORM axis_pt:v axis_dir:v hand:c turns:i pitch:f gap:f tol:f
184 =HELIX_CU_FORM axis_pt:v axis_dir:v point:v hand:c turns:i pitch:f tol:f
@12102
98 =UNICODE_VALUES values:w*
@12103
80 +4,field_names:p
99 =FIELD_NAMES names:p*
@14000
70 -11 -10 -9 -7 -4 +1,list_type:u +2,notransmit:l +8,finger_index:d +9,finger_block:p
@15102
119 =POLYLINE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c
@16003
101 +9,attdef_list:p
@17104
12 +23,boundary_pline:p
119 +7,data:p +8,attr:p
185 =POLYLINE_DATA n_pvecs:d closed:l base_parm:f pvec:p
@17106
12 -23
@19002
12 +23,index_map_offset:d +24,index_map:p +25,node_id_index_map:p +26,schema_embedding_map:p
@19007
74 +1,index_map_offset:d
176 =PART_XMT_BLOCK n_entries:d index_map_offset:d index_map:p schema_embedding_map:p entries:p*
@19008
101 +12,index_map_offset:d +13,index_map:p +14,schema_embedding_map:p
@20000
177 =BYTE_VALUES values:u*
@25000
12 +27,child:p +28,lowest_node_id:d
19 +7,owner:p
@26102
189 =PSM_MESH precision:u position_pool:p normal_pool:p position_indices:p normal_type:u normal_indices:p adjacency:p
190 =INTEGER_TOOTH values:d*
191 =INTEGER_COMB encoding:u n_integers:d n_max_integers:d n_bits_per_integer:d shift:d teeth:p*
192 =VECTOR_TOOTH values:f*
193 =VECTOR_COMB encoding:u n_vectors:d n_max_vectors:d shift:d teeth:p*
@26104
189 +7,combs:p*
@26105
12 +23,boundary_mesh:p
101 +12,mesh:p
118 =MESH node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c frustrum:d key:p ukey:p file_format:d index_in_file:d transform:p attr:p pff_imesh:p psm_imesh:p
189 +1,owner:p
@28002
41 +1,term_use:c
189 -7
@28101
10 +7,mesh:p +8,polyline:p
12 -23 +6,mesh:p +7,polyline:p +22,boundary_mesh:p +23,boundary_polyline:p
101 -12 +7,mesh:p +8,polyline:p
118 @OBSOLETE_MESH
119 @OBSOLETE_POLYLINE
200 =POLYLINE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c data:p
201 =MESH node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c mesh_box:b transform:p rcv_key:p rcv_index:d psm_imesh:p pff_imesh:p
@30000
38 +11,intersection_data:p
204 =INTERSECTION_DATA uv_type:u values:f*
@30100
10 +19,mesh_offset_data:p
12 +33,mesh_offset_data:p
101 +17,mesh_offset_data:p
176 +4,mesh_offset_data:p
205 =OFFSET_VALUES values:d*
206 =MESH_OFFSET_DATA mesh_index_map:p schema_data:p schema_data_offset_high:d schema_data_offset_low:d
207 =SCHEMA_CHAR_VALUES values:c*
208 =NEW_NODE_MAP next:p exemplar_offset_high:d exemplar_offset_low:d node_type:n vla_field_xmt_code:l name:p description:p field_maps:p*
209 =MOD_NODE_MAP next:p exemplar_offset_high:d exemplar_offset_low:d node_type:n vla_field_xmt_code:l field_maps:p*
210 =NEW_FIELD_MAP name:p ptr_class:n n_elts:d type:p
211 =SCHEMA_DATA node_map:p
212 =OLD_NODE_MAP next:p exemplar_offset_high:d exemplar_offset_low:d node_type:n
213 =OLD_FIELD_MAP base_index:u
@31100
142 =MESH_INTERSECTION node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c surface:p2 chart:p start_type:c end_type:c
143 =MESH_CHART base_parameter:f base_scale:f chart_count:d chordal_error:f angular_error:f pvecs:p ts:p us:p vs:p forward_normals:p backward_tangent_sines:p forward_tangent_sines:p span:p
144 =MESH_CHART_SPAN span_count:d starts:p ends:p types:p
@33101
10 +4,lattice:p
12 +3,lattice:p
101 +9,lattice:p
220 =REAL_TOOTH values:f*
221 =REAL_COMB encoding:u length:d max_length:d shift:d teeth:p*
222 =LATTICE node_id:d attributes_features:p owner:p next:p previous:p geometric_owner:p sense:c data:p
223 =LATTICE_DATA_IRREGULAR connectivity:p positions:p ball_type:u ball_radius:f ball_radii:p ball_rod_radii:p rod_term_type:u rod_term_radius:f rod_start_radii:p rod_end_radii:p rod_mid_type:u rod_mid_radius:f rod_mid_radii:p
224 =GRAPH_COMPACT adjacency_indices:p adjacencies:p
@33103
100 +9,precision:p
229 =TRANSFORM_PRECISION rotation_matrix:f9 translation_vector:v
@34000
12 +20,boundary_lattice:p
19 +6,frame:p
80 -5 +5,legal_owners:l16
@36000
80 -5 +5,legal_owners:l17
''';
