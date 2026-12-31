import 'dart:io';

import 'package:redis/redis.dart';

class AtRedisConnection {
  Socket? socket;
  late Command command;

  Future<void> close() async {
    // NOTE Socket.close keeps the socket until the server closes its side too.
    socket?.destroy();
  }
}

class AtRedisConfig {
  String? host;
  int? port;
  String? auth;
}
