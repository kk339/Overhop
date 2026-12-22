/// Pure-Dart ISO/IEC 18004 Byte-mode QR Code encoder (Versions 1–10, ECC Level
/// M) and crisp high-contrast [QrCodeView] widget.
///
/// Zero external packages: uses only `dart:convert`, `dart:typed_data`, and
/// `package:flutter/material.dart`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Immutable QR symbol matrix produced by [encodeQrMatrix].
class QrMatrix {
  /// Creates a QR matrix for [version] (`1..10`) and row-major [modules].
  const QrMatrix({
    required this.version,
    required this.size,
    required List<bool> modules,
  }) : _modules = modules;

  /// ISO/IEC 18004 symbol version (`1..10`).
  final int version;

  /// Width and height of the symbol in modules (`21 + 4 * (version - 1)`).
  final int size;

  final List<bool> _modules;

  /// Returns `true` if the module at ([row], [col]) is dark.
  bool isDark(int row, int col) {
    if (row < 0 || row >= size || col < 0 || col >= size) {
      throw RangeError('($row, $col) out of bounds for ${size}x$size QR matrix');
    }
    return _modules[row * size + col];
  }
}

/// Version metadata for ISO/IEC 18004 Error Correction Level M (Versions 1–10).
class _QrVersionSpec {
  const _QrVersionSpec({
    required this.version,
    required this.dataCodewords,
    required this.ecPerBlock,
    required this.g1Blocks,
    required this.g1Data,
    required this.g2Blocks,
    required this.g2Data,
    required this.maxByteCapacity,
    required this.alignmentCenters,
  });

  final int version;
  final int dataCodewords;
  final int ecPerBlock;
  final int g1Blocks;
  final int g1Data;
  final int g2Blocks;
  final int g2Data;
  final int maxByteCapacity;
  final List<int> alignmentCenters;

  int get size => 21 + 4 * (version - 1);
  int get countIndicatorBits => version <= 9 ? 8 : 16;
}

/// Exact ISO/IEC 18004 Table 9 & Annex E parameters for Versions 1–10, Level M.
const List<_QrVersionSpec> _kVersionsM = <_QrVersionSpec>[
  _QrVersionSpec(
    version: 1,
    dataCodewords: 16,
    ecPerBlock: 10,
    g1Blocks: 1,
    g1Data: 16,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 14,
    alignmentCenters: <int>[],
  ),
  _QrVersionSpec(
    version: 2,
    dataCodewords: 28,
    ecPerBlock: 16,
    g1Blocks: 1,
    g1Data: 28,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 26,
    alignmentCenters: <int>[6, 18],
  ),
  _QrVersionSpec(
    version: 3,
    dataCodewords: 44,
    ecPerBlock: 26,
    g1Blocks: 1,
    g1Data: 44,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 42,
    alignmentCenters: <int>[6, 22],
  ),
  _QrVersionSpec(
    version: 4,
    dataCodewords: 64,
    ecPerBlock: 18,
    g1Blocks: 2,
    g1Data: 32,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 62,
    alignmentCenters: <int>[6, 26],
  ),
  _QrVersionSpec(
    version: 5,
    dataCodewords: 86,
    ecPerBlock: 24,
    g1Blocks: 2,
    g1Data: 43,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 84,
    alignmentCenters: <int>[6, 30],
  ),
  _QrVersionSpec(
    version: 6,
    dataCodewords: 108,
    ecPerBlock: 16,
    g1Blocks: 4,
    g1Data: 27,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 106,
    alignmentCenters: <int>[6, 34],
  ),
  _QrVersionSpec(
    version: 7,
    dataCodewords: 124,
    ecPerBlock: 18,
    g1Blocks: 4,
    g1Data: 31,
    g2Blocks: 0,
    g2Data: 0,
    maxByteCapacity: 122,
    alignmentCenters: <int>[6, 22, 38],
  ),
  _QrVersionSpec(
    version: 8,
    dataCodewords: 154,
    ecPerBlock: 22,
    g1Blocks: 2,
    g1Data: 38,
    g2Blocks: 2,
    g2Data: 39,
    maxByteCapacity: 152,
    alignmentCenters: <int>[6, 24, 42],
  ),
  _QrVersionSpec(
    version: 9,
    dataCodewords: 182,
    ecPerBlock: 22,
    g1Blocks: 3,
    g1Data: 36,
    g2Blocks: 2,
    g2Data: 37,
    maxByteCapacity: 180,
    alignmentCenters: <int>[6, 26, 46],
  ),
  _QrVersionSpec(
    version: 10,
    dataCodewords: 216,
    ecPerBlock: 26,
    g1Blocks: 4,
    g1Data: 43,
    g2Blocks: 1,
    g2Data: 44,
    maxByteCapacity: 213,
    alignmentCenters: <int>[6, 28, 50],
  ),
];

/// Encodes UTF-8 [data] into an ISO/IEC 18004 Byte-mode QR matrix at ECC Level
/// M (Versions 1–10, up to 213 UTF-8 bytes).
QrMatrix encodeQrMatrix(String data) {
  final Uint8List payload = Uint8List.fromList(utf8.encode(data));
  _QrVersionSpec? spec;
  for (final _QrVersionSpec candidate in _kVersionsM) {
    if (payload.length <= candidate.maxByteCapacity) {
      spec = candidate;
      break;
    }
  }
  if (spec == null) {
    throw ArgumentError.value(
      payload.length,
      'data',
      'QR payload (${payload.length} bytes) exceeds Version 10-M limit (213 bytes)',
    );
  }

  final Uint8List dataCodewords = _buildDataCodewords(payload, spec);
  final Uint8List interleaved = _addEcAndInterleave(dataCodewords, spec);

  final int size = spec.size;
  final List<bool> isFunction = List<bool>.filled(size * size, false);
  final List<bool> baseModules = List<bool>.filled(size * size, false);

  _drawFunctionPatterns(spec, baseModules, isFunction);
  _placeDataBits(size, interleaved, baseModules, isFunction);

  int bestMask = 0;
  int bestPenalty = 0x7fffffff;
  List<bool>? bestModules;

  for (int mask = 0; mask < 8; mask++) {
    final List<bool> candidate = List<bool>.of(baseModules);
    _applyMask(size, mask, candidate, isFunction);
    _drawFormatBits(size, mask, candidate);
    final int penalty = _evaluatePenalty(size, candidate);
    if (penalty < bestPenalty) {
      bestPenalty = penalty;
      bestMask = mask;
      bestModules = candidate;
    }
  }

  // `bestModules` is guaranteed non-null (8 masks evaluated); ensure format bits
  // for `bestMask` are already drawn on `bestModules`.
  assert(bestMask >= 0 && bestMask < 8);
  return QrMatrix(
    version: spec.version,
    size: size,
    modules: List<bool>.unmodifiable(bestModules!),
  );
}

Uint8List _buildDataCodewords(Uint8List payload, _QrVersionSpec spec) {
  final List<int> bits = <int>[];

  void appendBits(int value, int bitCount) {
    for (int i = bitCount - 1; i >= 0; i--) {
      bits.add((value >> i) & 1);
    }
  }

  // Byte mode indicator = 0100.
  appendBits(0x4, 4);
  // Character count indicator (8 bits for V1-V9, 16 bits for V10).
  appendBits(payload.length, spec.countIndicatorBits);
  // Payload bytes.
  for (final int b in payload) {
    appendBits(b, 8);
  }

  final int capacityBits = spec.dataCodewords * 8;
  // Terminator (up to 4 zero bits).
  final int terminatorLen = (capacityBits - bits.length).clamp(0, 4);
  for (int i = 0; i < terminatorLen; i++) {
    bits.add(0);
  }
  // Pad to byte boundary.
  while ((bits.length & 7) != 0) {
    bits.add(0);
  }

  final Uint8List out = Uint8List(spec.dataCodewords);
  final int byteLen = bits.length >> 3;
  for (int i = 0; i < byteLen; i++) {
    int byte = 0;
    for (int b = 0; b < 8; b++) {
      byte = (byte << 1) | bits[i * 8 + b];
    }
    out[i] = byte;
  }

  // Pad remaining codewords with alternating 0xEC and 0x11.
  const List<int> padBytes = <int>[0xEC, 0x11];
  for (int i = byteLen, p = 0; i < spec.dataCodewords; i++, p ^= 1) {
    out[i] = padBytes[p];
  }
  return out;
}

/// Multiplies [x] and [y] in GF(2^8) modulo primitive polynomial `0x11D`.
int _gfMul(int x, int y) {
  int z = 0;
  for (int i = 7; i >= 0; i--) {
    z = (z << 1) ^ ((z >> 7) * 0x11D);
    z ^= ((y >> i) & 1) * x;
  }
  return z;
}

/// Builds the Reed-Solomon generator polynomial of degree [degree], omitting
/// the implicit leading `1` term.
Uint8List _rsGenerator(int degree) {
  final Uint8List coeffs = Uint8List(degree);
  coeffs[degree - 1] = 1;
  int root = 1;
  for (int i = 0; i < degree; i++) {
    for (int j = 0; j < degree; j++) {
      coeffs[j] = _gfMul(coeffs[j], root);
      if (j + 1 < degree) {
        coeffs[j] ^= coeffs[j + 1];
      }
    }
    root = _gfMul(root, 2);
  }
  return coeffs;
}

/// Computes the Reed-Solomon remainder of [data] divided by [generator].
Uint8List _rsRemainder(Uint8List data, Uint8List generator) {
  final int degree = generator.length;
  final Uint8List rem = Uint8List(degree);
  for (final int b in data) {
    final int factor = b ^ rem[0];
    for (int i = 0; i < degree - 1; i++) {
      rem[i] = rem[i + 1] ^ _gfMul(generator[i], factor);
    }
    rem[degree - 1] = _gfMul(generator[degree - 1], factor);
  }
  return rem;
}

Uint8List _addEcAndInterleave(Uint8List dataCodewords, _QrVersionSpec spec) {
  final Uint8List generator = _rsGenerator(spec.ecPerBlock);
  final List<Uint8List> dataBlocks = <Uint8List>[];
  final List<Uint8List> ecBlocks = <Uint8List>[];

  int offset = 0;
  for (int i = 0; i < spec.g1Blocks; i++) {
    final Uint8List block = dataCodewords.sublist(offset, offset + spec.g1Data);
    offset += spec.g1Data;
    dataBlocks.add(block);
    ecBlocks.add(_rsRemainder(block, generator));
  }
  for (int i = 0; i < spec.g2Blocks; i++) {
    final Uint8List block = dataCodewords.sublist(offset, offset + spec.g2Data);
    offset += spec.g2Data;
    dataBlocks.add(block);
    ecBlocks.add(_rsRemainder(block, generator));
  }

  final int totalBlocks = dataBlocks.length;
  final int maxDataLen = spec.g2Blocks > 0 ? spec.g2Data : spec.g1Data;
  final int totalCodewords = spec.dataCodewords + totalBlocks * spec.ecPerBlock;
  final Uint8List out = Uint8List(totalCodewords);

  int write = 0;
  for (int i = 0; i < maxDataLen; i++) {
    for (int b = 0; b < totalBlocks; b++) {
      if (i < dataBlocks[b].length) {
        out[write++] = dataBlocks[b][i];
      }
    }
  }
  for (int i = 0; i < spec.ecPerBlock; i++) {
    for (int b = 0; b < totalBlocks; b++) {
      out[write++] = ecBlocks[b][i];
    }
  }
  return out;
}

void _drawFunctionPatterns(
  _QrVersionSpec spec,
  List<bool> modules,
  List<bool> isFunction,
) {
  final int size = spec.size;

  void setFn(int row, int col, bool dark) {
    if (row < 0 || row >= size || col < 0 || col >= size) {
      return;
    }
    final int idx = row * size + col;
    modules[idx] = dark;
    isFunction[idx] = true;
  }

  // 1. Timing patterns (row 6 and col 6).
  for (int i = 0; i < size; i++) {
    setFn(6, i, (i & 1) == 0);
    setFn(i, 6, (i & 1) == 0);
  }

  // 2. Three 7x7 finder patterns + 1-module white separators.
  void drawFinder(int topRow, int leftCol) {
    for (int dr = -1; dr <= 7; dr++) {
      for (int dc = -1; dc <= 7; dc++) {
        final int r = topRow + dr;
        final int c = leftCol + dc;
        if (r < 0 || r >= size || c < 0 || c >= size) {
          continue;
        }
        final bool inBox = dr >= 0 && dr <= 6 && dc >= 0 && dc <= 6;
        final bool dark = inBox &&
            (dr == 0 ||
                dr == 6 ||
                dc == 0 ||
                dc == 6 ||
                (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4));
        setFn(r, c, dark);
      }
    }
  }

  drawFinder(0, 0);
  drawFinder(0, size - 7);
  drawFinder(size - 7, 0);

  // 3. Alignment patterns (V2–V10).
  final List<int> centers = spec.alignmentCenters;
  for (int i = 0; i < centers.length; i++) {
    for (int j = 0; j < centers.length; j++) {
      final int cr = centers[i];
      final int cc = centers[j];
      final bool overlapsTopLeft = cr <= 8 && cc <= 8;
      final bool overlapsTopRight = cr <= 8 && cc >= size - 9;
      final bool overlapsBottomLeft = cr >= size - 9 && cc <= 8;
      if (overlapsTopLeft || overlapsTopRight || overlapsBottomLeft) {
        continue;
      }
      for (int dr = -2; dr <= 2; dr++) {
        for (int dc = -2; dc <= 2; dc++) {
          final int dist = dr.abs() > dc.abs() ? dr.abs() : dc.abs();
          setFn(cr + dr, cc + dc, dist != 1);
        }
      }
    }
  }

  // 4. Reserve format information modules (actual bits written per mask).
  for (int i = 0; i <= 8; i++) {
    if (i != 6) {
      setFn(8, i, false);
      setFn(i, 8, false);
    }
  }
  for (int i = size - 8; i < size; i++) {
    setFn(8, i, false);
  }
  for (int i = size - 7; i < size; i++) {
    setFn(i, 8, false);
  }

  // 5. Fixed dark module at (4*V + 9, 8) == (size - 8, 8).
  setFn(4 * spec.version + 9, 8, true);

  // 6. Version information blocks (V7–V10, BCH(18, 6)).
  if (spec.version >= 7) {
    final int bits = _computeVersionBits(spec.version);
    for (int i = 0; i < 18; i++) {
      final bool dark = ((bits >> i) & 1) != 0;
      final int a = i ~/ 3;
      final int b = size - 11 + (i % 3);
      setFn(a, b, dark);
      setFn(b, a, dark);
    }
  }
}

int _computeVersionBits(int version) {
  int rem = version << 12;
  for (int i = 17; i >= 12; i--) {
    if (((rem >> i) & 1) != 0) {
      rem ^= 0x1F25 << (i - 12);
    }
  }
  return (version << 12) | rem;
}

int _computeFormatBitsLevelM(int mask) {
  // Error Correction Level M format indicator = 00.
  final int data = mask & 0x7;
  int rem = data << 10;
  for (int i = 14; i >= 10; i--) {
    if (((rem >> i) & 1) != 0) {
      rem ^= 0x537 << (i - 10);
    }
  }
  return ((data << 10) | rem) ^ 0x5412;
}

void _drawFormatBits(int size, int mask, List<bool> modules) {
  final int bits = _computeFormatBitsLevelM(mask);

  bool bitAt(int index) => ((bits >> index) & 1) != 0;

  // Copy 1 (around top-left finder): MSB (bit 14) at (8, 0) to LSB (bit 0) at (0, 8).
  const List<int> row8Cols = <int>[0, 1, 2, 3, 4, 5, 7, 8];
  for (int i = 0; i < 8; i++) {
    modules[8 * size + row8Cols[i]] = bitAt(14 - i);
  }
  const List<int> col8Rows = <int>[7, 5, 4, 3, 2, 1, 0];
  for (int i = 0; i < 7; i++) {
    modules[col8Rows[i] * size + 8] = bitAt(6 - i);
  }

  // Copy 2 (bottom-left col 8 & top-right row 8).
  for (int i = 0; i < 7; i++) {
    modules[(size - 1 - i) * size + 8] = bitAt(14 - i);
  }
  for (int i = 0; i < 8; i++) {
    modules[8 * size + (size - 8 + i)] = bitAt(7 - i);
  }
}

void _placeDataBits(
  int size,
  Uint8List codewords,
  List<bool> modules,
  List<bool> isFunction,
) {
  final int totalBits = codewords.length * 8;
  int bitIndex = 0;
  bool upward = true;

  for (int right = size - 1; right >= 1; right -= 2) {
    if (right == 6) {
      right = 5;
    }
    for (int step = 0; step < size; step++) {
      final int row = upward ? (size - 1 - step) : step;
      for (int dx = 0; dx < 2; dx++) {
        final int col = right - dx;
        final int idx = row * size + col;
        if (isFunction[idx]) {
          continue;
        }
        bool dark = false;
        if (bitIndex < totalBits) {
          dark = ((codewords[bitIndex >> 3] >> (7 - (bitIndex & 7))) & 1) != 0;
          bitIndex++;
        }
        modules[idx] = dark;
      }
    }
    upward = !upward;
  }
}

void _applyMask(
  int size,
  int mask,
  List<bool> modules,
  List<bool> isFunction,
) {
  for (int r = 0; r < size; r++) {
    for (int c = 0; c < size; c++) {
      final int idx = r * size + c;
      if (isFunction[idx]) {
        continue;
      }
      final bool invert = switch (mask) {
        0 => ((r + c) & 1) == 0,
        1 => (r & 1) == 0,
        2 => c % 3 == 0,
        3 => (r + c) % 3 == 0,
        4 => (((r ~/ 2) + (c ~/ 3)) & 1) == 0,
        5 => ((r * c) % 2) + ((r * c) % 3) == 0,
        6 => ((((r * c) % 2) + ((r * c) % 3)) & 1) == 0,
        7 => ((((r + c) % 2) + ((r * c) % 3)) & 1) == 0,
        _ => false,
      };
      if (invert) {
        modules[idx] = !modules[idx];
      }
    }
  }
}

int _evaluatePenalty(int size, List<bool> modules) {
  int penalty = 0;

  // N1: Adjacent modules in row/column in same color (>= 5).
  for (int r = 0; r < size; r++) {
    bool runColor = modules[r * size];
    int runLen = 1;
    for (int c = 1; c < size; c++) {
      final bool color = modules[r * size + c];
      if (color == runColor) {
        runLen++;
      } else {
        if (runLen >= 5) {
          penalty += 3 + (runLen - 5);
        }
        runColor = color;
        runLen = 1;
      }
    }
    if (runLen >= 5) {
      penalty += 3 + (runLen - 5);
    }
  }
  for (int c = 0; c < size; c++) {
    bool runColor = modules[c];
    int runLen = 1;
    for (int r = 1; r < size; r++) {
      final bool color = modules[r * size + c];
      if (color == runColor) {
        runLen++;
      } else {
        if (runLen >= 5) {
          penalty += 3 + (runLen - 5);
        }
        runColor = color;
        runLen = 1;
      }
    }
    if (runLen >= 5) {
      penalty += 3 + (runLen - 5);
    }
  }

  // N2: 2x2 blocks of same color.
  for (int r = 0; r < size - 1; r++) {
    for (int c = 0; c < size - 1; c++) {
      final bool color = modules[r * size + c];
      if (color == modules[r * size + c + 1] &&
          color == modules[(r + 1) * size + c] &&
          color == modules[(r + 1) * size + c + 1]) {
        penalty += 3;
      }
    }
  }

  // N3: 1:1:3:1:1 finder-like patterns preceded or followed by 4 light modules.
  const List<bool> patA = <bool>[
    true, false, true, true, true, false, true, false, false, false, false,
  ];
  const List<bool> patB = <bool>[
    false, false, false, false, true, false, true, true, true, false, true,
  ];
  for (int r = 0; r < size; r++) {
    for (int c = 0; c <= size - 11; c++) {
      bool matchA = true;
      bool matchB = true;
      for (int k = 0; k < 11; k++) {
        final bool v = modules[r * size + c + k];
        if (v != patA[k]) {
          matchA = false;
        }
        if (v != patB[k]) {
          matchB = false;
        }
        if (!matchA && !matchB) {
          break;
        }
      }
      if (matchA || matchB) {
        penalty += 40;
      }
    }
  }
  for (int c = 0; c < size; c++) {
    for (int r = 0; r <= size - 11; r++) {
      bool matchA = true;
      bool matchB = true;
      for (int k = 0; k < 11; k++) {
        final bool v = modules[(r + k) * size + c];
        if (v != patA[k]) {
          matchA = false;
        }
        if (v != patB[k]) {
          matchB = false;
        }
        if (!matchA && !matchB) {
          break;
        }
      }
      if (matchA || matchB) {
        penalty += 40;
      }
    }
  }

  // N4: Proportion of dark modules.
  int darkCount = 0;
  for (final bool m in modules) {
    if (m) {
      darkCount++;
    }
  }
  final int total = size * size;
  final double percent = (darkCount * 100.0) / total;
  final int steps = ((percent - 50.0).abs() / 5.0).floor();
  penalty += steps * 10;

  return penalty;
}

/// High-contrast QR code card with a guaranteed 4-module white quiet zone.
///
/// Always renders dark modules (`#111827`) on pure white (`#FFFFFF`) even when
/// the enclosing app theme is dark, ensuring reliable camera scanning.
class QrCodeView extends StatelessWidget {
  /// Creates a QR code view for [data].
  const QrCodeView({
    super.key,
    required this.data,
    this.size = 160,
    this.quietZoneModules = 4,
    this.borderRadius = 12,
  }) : assert(quietZoneModules >= 4, 'ISO 18004 requires >= 4 quiet-zone modules');

  /// UTF-8 string encoded into the QR symbol.
  final String data;

  /// Outer square side length in logical pixels.
  final double size;

  /// Quiet zone width in modules around all four edges (minimum 4 per ISO 18004).
  final int quietZoneModules;

  /// Corner radius of the white card container.
  final double borderRadius;

  static const Color _kBackgroundColor = Color(0xFFFFFFFF);
  static const Color _kModuleColor = Color(0xFF111827);
  static const Color _kBorderColor = Color(0xFFE5E7EB);

  @override
  Widget build(BuildContext context) {
    final QrMatrix matrix = encodeQrMatrix(data);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: _kBackgroundColor,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: _kBorderColor, width: 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: CustomPaint(
        size: Size.square(size),
        painter: _QrCodePainter(
          matrix: matrix,
          quietZoneModules: quietZoneModules,
          moduleColor: _kModuleColor,
          backgroundColor: _kBackgroundColor,
        ),
      ),
    );
  }
}

class _QrCodePainter extends CustomPainter {
  const _QrCodePainter({
    required this.matrix,
    required this.quietZoneModules,
    required this.moduleColor,
    required this.backgroundColor,
  });

  final QrMatrix matrix;
  final int quietZoneModules;
  final Color moduleColor;
  final Color backgroundColor;

  @override
  void paint(Canvas canvas, Size size) {
    final double side = size.shortestSide;
    final Paint bgPaint = Paint()..color = backgroundColor;
    canvas.drawRect(Offset.zero & size, bgPaint);

    final int totalModules = matrix.size + quietZoneModules * 2;
    final double modulePx = side / totalModules;
    final double offsetX = (size.width - side) / 2;
    final double offsetY = (size.height - side) / 2;

    final Paint darkPaint = Paint()
      ..color = moduleColor
      ..isAntiAlias = false;

    for (int r = 0; r < matrix.size; r++) {
      final double top =
          (offsetY + (r + quietZoneModules) * modulePx).roundToDouble();
      final double bottom =
          (offsetY + (r + quietZoneModules + 1) * modulePx).roundToDouble();
      for (int c = 0; c < matrix.size; c++) {
        if (!matrix.isDark(r, c)) {
          continue;
        }
        final double left =
            (offsetX + (c + quietZoneModules) * modulePx).roundToDouble();
        final double right =
            (offsetX + (c + quietZoneModules + 1) * modulePx).roundToDouble();
        canvas.drawRect(
          Rect.fromLTRB(left, top, right, bottom),
          darkPaint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _QrCodePainter oldDelegate) =>
      oldDelegate.matrix != matrix ||
      oldDelegate.quietZoneModules != quietZoneModules ||
      oldDelegate.moduleColor != moduleColor ||
      oldDelegate.backgroundColor != backgroundColor;
}
