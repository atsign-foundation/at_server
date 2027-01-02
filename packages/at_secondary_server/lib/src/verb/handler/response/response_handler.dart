import 'package:at_commons/at_commons.dart';
import 'package:at_server_spec/at_server_spec.dart';

abstract class ResponseHandler {
  /// Writes [response], the answer to [verb], to [connection] as one line. A
  /// data answer that is not one line is answered with AT0011.
  Future<void> process(AtConnection connection, Response response, Verb verb);
}
