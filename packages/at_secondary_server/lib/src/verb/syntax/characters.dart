/// Whether a UTF-16 code unit is one a rule of the grammar allows.
typedef CharacterRule = bool Function(int unit);

/// `ALPHA`.
bool isAlpha(int unit) =>
    (unit >= 0x41 && unit <= 0x5a) || (unit >= 0x61 && unit <= 0x7a);

/// `DIGIT`.
bool isDigit(int unit) => unit >= 0x30 && unit <= 0x39;

/// `word-char`.
bool isWordChar(int unit) => isAlpha(unit) || isDigit(unit) || unit == 0x5f;

/// `id-char`.
bool isIdChar(int unit) => isWordChar(unit) || unit == 0x2d;

/// Whether [unit] is LF, CR, U+2028 or U+2029.
bool isLineTerminator(int unit) =>
    unit == 0x0a || unit == 0x0d || unit == 0x2028 || unit == 0x2029;

/// `any`.
bool isAny(int unit) => !isLineTerminator(unit);

/// `blank`.
bool isBlank(int unit) =>
    unit == 0x20 ||
    unit == 0x09 ||
    unit == 0x0b ||
    unit == 0x0c ||
    unit == 0xa0 ||
    unit == 0x1680 ||
    (unit >= 0x2000 && unit <= 0x200a) ||
    unit == 0x202f ||
    unit == 0x205f ||
    unit == 0x3000 ||
    unit == 0xfeff;

/// `visible`.
bool isVisible(int unit) => !isBlank(unit) && !isLineTerminator(unit);

/// `part-char`.
bool isPartChar(int unit) => unit != 0x3a && unit != 0x40 && isVisible(unit);

/// What `notify-key` holds after its first character. The handler of `notify:`
/// judges whether the text is a key.
bool isNotifyKeyChar(int unit) => unit != 0x40;

/// What `notifier` holds.
bool isNotifierChar(int unit) => unit != 0x3a && isVisible(unit);

/// What `list-namespace` holds.
bool isListNamespaceChar(int unit) =>
    unit != 0x3a && unit != 0x7b && isAny(unit);

/// Whether [text] holds a line terminator.
bool holdsLineTerminator(String text) {
  for (int i = 0; i < text.length; i++) {
    if (isLineTerminator(text.codeUnitAt(i))) return true;
  }
  return false;
}
