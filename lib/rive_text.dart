import 'dart:collection';
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:rive_native/math.dart';

import 'src/ffi/rive_text_ffi.dart'
    if (dart.library.js_interop) 'src/web/rive_text_web.dart';

export 'src/glyph_lookup.dart';

enum RawPathVerb { move, line, quad, cubic, close }

abstract class RawPathCommand {
  final RawPathVerb verb;
  RawPathCommand(this.verb);
  Vec2D point(int index);
}

abstract class RawPath with IterableMixin<RawPathCommand> {
  void dispose();

  void issueCommands(ui.Path path) {
    for (final command in this) {
      switch (command.verb) {
        case RawPathVerb.move:
          var p = command.point(0);
          path.moveTo(p.x, p.y);
          break;
        case RawPathVerb.line:
          var p = command.point(1);
          path.lineTo(p.x, p.y);
          break;
        case RawPathVerb.quad:
          var p1 = command.point(1);
          var p2 = command.point(2);
          path.quadraticBezierTo(p1.x, p1.y, p2.x, p2.y);

          break;
        case RawPathVerb.cubic:
          var p1 = command.point(1);
          var p2 = command.point(2);
          var p3 = command.point(3);
          path.cubicTo(p1.x, p1.y, p2.x, p2.y, p3.x, p3.y);
          break;
        case RawPathVerb.close:
          path.close();
          break;
      }
    }
  }
}

enum TextDirection { ltr, rtl }

/// The alignment of each line. Must stay index identical with TextAlign in
/// the C++ runtime's text_engine.hpp.
enum TextAlign {
  left,
  right,
  center,

  /// Stretches every line but a paragraph's last to the width by widening
  /// its whitespace (see [LineJustification]). The line breaker starts each
  /// line where its paragraph's direction starts.
  justify
}

/// Whether [codepoint] is whitespace a justified line widens. Must match
/// isWhiteSpace in the C++ runtime's text_engine.cpp.
bool isJustifiableWhiteSpace(int codepoint) =>
    codepoint <= 0x20 ||
    codepoint == 0x85 ||
    codepoint == 0x1680 ||
    (codepoint >= 0x2000 && codepoint <= 0x200B && codepoint != 0x2007) ||
    codepoint == 0x2028 ||
    codepoint == 0x2029 ||
    codepoint == 0x205F ||
    codepoint == 0x3000;

/// How a line places its glyphs: as the line breaker did ([none]), or
/// justified to a width, starting at 0 with each of its whitespace glyphs
/// widened by [gap]. Mirrors OrderedLine::justify in the C++ runtime.
class LineJustification {
  /// What each whitespace glyph gains.
  final double gap;
  final List<int> _codepoints;

  /// The text indices of the justified line's glyphs, [_firstText, _endText).
  /// Only whitespace among them widens: a text editor's line runs on past
  /// the trailing whitespace the line breaker left off, which justify didn't
  /// count.
  final int _firstText;
  final int _endText;

  const LineJustification._(
      this.gap, this._codepoints, this._firstText, this._endText);

  /// Leaves a line as the line breaker placed it.
  static const LineJustification none = LineJustification._(0, <int>[], 0, 0);

  /// Justifies [line] of [paragraph] to [width]. [codepoints] are the shaped
  /// text's, which glyph text indices index. [none] when the line has no
  /// whitespace or no room to grow.
  factory LineJustification.of(
    GlyphLine line,
    Paragraph paragraph,
    List<int> codepoints,
    double width,
  ) {
    var gaps = 0;
    var lineWidth = 0.0;
    var firstText = codepoints.length;
    var endText = 0;
    for (final glyph in line.glyphs(paragraph)) {
      lineWidth += glyph.run.advanceAt(glyph.index);
      final textIndex = glyph.run.textIndexAt(glyph.index);
      firstText = min(firstText, textIndex);
      endText = max(endText, textIndex + 1);
      if (textIndex < codepoints.length &&
          isJustifiableWhiteSpace(codepoints[textIndex])) {
        gaps++;
      }
    }
    if (gaps == 0 || width <= lineWidth) {
      return none;
    }
    return LineJustification._(
        (width - lineWidth) / gaps, codepoints, firstText, endText);
  }

  /// Every line of [lines] as [align] places it: for justify, all but each
  /// paragraph's last line justified to [width]; [none] otherwise.
  static List<List<LineJustification>> forLines(
    TextShapeResult shape,
    BreakLinesResult lines,
    TextAlign align,
    List<int> codepoints,
    double width,
  ) {
    final result = <List<LineJustification>>[];
    for (var p = 0; p < lines.length; p++) {
      final paragraphLines = lines[p];
      final paragraph = shape.paragraphs[p];
      result.add([
        for (var l = 0; l < paragraphLines.length; l++)
          align == TextAlign.justify && l != paragraphLines.length - 1
              ? LineJustification.of(
                  paragraphLines[l], paragraph, codepoints, width)
              : none,
      ]);
    }
    return result;
  }

  bool get isJustified => gap != 0;

  /// Where [line] starts: 0 once justified, where the line breaker put it
  /// otherwise.
  double startX(GlyphLine line) => gap == 0 ? line.startX : 0;

  /// [glyph]'s advance as the line places it.
  double advanceOf(LineRunGlyph glyph) {
    final advance = glyph.run.advanceAt(glyph.index);
    if (gap == 0) {
      return advance;
    }
    final textIndex = glyph.run.textIndexAt(glyph.index);
    return textIndex >= _firstText &&
            textIndex < _endText &&
            textIndex < _codepoints.length &&
            isJustifiableWhiteSpace(_codepoints[textIndex])
        ? advance + gap
        : advance;
  }
}

enum TextWrap { wrap, noWrap }

/// How a word that doesn't fit the line may be split. Mirrors the useful
/// half of CSS overflow-wrap + word-break, and must stay index identical
/// with TextWordBreak in the C++ runtime's text_engine.hpp.
enum TextWordBreak {
  /// overflow-wrap: break-word. The historical (and default) behavior.
  breakWord,

  /// overflow-wrap: normal. A word that doesn't fit overflows the box.
  normal,

  /// word-break: break-all. Cut at any cluster to pack every line.
  breakAll,
}

enum VerticalTextAlign { top, bottom, middle }

enum TextSizing {
  autoWidth,
  autoHeight,
  fixed,
}

enum TextOverflow {
  visible,
  hidden,
  clipped,
  ellipsis,
  fit,
  fitFontSize,
}

enum TextOrigin {
  top,
  baseline,
}

/// Top edge the vertical bounding box is trimmed to. [ink] is the highest
/// glyph outline on the first line.
enum TextTrimTop { none, cap, ex, ink }

/// Bottom edge the vertical bounding box is trimmed to. [ink] is the lowest
/// glyph outline on the last line.
enum TextTrimBottom { none, alphabetic, text, ink }

/// Vertical extent of a glyph's outline at a font size of 1, stored like
/// [Font.ascent] (up is -Y): [top] is its highest point and [bottom] its
/// lowest.
typedef GlyphInkExtents = ({double top, double bottom});

/// A font's underline and strikeout strokes at a font size of 1. Each
/// position is the distance from the baseline to the top of its stroke, y
/// down (so an underline's is positive), as the post and OS/2 tables define
/// them. Fonts without those tables get fallbacks, so both thicknesses are
/// always positive.
typedef TextDecorationMetrics = ({
  double underlinePosition,
  double underlineThickness,
  double strikeoutPosition,
  double strikeoutThickness,
});

/// [Text.verticalTrimValue] packs an independent top and bottom trim edge so
/// new edge types can be added later without introducing a new property. The
/// top edge occupies the low byte and the bottom edge the next byte; the
/// remaining bits (and the high 16) are reserved for future values.
const int textTrimTopShift = 0;
const int textTrimBottomShift = 8;
const int textTrimFieldMask = 0xFF;

TextTrimTop textTrimTop(int packed) {
  final index = (packed >> textTrimTopShift) & textTrimFieldMask;
  return index < TextTrimTop.values.length
      ? TextTrimTop.values[index]
      : TextTrimTop.none;
}

TextTrimBottom textTrimBottom(int packed) {
  final index = (packed >> textTrimBottomShift) & textTrimFieldMask;
  return index < TextTrimBottom.values.length
      ? TextTrimBottom.values[index]
      : TextTrimBottom.none;
}

int packTextVerticalTrim(TextTrimTop top, TextTrimBottom bottom) =>
    (top.index << textTrimTopShift) | (bottom.index << textTrimBottomShift);

void _reverseRuns(List<GlyphRun> runs, int start, int count) {
  int halfCount = count ~/ 2;
  int finalIndex = count - 1;

  for (int index = 0; index < halfCount; index++) {
    int tieIndex = finalIndex - index;

    GlyphRun tempRun = runs[start + index];
    runs[start + index] = runs[start + tieIndex];
    runs[start + tieIndex] = tempRun;
  }
}

List<GlyphRun> orderVisually(List<GlyphRun> glyphRuns) {
  final List<GlyphRun> orderedRuns = [];
  int maxLevel = 0;
  for (final run in glyphRuns) {
    if (run.level > maxLevel) {
      maxLevel = run.level;
    }
    orderedRuns.add(run);
  }

  for (int newLevel = maxLevel; newLevel > 0; newLevel--) {
    for (int start = orderedRuns.length - 1; start >= 0; start--) {
      if (orderedRuns[start].level >= newLevel) {
        int count = 1;
        for (; start > 0 && orderedRuns[start - 1].level >= newLevel; start--) {
          count++;
        }
        _reverseRuns(orderedRuns, start, count);
      }
    }
  }

  return orderedRuns;
}

abstract class Paragraph {
  Paragraph(List<GlyphRun> runs) : visualRuns = orderVisually(runs);

  int get level;
  TextDirection get direction =>
      level & 1 == 1 ? TextDirection.rtl : TextDirection.ltr;
  List<GlyphRun> get runs;
  List<GlyphRun> get logicalRuns => runs;

  final List<GlyphRun> visualRuns;
}

abstract class GlyphRun {
  Font get font;
  double get fontSize;
  double get lineHeight;
  double get letterSpacing;
  int get styleId;
  int get glyphCount;
  TextDirection get direction;
  int get level;

  /// The [TextLanguages] slot the run was shaped with, 0 for the system's.
  int get language;
  int glyphIdAt(int index);
  int textIndexAt(int index);
  double advanceAt(int index);
  Vec2D offsetAt(int index);
  double xAt(int index);
}

class LineRunGlyph {
  final GlyphRun run;
  final int index;

  LineRunGlyph(this.run, this.index);

  Mat2D pathTransform(double x, double y) {
    var v = run.offsetAt(index);
    var scale = run.fontSize;
    return Mat2D.fromScaleAndTranslation(scale, scale, x + v.x, y + v.y);
  }

  Mat2D renderTransform(double x, double y) =>
      Mat2D.fromScaleAndTranslation(run.fontSize, run.fontSize, x, y);

  @override
  bool operator ==(Object other) =>
      other is LineRunGlyph && other.run == run && other.index == index;

  @override
  int get hashCode => Object.hash(run, index);

  // Compute the horizontal center of the glyph.
  double get center => run.advanceAt(index) / 2;

  Vec2D get offset => run.offsetAt(index);
}

abstract class GlyphLine {
  int get startRun;
  int get startIndex;
  int get endRun;
  int get endIndex;
  double get startX;
  double get top;
  double get baseline;
  double get bottom;

  double width(Paragraph paragraph) {
    var glyphRuns = paragraph.runs;
    var startGRun = glyphRuns[startRun];
    var endGRun = glyphRuns[endRun];
    return endGRun.xAt(endIndex) - startGRun.xAt(startIndex);
  }

  /// [glyph]'s advance as this line places it. A line that a
  /// [LineJustification] stretched adds its gap to whitespace.
  double advanceOf(LineRunGlyph glyph) => glyph.run.advanceAt(glyph.index);

  /// Where this line starts when drawn with [glyphs], given the [alignment]
  /// it was broken with. Matches [startX] unless [glyphs] (like those from
  /// [glyphsWithEllipsis]) change the line's width. The line breaker aligned
  /// the full line, which overflows the box when it doesn't wrap, so shift by
  /// however much the width changed to keep right and center aligned lines
  /// inside the box.
  double alignedStartX(
    Paragraph paragraph,
    TextAlign alignment,
    Iterable<LineRunGlyph> glyphs,
  ) {
    double drawnWidth = 0;
    for (final glyph in glyphs) {
      drawnWidth += glyph.run.advanceAt(glyph.index);
    }
    final widthChange = width(paragraph) - drawnWidth;
    switch (alignment) {
      case TextAlign.right:
        return startX + widthChange;
      case TextAlign.center:
        return startX + widthChange / 2;
      case TextAlign.justify:
        // Never stretched: it sits where its paragraph starts.
        return paragraph.direction == TextDirection.rtl
            ? startX + widthChange
            : startX;
      case TextAlign.left:
        return startX;
    }
  }

  /// Returns an iterator that traverses the glyphs in a line in visual order
  /// taking into account both the paragraph's runs bidi order and the
  /// individual glyphs bidi order within a run.
  Iterable<LineRunGlyph> glyphs(Paragraph paragraph) sync* {
    var displayRuns = <GlyphRun>[];
    var glyphRuns = paragraph.runs;

    for (int i = startRun; i < endRun + 1; i++) {
      displayRuns.add(glyphRuns[i]);
    }

    var startRunRef = displayRuns.first;
    var endRunRef = displayRuns.last;

    var visualRuns = orderVisually(displayRuns);

    for (final run in visualRuns) {
      int startGIndex = startRunRef == run ? startIndex : 0;
      int endGIndex = endRunRef == run ? endIndex : run.glyphCount;

      int j, end, inc;
      if (run.direction == TextDirection.rtl) {
        j = endGIndex - 1;
        end = startGIndex - 1;
        inc = -1;
      } else {
        j = startGIndex;
        end = endGIndex;
        inc = 1;
      }

      while (j != end) {
        yield LineRunGlyph(run, j);
        j += inc;
      }
    }
  }

  Iterable<LineRunGlyph> glyphsWithEllipsis(
    double width, {
    required Paragraph paragraph,
    required List<TextShapeResult> cleanupShapes,
    String ellipsis = '...',
    bool isLastLine = false,
  }) sync* {
    var displayRuns = <GlyphRun>[];
    // Iterate in logical order to add ellipsis at overflow.
    var glyphRuns = paragraph.runs;
    Font? ellipsisFont;
    TextShapeResult? ellipsisShape;
    GlyphRun? ellipsisRun;
    double ellipsisWidth = 0;
    double x = 0;
    double ellipsisFontSize = 0;
    int ellipsisLanguage = 0;
    int startGIndex = startIndex;
    GlyphRun? endRunRef;
    bool addedEllipsis = false;

    var actualEndIndex = endIndex;
    // If it's the last line we can actually early out if the whole things fits,
    // so check that first with no extra shaping.
    if (isLastLine) {
      bool fits = true;
      measuringLastLine:
      for (int i = startRun; i < endRun + 1; i++) {
        var run = glyphRuns[i];
        int endGIndex = i == endRun ? endIndex : run.glyphCount;

        for (int j = startGIndex; j != endGIndex; j++) {
          x += run.advanceAt(j);
          if (x > width) {
            fits = false;
            break measuringLastLine;
          }
        }
        startGIndex = 0;
      }
      if (fits) {
        // It fits, just get the regular glyphs.
        yield* glyphs(paragraph);
        return;
      }
    }
    x = 0;
    startGIndex = startIndex;
    for (int i = startRun; i < endRun + 1; i++) {
      var run = glyphRuns[i];
      // The language shapes the ellipsis too (its forms and fallback), so a
      // run in another one reshapes it like another font would.
      if (run.font != ellipsisFont ||
          run.fontSize != ellipsisFontSize ||
          run.language != ellipsisLanguage) {
        // Track the latest we've checked (even if we discard it so we don't try
        // to do this again for this ellipsis).
        ellipsisFont = run.font;
        ellipsisFontSize = run.fontSize;
        ellipsisLanguage = run.language;

        // Get the next shape so we can check if it fits, otherwise keep using
        // the last one. Shape in the paragraph's direction so the ellipsis
        // resolves to the paragraph's level and orders to its end edge (the
        // left of a right to left paragraph), instead of always flowing left
        // to right.
        var nextEllipsisShape = run.font.shape(
          ellipsis,
          [
            TextRun(
              font: run.font,
              fontSize: run.fontSize,
              unicharCount: ellipsis.length,
              styleId: run.styleId,
              language: run.language,
            ),
          ],
          direction: paragraph.direction,
        );
        // Hard assumption one run and para
        var para = nextEllipsisShape.paragraphs.first;
        var nextEllipsisRun = para.runs.first;

        double nextEllipsisWidth = 0;
        for (int j = 0; j < nextEllipsisRun.glyphCount; j++) {
          nextEllipsisWidth += nextEllipsisRun.advanceAt(j);
        }

        if (ellipsisShape == null || x + nextEllipsisWidth <= width) {
          // This ellipsis still fits, go ahead and use it. Otherwise stick with
          // the old one.
          ellipsisWidth = nextEllipsisWidth;
          ellipsisRun = nextEllipsisRun;
          ellipsisShape?.dispose();
          ellipsisShape = nextEllipsisShape;
        } else {
          nextEllipsisShape.dispose();
        }
      }

      int endGIndex = i == endRun ? endIndex : run.glyphCount;
      for (int j = startGIndex; j != endGIndex; j++) {
        var advance = run.advanceAt(j);
        if (x + advance + ellipsisWidth > width) {
          actualEndIndex = j;
          addedEllipsis = true;
          break;
        }
        x += advance;
      }
      endRunRef = run;
      startGIndex = 0;
      displayRuns.add(run);
      if (addedEllipsis) {
        if (ellipsisRun != null) {
          displayRuns.add(ellipsisRun);
        }
        break;
      }
    }

    // There was enough space for it, so let's add the ellipsis. Note that we
    // already checked if this is the last line and found that the whole text
    // didn't fit.
    if (!addedEllipsis && ellipsisRun != null) {
      displayRuns.add(ellipsisRun);
    }
    var startRunRef =
        ellipsisRun == displayRuns.first ? null : displayRuns.first;

    for (final run in orderVisually(displayRuns)) {
      int startGIndex = startRunRef == run ? startIndex : 0;
      int endGIndex = endRunRef == run ? actualEndIndex : run.glyphCount;
      int j, end, inc;
      if (run.direction == TextDirection.rtl) {
        j = endGIndex - 1;
        end = startGIndex - 1;
        inc = -1;
      } else {
        j = startGIndex;
        end = endGIndex;
        inc = 1;
      }

      while (j != end) {
        yield LineRunGlyph(run, j);
        j += inc;
      }
    }
    if (ellipsisShape != null) {
      cleanupShapes.add(ellipsisShape);
    }
  }
}

abstract class BreakLinesResult extends ListBase<List<GlyphLine>> {
  void dispose();
}

abstract class TextShapeResult {
  List<Paragraph> get paragraphs;
  void dispose();
  BreakLinesResult breakLines(double width, TextAlign alignment, TextWrap wrap,
      [TextWordBreak wordBreak = TextWordBreak.breakWord]);
}

/// A representation of a styled section of text in Rive.
class TextRun {
  final Font font;
  final double fontSize;
  final double lineHeight;
  final double letterSpacing;
  final int unicharCount;
  final int styleId;

  /// The run's language as a [TextLanguages] slot, 0 to shape with the
  /// system languages.
  final int language;
  final Object? userData;

  TextRun({
    required this.font,
    required this.fontSize,
    required this.unicharCount,
    this.lineHeight = -1.0,
    this.letterSpacing = 0,
    this.styleId = 0,
    this.language = 0,
    this.userData,
  });

  TextRun copyWith({
    int? unicharCount,
    int? styleId,
    int? language,
    Object? userData,
    Font? font,
    double? fontSize,
    double? lineHeight,
    double? letterSpacing,
  }) =>
      TextRun(
        font: font ?? this.font,
        fontSize: fontSize ?? this.fontSize,
        lineHeight: lineHeight ?? this.lineHeight,
        letterSpacing: letterSpacing ?? this.letterSpacing,
        unicharCount: unicharCount ?? this.unicharCount,
        styleId: styleId ?? this.styleId,
        language: language ?? this.language,
        userData: userData ?? this.userData,
      );

  @override
  String toString() => 'TextRun($fontSize:$unicharCount:$styleId)';

  @override
  bool operator ==(Object other) =>
      other is TextRun &&
      other.font == font &&
      other.fontSize == fontSize &&
      other.unicharCount == unicharCount &&
      other.styleId == styleId &&
      other.language == language &&
      other.userData == userData;

  @override
  int get hashCode =>
      Object.hash(font, fontSize, unicharCount, styleId, language);
}

/// The languages text shapes and falls back with, like HTML's lang: usually
/// BCP 47 tags, but any string is kept as written.
///
/// They are interned into the native runtime's table, so a [TextRun] carries
/// one as a small slot number.
abstract class TextLanguages {
  /// The slot for [tag], kept exactly as written, added if new. 0 for an
  /// empty one, which shapes with the system languages.
  static int intern(String tag) => tag.isEmpty ? 0 : internTextLanguage(tag);

  /// The host's preferred languages, most preferred first, like
  /// navigator.languages: what text without a language of its own shapes
  /// with, and what fallback requests list after a text's own language.
  /// Stops following the platform's (see [followPlatformLocales]).
  static void setSystemLanguages(List<String> languages) {
    _stopFollowing?.call();
    _stopFollowing = null;
    setSystemTextLanguages(languages);
  }

  static void Function()? _stopFollowing;

  /// Uses the platform's preferred locales as the system languages, now and
  /// whenever they change, until [setSystemLanguages] sets others.
  /// [RiveNative.init] starts this.
  static void followPlatformLocales() {
    _stopFollowing ??= followPlatformLanguages(setSystemTextLanguages);
  }
}

abstract class FontTag {
  int get tag;
  static String tagToName(int tag) => String.fromCharCodes(
        [
          tag >> 24,
          (tag >> 16) & 0xFF,
          (tag >> 8) & 0xFF,
          tag & 0xFF,
        ],
      );

  static int nameToTag(String name) {
    final codeUnits = name.codeUnits;
    return codeUnits[0] << 24 |
        codeUnits[1] << 16 |
        codeUnits[2] << 8 |
        codeUnits[3];
  }
}

abstract class FontAxis extends FontTag {
  double get min;
  double get def;
  double get max;
  String get name;

  FontAxisCoord valueAt(double value);
}

class FontAxisCoord {
  final int tag;
  final double value;

  FontAxisCoord(this.tag, this.value);
}

class FontFeature {
  final int tag;
  final int value;

  FontFeature(this.tag, this.value);
}

enum FontInitStatus { success, failed, alreadyInitialized }

/// Paint type for a color glyph layer.
enum ColorGlyphPaintType {
  solid,
  linearGradient,
  radialGradient,
  sweepGradient,
  image
}

/// A gradient color stop (offset + ARGB color).
class GradientStop {
  final double offset;
  final int color; // ARGB

  GradientStop(this.offset, this.color);
}

/// A single layer of a color glyph (emoji), with its own path and paint.
class ColorGlyphLayer {
  final RawPath? path;
  final ColorGlyphPaintType paintType;
  final int color; // ARGB (used for solid fills)
  final bool useForeground;

  /// Gradient stops (empty for solid fills).
  final List<GradientStop> stops;

  /// Gradient geometry parameters.
  final double x0, y0, x1, y1;
  final double r0, r1;
  final double startAngle, endAngle;

  /// Image data (only valid when paintType == image).
  final Uint8List? imageBytes;
  final int imageWidth;
  final int imageHeight;
  final double imageBearingX, imageBearingY;
  final double imageExtentX, imageExtentY;

  ColorGlyphLayer({
    this.path,
    this.paintType = ColorGlyphPaintType.solid,
    this.color = 0xFF000000,
    this.useForeground = false,
    this.stops = const [],
    this.x0 = 0,
    this.y0 = 0,
    this.x1 = 0,
    this.y1 = 0,
    this.r0 = 0,
    this.r1 = 0,
    this.startAngle = 0,
    this.endAngle = 0,
    this.imageBytes,
    this.imageWidth = 0,
    this.imageHeight = 0,
    this.imageBearingX = 0,
    this.imageBearingY = 0,
    this.imageExtentX = 0,
    this.imageExtentY = 0,
  });

  void dispose() {
    path?.dispose();
  }
}

abstract class Font {
  // Variable axes available to the font.
  Iterable<FontAxis> get axes;
  // Features available to the font.
  Iterable<FontTag> get features;

  double axisValue(int axisTag);

  static void initialize() => initFont();

  static Font? decode(Uint8List bytes) {
    return decodeFont(bytes);
  }

  /// Maps the font at [path] instead of reading it into memory: the pages stay
  /// clean, file-backed and evictable, and nothing is copied.
  ///
  /// Only for trusted, stable local files — system fonts are the intended use.
  /// The mapping stays live for the returned font's lifetime, and null covers
  /// **only** failures detected during this call: an unsupported platform (web,
  /// Windows), a native library predating this export, a missing, unreadable,
  /// empty or oversized file, or a blob harfbuzz refuses. It says nothing about later access — if the file is
  /// truncated or its backing storage goes away, faulting a page in raises
  /// SIGBUS and terminates the process rather than returning an error.
  ///
  /// Do not use for user-supplied paths, removable media or network volumes;
  /// read the bytes and use [decode] instead. Callers must always have a
  /// [decode] fallback for the platforms that return null.
  static Font? decodeFile(String path) {
    return decodeFontFile(path);
  }

  double get ascent;
  double get descent;

  /// Distances from the baseline to the top of capital / lowercase letters,
  /// stored negative (up is -Y) like [ascent]. Both fall back to [ascent] when
  /// the font does not provide the metric.
  double get capHeight;
  double get xHeight;

  /// Where this font draws underlines and strikethroughs, see
  /// [TextDecorationMetrics].
  TextDecorationMetrics get decorationMetrics;

  double lineHeight(double fontSize) => (-ascent + descent) * fontSize;

  /// The fonts tried for glyphs a text's font lacks. [languages] gives each
  /// font's BCP 47 tag, null for a font that serves any language; a font
  /// for one of the text's languages is tried before the rest.
  static void setFallbacks(List<Font> fonts, {List<String?>? languages}) {
    setFallbackFonts(fonts);
    if (languages != null) {
      assert(languages.length == fonts.length);
      setFallbackFontLanguages([
        for (final language in languages)
          language == null ? 0 : TextLanguages.intern(language),
      ]);
    }
  }

  static bool _fallbackFontsEnabled = true;
  static bool _fallbackFontsActuallyEnabled = true;

  static T withFallbacks<T>(T Function() callback) {
    if (_fallbackFontsEnabled) {
      return callback();
    } else {
      _fallbackFontsEnabled = true;
      final result = callback();
      _fallbackFontsEnabled = false;
      return result;
    }
  }

  static T withoutFallbacks<T>(T Function() callback) {
    if (!_fallbackFontsEnabled) {
      return callback();
    } else {
      _fallbackFontsEnabled = false;
      final result = callback();
      _fallbackFontsEnabled = true;
      return result;
    }
  }

  static void disableFallback() {
    _fallbackFontsEnabled = false;
  }

  static void enableFallback() {
    _fallbackFontsEnabled = true;
  }

  final _glyphs = HashMap<int, RawPath>();
  RawPath getPath(int glyphId) {
    var path = _glyphs[glyphId];
    if (path == null) {
      path = extractGlyphPath(glyphId);
      _glyphs[glyphId] = path;
    }
    return path;
  }

  RawPath extractGlyphPath(int glyphId);

  final _inkExtents = HashMap<int, GlyphInkExtents?>();

  /// The extent of [glyphId]'s outline, or null for a glyph that draws
  /// nothing, like a space.
  GlyphInkExtents? glyphInkExtents(int glyphId) =>
      _inkExtents.putIfAbsent(glyphId, () => extractGlyphInkExtents(glyphId));

  GlyphInkExtents? extractGlyphInkExtents(int glyphId);

  /// Whether this font contains any COLR color glyphs (emoji).
  bool get hasColorGlyphs => false;

  /// Whether a specific glyph has color layers.
  bool isColorGlyph(int glyphId) => false;

  /// Get the colored layers for a color glyph.
  /// Returns an empty list for non-color glyphs.
  List<ColorGlyphLayer> getColorLayers(int glyphId,
          {int foregroundColor = 0xFF000000}) =>
      const [];

  @mustCallSuper
  void dispose() {
    for (final glyph in _glyphs.values) {
      glyph.dispose();
    }
    _glyphs.clear();
  }

  @protected
  TextShapeResult computeShape(
    List<int> codeUnits,
    List<TextRun> runs, {
    TextDirection? direction,
  });

  TextShapeResult shapeCodeUnits(
    List<int> codeUnits,
    List<TextRun> runs, {
    TextDirection? direction,
  }) {
    if (_fallbackFontsEnabled != _fallbackFontsActuallyEnabled) {
      if (_fallbackFontsEnabled) {
        enableFallbackFonts();
      } else {
        disableFallbackFonts();
      }
      _fallbackFontsActuallyEnabled = _fallbackFontsEnabled;
    }
    return computeShape(
      codeUnits,
      runs,
      direction: direction,
    );
  }

  TextShapeResult shape(
    String text,
    List<TextRun> runs, {
    TextDirection? direction,
  }) {
    if (_fallbackFontsEnabled != _fallbackFontsActuallyEnabled) {
      if (_fallbackFontsEnabled) {
        enableFallbackFonts();
      } else {
        disableFallbackFonts();
      }
      _fallbackFontsActuallyEnabled = _fallbackFontsEnabled;
    }
    return computeShape(
      text.runes.toList(),
      runs,
      direction: direction,
    );
  }

  ui.Path getUiPath(int glyphId) {
    var path = ui.Path();
    var rawPath = getPath(glyphId);
    rawPath.issueCommands(path);
    rawPath.dispose();
    return path;
  }

  Font? withOptions(
    Iterable<FontAxisCoord> coords,
    Iterable<FontFeature> features,
  );
}

// Helper class to make conversion in dart behave like cpp
abstract class TextHelper {
  double convertStringToNumber(String value);
  double convertIntToNumber(int value);

  /// Formats [value] with a printf-style [spec] exactly like the runtime's
  /// string template converter. Null when the native library predates it.
  String? formatTemplateNumber(double value, String spec);
  static TextHelper? init() {
    return initTextHelper();
  }
}
