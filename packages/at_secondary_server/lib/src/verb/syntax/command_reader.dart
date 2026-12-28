import 'dart:collection';

import 'package:at_secondary/src/verb/syntax/characters.dart';
import 'package:meta/meta.dart';

/// Thrown by a [CommandReader] where a command departs from the grammar.
class SyntaxRefusal implements Exception {
  /// What the grammar allows there, without any of the command's text.
  final String reason;

  const SyntaxRefusal(this.reason);
}

/// Reads one command from left to right, collecting its [fields].
///
/// A method that `take`s moves past what it finds and never moves back. One
/// that returns a bool moves only when it returns true; the others throw a
/// [SyntaxRefusal] when what they read is not there.
class CommandReader {
  static const int _colon = 0x3a;
  static const int _end = -1;

  /// The most digits a `number` has.
  static const int maxDigits = 18;

  final String _command;

  /// The fields read so far, each of the verb's other fields being null.
  final HashMap<String, String?> fields;

  int _at = 0;
  int _examined = 0;

  /// A reader at the start of [_command], whose verb has [fieldNames].
  CommandReader(this._command, Iterable<String> fieldNames)
      : fields = HashMap.fromIterable(fieldNames, value: (_) => null);

  /// How many characters have been looked at, a character looked at twice
  /// counting twice. Counted only where asserts are enabled.
  @visibleForTesting
  int get examined => _examined;

  /// How many code units have been read.
  int get position => _at;

  /// Whether the whole command has been read.
  bool get atEnd => _at == _command.length;

  /// What has been read since [position] was [start].
  String since(int start) => _command.substring(start, _at);

  /// Throws a [SyntaxRefusal] saying that the grammar has [expected] here.
  Never refuse(String expected) => throw SyntaxRefusal('expected $expected');

  /// Refuses a command with text left to read.
  void expectEnd() {
    if (!atEnd) refuse('no more text');
  }

  /// Whether [text], exactly, comes next.
  bool sees(String text) => _seesAt(0, text, exact: true);

  /// Takes [text], exactly, if it comes next.
  bool take(String text) => _takeIf(sees(text), text.length);

  /// Takes [text], exactly.
  void expect(String text) {
    if (!take(text)) refuse('"$text"');
  }

  /// Whether the element `:`[name]`:` comes next, its name in either case.
  bool seesElement(String name) =>
      _unit() == _colon &&
      _seesAt(1, name, exact: false) &&
      _unit(name.length + 1) == _colon;

  /// Takes `:`[name]`:` if it comes next, after which the element has begun.
  bool takeElement(String name) => _takeIf(seesElement(name), name.length + 2);

  /// Takes [name]`:` if it comes next, for an element that ends with its colon.
  bool takeLeading(String name, {bool exact = false}) => _takeIf(
      _seesAt(0, name, exact: exact) && _unit(name.length) == _colon,
      name.length + 1);

  /// Takes `:`[word] if a colon comes straight after it, leaving that colon.
  bool takeFlag(String word, {bool exact = false}) => _takeIf(
      _unit() == _colon &&
          _seesAt(1, word, exact: exact) &&
          _unit(word.length + 1) == _colon,
      word.length + 1);

  /// Takes `:`[word] if [word] is the whole word there, for the places no key
  /// can follow.
  bool takeWholeWord(String word) => _takeIf(
      _unit() == _colon &&
          _seesAt(1, word, exact: false) &&
          _endsWord(_unit(word.length + 1)),
      word.length + 1);

  /// Takes the longest run of characters [allowed] allows, refusing fewer than
  /// [min] or more than [max] of them.
  void skip(CharacterRule allowed, String expected, {int min = 1, int? max}) {
    final int start = _at;
    while (!atEnd && allowed(_unit())) {
      if (_at - start == max) refuse(expected);
      _at++;
    }
    if (_at - start < min) refuse(expected);
  }

  /// Takes a run of characters, as [skip] does, as [field].
  void takeRun(String field, CharacterRule allowed, String expected,
      {int min = 1, int? max}) {
    final int start = _at;
    skip(allowed, expected, min: min, max: max);
    fields[field] = since(start);
  }

  /// Takes one of [words] as [field], spelt as it is in [words].
  String takeOneOf(String field, List<String> words, {bool exact = false}) =>
      takeAnyOf(field, words, exact: exact) ?? refuse(words.join('/'));

  /// Takes one of [words], as [takeOneOf] does, if one comes next, else
  /// returns null.
  String? takeAnyOf(String field, List<String> words, {bool exact = false}) {
    for (final String word in words) {
      if (_seesAt(0, word, exact: exact) && !isWordChar(_unit(word.length))) {
        _at += word.length;
        return fields[field] = word;
      }
    }
    return null;
  }

  /// `boolean`.
  void takeBoolean(String field) => takeOneOf(field, const ['true', 'false']);

  /// `number`.
  void takeNumber(String field) =>
      takeRun(field, isDigit, 'a number of at most $maxDigits digits as $field',
          max: maxDigits);

  /// `"-1" / number`.
  void takeNumberOrMinusOne(String field) {
    if (take('-1')) {
      fields[field] = '-1';
    } else {
      takeNumber(field);
    }
  }

  /// `timestamp`.
  void takeTimestamp(String field) {
    const String expected = 'a time as yyyy-mm-ddThh:mm:ssZ';
    final int start = _at;
    _takeDigits(4, expected);
    for (final String separator in const ['-', '-', 'T', ':', ':']) {
      if (!take(separator)) refuse(expected);
      _takeDigits(2, expected);
    }
    if (take('.')) skip(isDigit, expected);
    if (!takeWord('Z')) refuse(expected);
    fields[field] = since(start);
  }

  /// Takes [word], in either case, if it comes next.
  bool takeWord(String word) =>
      _takeIf(_seesAt(0, word, exact: false), word.length);

  /// Whether four digits and a hyphen come [ahead] characters from here.
  bool seesYear({int ahead = 0}) {
    for (int i = 0; i < 4; i++) {
      if (!isDigit(_unit(ahead + i))) return false;
    }
    return _unit(ahead + 4) == 0x2d;
  }

  /// `date`.
  void takeDate(String field) {
    const String expected = 'a date as yyyy-mm-dd';
    final int start = _at;
    _takeDigits(4, expected);
    if (!take('-') || _unit() > 0x31) refuse(expected);
    _takeDigits(2, expected);
    if (!take('-') || _unit() > 0x33) refuse(expected);
    _takeDigits(2, expected);
    fields[field] = since(start);
  }

  /// `1*any`, to the end of the command.
  void takeText(String field) => takeRun(field, isAny, 'text as $field');

  /// The rest of the command, which must not be empty, as [field].
  ///
  /// It is not looked at, so it may hold a line terminator, which the grammar
  /// does not allow: that is for the caller to refuse.
  void takeUnread(String field) {
    if (atEnd) refuse('text as $field');
    fields[field] = _command.substring(_at);
    skipRest();
  }

  /// `json-object`, or `json-array` where [opening] is `[`, as [field].
  ///
  /// It is looked at only as far as [opening]. The JSON decoder judges it, and
  /// a line terminator in it is for the caller to refuse.
  void takeJson(String field, {String opening = '{'}) {
    final int start = _at;
    skip(_isJsonSpace, 'JSON as $field', min: 0);
    if (!sees(opening)) refuse('JSON beginning "$opening" as $field');
    fields[field] = _command.substring(start);
    skipRest();
  }

  /// Moves to the end of the command without looking at what is left of it.
  void skipRest() => _at = _command.length;

  void _takeDigits(int count, String expected) {
    for (int i = 0; i < count; i++) {
      if (!isDigit(_unit())) refuse(expected);
      _at++;
    }
  }

  bool _takeIf(bool found, int length) {
    if (found) _at += length;
    return found;
  }

  bool _seesAt(int ahead, String text, {required bool exact}) {
    for (int i = 0; i < text.length; i++) {
      final int wanted = text.codeUnitAt(i);
      final int unit = _unit(ahead + i);
      if (exact ? unit != wanted : _lower(unit) != _lower(wanted)) return false;
    }
    return true;
  }

  int _unit([int ahead = 0]) {
    assert(++_examined > 0);
    final int index = _at + ahead;
    return index < _command.length ? _command.codeUnitAt(index) : _end;
  }

  static int _lower(int unit) =>
      unit >= 0x41 && unit <= 0x5a ? unit + 0x20 : unit;

  static bool _isJsonSpace(int unit) => unit == 0x20 || unit == 0x09;

  static bool _endsWord(int unit) =>
      unit == _end ||
      unit == _colon ||
      unit == 0x40 ||
      unit == 0x7b ||
      !isVisible(unit);
}
