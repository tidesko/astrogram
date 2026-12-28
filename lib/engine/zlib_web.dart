import 'dart:typed_data';

import 'inflate.dart';

Uint8List zlibDecode(Uint8List data) => inflateZlib(data);

/// Browsers have no synchronous compressor, so data is stored uncompressed.
/// The files are larger but completely valid.
Uint8List zlibEncode(Uint8List data) => storeZlib(data);
