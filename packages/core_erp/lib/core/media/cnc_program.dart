/// A CNC program as a shop reads it (owner, 2026-12-12: "there will be a
/// code that CNC machines follow").
///
/// The code is G-code: a text file, one instruction ("block") per line, that
/// tells the machine where to move, how fast, and with which tool. This reads
/// only what a person checks before sending a job to a machine — which tools
/// it calls, how fast it spins and feeds, how far it travels, and whether the
/// program ends properly. It never runs or simulates the program, and what it
/// cannot read it leaves out rather than guess.
library;

import 'dart:convert';
import 'dart:typed_data';

/// The units a program says its numbers are in.
enum CncUnits {
  millimetres('mm'),
  inches('in'),
  unstated('');

  const CncUnits(this.symbol);
  final String symbol;
}

/// How far the program moves along one axis, lowest to highest, in the
/// program's own units.
class CncAxisTravel {
  const CncAxisTravel(this.low, this.high);
  final double low;
  final double high;
  double get span => high - low;
}

class CncProgram {
  const CncProgram({
    required this.fileName,
    required this.lines,
    required this.blockCount,
    required this.programName,
    required this.units,
    required this.tools,
    required this.maxSpindleRpm,
    required this.maxFeed,
    required this.travel,
    required this.endsProperly,
    required this.isText,
  });

  final String fileName;

  /// The file, line by line, as written.
  final List<String> lines;

  /// Lines that instruct the machine (not blank, not only a comment).
  final int blockCount;

  /// "O1001", with its comment when it has one; empty when not named.
  final String programName;
  final CncUnits units;

  /// Tool numbers in the order the program first calls them.
  final List<int> tools;
  final double? maxSpindleRpm;

  /// The fastest feed asked for, in the program's units per minute.
  final double? maxFeed;

  /// Travel per axis letter (X, Y, Z), where the program positions in
  /// absolute coordinates. Empty when it never does.
  final Map<String, CncAxisTravel> travel;

  /// The program has its end instruction (M30 or M02). One without it runs
  /// off the end of the file on the machine.
  final bool endsProperly;

  /// False for a file that is not text at all (a picture, a CAD file picked
  /// by mistake): nothing was read from it.
  final bool isText;

  /// The file endings a program is usually saved with.
  static const List<String> extensions = <String>[
    'nc',
    'tap',
    'gcode',
    'gc',
    'ngc',
    'cnc',
    'mpf',
    'eia',
    'min',
    'txt',
  ];

  static CncProgram parse(Uint8List bytes, {required String fileName}) {
    // A text file has no NUL bytes; a binary one picked by mistake does.
    final sample = bytes.length > 4096 ? bytes.sublist(0, 4096) : bytes;
    if (sample.contains(0)) {
      return CncProgram(
        fileName: fileName,
        lines: const <String>[],
        blockCount: 0,
        programName: '',
        units: CncUnits.unstated,
        tools: const <int>[],
        maxSpindleRpm: null,
        maxFeed: null,
        travel: const <String, CncAxisTravel>{},
        endsProperly: false,
        isText: false,
      );
    }
    final text = utf8.decode(bytes, allowMalformed: true);
    return parseText(text, fileName: fileName);
  }

  static CncProgram parseText(String text, {required String fileName}) {
    final lines = const LineSplitter().convert(text);
    var blocks = 0;
    var name = '';
    var units = CncUnits.unstated;
    final tools = <int>[];
    double? spindle;
    double? feed;
    var absolute = true;
    var ends = false;
    final low = <String, double>{};
    final high = <String, double>{};

    final word = RegExp(r'([A-Za-z])\s*([+-]?(?:\d+\.?\d*|\.\d+))');
    final comment = RegExp(r'\(([^)]*)\)');

    for (final raw in lines) {
      final firstComment = comment.firstMatch(raw)?.group(1)?.trim() ?? '';
      // Comments are in brackets, or after a semicolon; a leading "/" marks
      // a block the operator may skip, and it is still an instruction.
      var code = raw.replaceAll(comment, ' ');
      final semi = code.indexOf(';');
      if (semi >= 0) code = code.substring(0, semi);
      code = code.trim();
      if (code.startsWith('/')) code = code.substring(1).trim();
      if (code.isEmpty || code == '%') continue;
      blocks += 1;

      for (final match in word.allMatches(code)) {
        final letter = match.group(1)!.toUpperCase();
        final value = double.tryParse(match.group(2)!);
        if (value == null) continue;
        switch (letter) {
          case 'O':
            if (name.isEmpty) {
              final number = 'O${match.group(2)!}';
              name = firstComment.isEmpty ? number : '$number $firstComment';
            }
          case 'G':
            if (value == 20) units = CncUnits.inches;
            if (value == 21) units = CncUnits.millimetres;
            if (value == 90) absolute = true;
            if (value == 91) absolute = false;
          case 'M':
            if (value == 30 || value == 2) ends = true;
          case 'T':
            final tool = value.round();
            if (tool > 0 && !tools.contains(tool)) tools.add(tool);
          case 'S':
            if (value > (spindle ?? 0)) spindle = value;
          case 'F':
            if (value > (feed ?? 0)) feed = value;
          case 'X' || 'Y' || 'Z':
            // In incremental mode the number is a step, not a place.
            if (!absolute) break;
            final lo = low[letter];
            final hi = high[letter];
            if (lo == null || value < lo) low[letter] = value;
            if (hi == null || value > hi) high[letter] = value;
        }
      }
    }

    return CncProgram(
      fileName: fileName,
      lines: lines,
      blockCount: blocks,
      programName: name,
      units: units,
      tools: tools,
      maxSpindleRpm: spindle,
      maxFeed: feed,
      travel: <String, CncAxisTravel>{
        for (final axis in const ['X', 'Y', 'Z'])
          if (low[axis] != null) axis: CncAxisTravel(low[axis]!, high[axis]!),
      },
      endsProperly: ends,
      isText: true,
    );
  }

  /// A number as a program writes it: no trailing zeros, at most three
  /// decimal places.
  static String number(double value) {
    final fixed = value.toStringAsFixed(3);
    final trimmed = fixed.contains('.')
        ? fixed.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '')
        : fixed;
    return trimmed == '-0' ? '0' : trimmed;
  }
}
