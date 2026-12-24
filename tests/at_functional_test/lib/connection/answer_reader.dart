import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// A prompt in front of an answer on the same line.
final RegExp _promptAhead = RegExp(r'^@(?:[^\s:@]*@)?(?=(?:data|error):)');

/// Reads [socket] one answer at a time: each `data:` or `error:` line, and
/// each prompt that names an atSign, such as `@alice@`; a bare `@` prompt is
/// skipped. A prompt is its own answer even when the line that follows it
/// arrives in the same read. The reader answers null once the atServer has
/// closed the connection, and throws if nothing arrives within 30 seconds.
Future<String?> Function() answersOf(Socket socket) {
  final StreamController<String> lines = StreamController<String>();
  String pending = '';
  socket.listen((data) {
    pending += utf8.decode(data);
    int end;
    while ((end = pending.indexOf('\n')) != -1) {
      final String line = pending.substring(0, end).trim();
      final Match? prompt = _promptAhead.firstMatch(line);
      if (prompt != null && prompt[0] != '@') {
        lines.add(prompt[0]!);
      }
      lines.add(line.substring(prompt?.end ?? 0));
      pending = pending.substring(end + 1);
    }
    // NOTE a prompt ends an answer without a newline.
    if (RegExp(r'^@?[^\s:@]*@$').hasMatch(pending.trim())) {
      if (pending.trim() != '@') {
        lines.add(pending.trim());
      }
      pending = '';
    }
  }, onDone: lines.close, onError: (_) => lines.close());
  final StreamIterator<String> answers = StreamIterator(lines.stream);
  return () async {
    if (!await answers.moveNext().timeout(const Duration(seconds: 30))) {
      return null;
    }
    return answers.current;
  };
}

/// Whether [answer] is a prompt naming an atSign, such as `@alice@`.
bool isPrompt(String? answer) =>
    answer != null && RegExp(r'^@[^\s:@]*@$').hasMatch(answer);
