int get cores => 1;

Future<R> inBackground<M, R>(R Function(M) f, M m) async => f(m);
