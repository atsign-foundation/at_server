import 'dart:async';

/// A call held from when it is [reached] until [release].
class Hold {
  final Completer<void> _reached = Completer<void>();
  final Completer<void> _released = Completer<void>();

  Future<void> get reached => _reached.future;

  bool get isReached => _reached.isCompleted;

  /// Lets the call go on; a second release does nothing.
  void release() {
    if (!_released.isCompleted) _released.complete();
  }

  Future<void> wait() {
    _reached.complete();
    return _released.future;
  }
}
