import 'dart:collection';

import 'package:at_commons/at_commons.dart';
import 'package:at_secondary/src/utils/handler_util.dart';
import 'package:test/test.dart';

void main() {
  HashMap<String, String?> read(String command) => getVerbParam(command);

  final Matcher isRefused = throwsA(isA<InvalidSyntaxException>());

  group('enroll operation syntax', () {
    test('infons parses, and carries the namespace', () {
      final HashMap<String, String?> fields = read('enroll:infons:wavi');
      expect(fields['operation'], 'infons');
      expect(fields['listNamespace'], 'wavi',
          reason: 'infons shares the listNamespace field with listns');
    });

    test('an unknown operation is refused', () {
      expect(() => read('enroll:bogusop:wavi'), isRefused);
      expect(() => read('enroll:'), isRefused);
    });

    test('infons is exactly as strict as the operations around it', () {
      for (final String operation in ['infons', 'listns', 'list']) {
        expect(() => read('enroll:${operation}X:wavi'), isRefused,
            reason: operation);
      }
    });

    test('every operation at_commons defines parses', () {
      for (final command in [
        'enroll:request:{"appName":"a"}',
        'enroll:approve:{"enrollmentId":"x"}',
        'enroll:deny:{"enrollmentId":"x"}',
        'enroll:revoke:{"enrollmentId":"x"}',
        'enroll:revoke:force:{"enrollmentId":"x"}',
        'enroll:unrevoke:{"enrollmentId":"x"}',
        'enroll:delete:{"enrollmentId":"x"}',
        'enroll:update:{"enrollmentId":"x"}',
        'enroll:fetch:{"enrollmentId":"x"}',
        'enroll:list',
        'enroll:listns:wavi',
        'enroll:infons:wavi',
      ]) {
        expect(() => read(command), returnsNormally, reason: command);
      }
    });

    test('listns is not shadowed by list', () {
      expect(read('enroll:listns:wavi')['operation'], 'listns');
    });
  });
}
