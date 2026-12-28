import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

/// Leaves one core free for the interface, and avoids heating up a phone.
int get cores => math.max(1, math.min(6, Platform.numberOfProcessors - 1));

Future<R> inBackground<M, R>(R Function(M) f, M m) => Isolate.run(() => f(m));
