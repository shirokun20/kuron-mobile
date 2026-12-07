/// Static, side-effect-free decoder for Dean Edwards P.A.C.K.E.R. payloads.
///
/// A packed script has the shape
/// `eval(function(p,a,c,k,e,d){...}('payload',36,42,'a|b|...'.split('|'),0,{}))`.
/// The payload is decoded by replacing whole-word alphanumeric tokens with the
/// symbol table `k`, using radix `a` (36 or 62). **No JavaScript is executed** —
/// the body of the wrapper function is ignored entirely, only its arguments
/// are read as data.
class PackerUnpacker {
  static final RegExp _wrapper = RegExp(
    r'function\s*\(\s*p\s*,\s*a\s*,\s*c\s*,\s*k\s*,\s*e\s*,\s*d\s*\)',
  );

  /// Unpacks the first P.A.C.K.E.R. block in [source], or `null` when absent.
  static String? unpack(String source) {
    final all = unpackAll(source);
    return all.isEmpty ? null : all.first;
  }

  /// Unpacks every P.A.C.K.E.R. block in [source], in source order.
  static List<String> unpackAll(String source) {
    final out = <String>[];
    for (final match in _wrapper.allMatches(source)) {
      final decoded = _decodeBlock(source, match.end);
      if (decoded != null) out.add(decoded);
    }
    return out;
  }

  static String? _decodeBlock(String source, int afterSignature) {
    var i = afterSignature;
    while (i < source.length && _isSpace(source.codeUnitAt(i))) {
      i++;
    }
    if (i >= source.length || source[i] != '{') return null;
    final bodyEnd = _findMatching(
      source,
      i,
      '{'.codeUnitAt(0),
      '}'.codeUnitAt(0),
    );
    if (bodyEnd < 0) return null;

    i = bodyEnd + 1;
    while (i < source.length && _isSpace(source.codeUnitAt(i))) {
      i++;
    }
    if (i >= source.length || source[i] != '(') return null;
    final argsEnd = _findMatching(
      source,
      i,
      '('.codeUnitAt(0),
      ')'.codeUnitAt(0),
    );
    if (argsEnd < 0) return null;

    final args = _splitTopLevel(source.substring(i + 1, argsEnd));
    if (args.length < 4) return null;

    final payload = _parseJsString(args[0].trim());
    if (payload == null) return null;
    final radix = int.tryParse(args[1].trim()) ?? 36;
    if (radix != 36 && radix != 62) return null;
    final count = int.tryParse(args[2].trim()) ?? 0;
    var words = _parseSymbolTable(args[3].trim());
    if (words.isEmpty) return null;
    if (count > 0 && count < words.length) {
      words = words.sublist(0, count);
    }
    return _substitute(payload, radix, words);
  }

  /// Replaces only whole alphanumeric words whose base-[radix] value indexes a
  /// symbol. Replacement is a single pass over the original payload, so text
  /// inside inserted symbols is never re-substituted.
  static String _substitute(String payload, int radix, List<String> words) {
    return payload.replaceAllMapped(RegExp(r'\b[0-9A-Za-z]+\b'), (match) {
      final token = match.group(0)!;
      final index = _decodeToken(token, radix);
      if (index == null || index >= words.length) return token;
      final word = words[index];
      return word.isEmpty ? token : word;
    });
  }

  static int? _decodeToken(String token, int radix) {
    var value = 0;
    for (final codeUnit in token.codeUnits) {
      final digit = _digit(codeUnit, radix);
      if (digit < 0) return null;
      value = value * radix + digit;
      if (value > 0x3fffffff) return null;
    }
    return value;
  }

  static int _digit(int codeUnit, int radix) {
    if (codeUnit >= 48 && codeUnit <= 57) {
      final d = codeUnit - 48;
      return d < radix ? d : -1;
    }
    if (codeUnit >= 97 && codeUnit <= 122) {
      final d = codeUnit - 97 + 10;
      return d < radix ? d : -1;
    }
    if (radix > 36 && codeUnit >= 65 && codeUnit <= 90) {
      final d = codeUnit - 65 + 36;
      return d < radix ? d : -1;
    }
    return -1;
  }

  static List<String> _parseSymbolTable(String arg) {
    var raw = arg;
    var separator = '|';
    final splitIndex = raw.lastIndexOf('.split(');
    if (splitIndex >= 0) {
      final sepLiteral = _parseJsString(
        raw.substring(splitIndex + '.split('.length).trim(),
      );
      if (sepLiteral != null && sepLiteral.isNotEmpty) separator = sepLiteral;
      raw = raw.substring(0, splitIndex).trim();
    }

    if (raw.startsWith('[') && raw.endsWith(']')) {
      return _splitTopLevel(raw.substring(1, raw.length - 1))
          .map((part) => _parseJsString(part.trim()) ?? part.trim())
          .toList(growable: false);
    }

    final decoded = _parseJsString(raw) ?? '';
    if (decoded.isEmpty) return const [];
    final out = <String>[];
    final buffer = StringBuffer();
    var escaped = false;
    for (var i = 0; i < decoded.length; i++) {
      final ch = decoded[i];
      if (escaped) {
        buffer.write(ch);
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == separator) {
        out.add(buffer.toString());
        buffer.clear();
      } else {
        buffer.write(ch);
      }
    }
    out.add(buffer.toString());
    return List<String>.unmodifiable(out);
  }

  /// Parses a single- or double-quoted JavaScript string literal, decoding the
  /// common escape sequences without evaluating anything.
  static String? _parseJsString(String arg) {
    final s = arg.trim();
    if (s.length < 2) return null;
    final quote = s.codeUnitAt(0);
    if (quote != 0x27 && quote != 0x22) return null;

    final buffer = StringBuffer();
    var i = 1;
    while (i < s.length) {
      final codeUnit = s.codeUnitAt(i);
      if (codeUnit == quote) return buffer.toString();
      if (codeUnit != 0x5c) {
        buffer.writeCharCode(codeUnit);
        i++;
        continue;
      }
      i++;
      if (i >= s.length) break;
      final esc = s[i++];
      switch (esc) {
        case 'n':
          buffer.writeCharCode(10);
          break;
        case 'r':
          buffer.writeCharCode(13);
          break;
        case 't':
          buffer.writeCharCode(9);
          break;
        case 'b':
          buffer.writeCharCode(8);
          break;
        case 'f':
          buffer.writeCharCode(12);
          break;
        case 'v':
          buffer.writeCharCode(11);
          break;
        case '0':
          buffer.writeCharCode(0);
          break;
        case 'x':
          final hex = s.substring(i, (i + 2).clamp(0, s.length).toInt());
          final value = int.tryParse(hex, radix: 16);
          if (value != null) {
            buffer.writeCharCode(value);
            i += 2;
          }
          break;
        case 'u':
          final hex = s.substring(i, (i + 4).clamp(0, s.length).toInt());
          final value = int.tryParse(hex, radix: 16);
          if (value != null) {
            buffer.writeCharCode(value);
            i += 4;
          }
          break;
        default:
          // Includes `\'`, `\"`, `\\` and JS's harmless `\/`.
          buffer.write(esc);
      }
    }
    return null; // Unterminated literal.
  }

  /// Splits on top-level commas, ignoring commas inside strings/brackets.
  static List<String> _splitTopLevel(String s) {
    final out = <String>[];
    final buffer = StringBuffer();
    var quote = 0;
    var escaped = false;
    var depth = 0;
    for (var i = 0; i < s.length; i++) {
      final codeUnit = s.codeUnitAt(i);
      if (escaped) {
        buffer.writeCharCode(codeUnit);
        escaped = false;
        continue;
      }
      if (quote != 0) {
        buffer.writeCharCode(codeUnit);
        if (codeUnit == quote) quote = 0;
        if (codeUnit == 0x5c) escaped = true;
        continue;
      }
      if (codeUnit == 0x27 || codeUnit == 0x22) {
        quote = codeUnit;
        buffer.writeCharCode(codeUnit);
      } else if (codeUnit == 0x28 || codeUnit == 0x5b || codeUnit == 0x7b) {
        depth++;
        buffer.writeCharCode(codeUnit);
      } else if (codeUnit == 0x29 || codeUnit == 0x5d || codeUnit == 0x7d) {
        depth--;
        buffer.writeCharCode(codeUnit);
      } else if (codeUnit == 0x2c && depth == 0) {
        out.add(buffer.toString().trim());
        buffer.clear();
      } else {
        buffer.writeCharCode(codeUnit);
      }
    }
    final tail = buffer.toString().trim();
    if (tail.isNotEmpty) out.add(tail);
    return List<String>.unmodifiable(out);
  }

  static int _findMatching(String s, int start, int open, int close) {
    var depth = 0;
    var quote = 0;
    var escaped = false;
    for (var i = start; i < s.length; i++) {
      final codeUnit = s.codeUnitAt(i);
      if (escaped) {
        escaped = false;
        continue;
      }
      if (quote != 0) {
        if (codeUnit == 0x5c) {
          escaped = true;
        } else if (codeUnit == quote) {
          quote = 0;
        }
        continue;
      }
      if (codeUnit == 0x27 || codeUnit == 0x22) {
        quote = codeUnit;
      } else if (codeUnit == open) {
        depth++;
      } else if (codeUnit == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  static bool _isSpace(int codeUnit) =>
      codeUnit == 0x20 ||
      codeUnit == 0x09 ||
      codeUnit == 0x0a ||
      codeUnit == 0x0d;
}
