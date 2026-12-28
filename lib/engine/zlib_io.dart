import 'dart:io';
import 'dart:typed_data';

Uint8List _u8(List<int> v) => v is Uint8List ? v : Uint8List.fromList(v);

Uint8List zlibDecode(Uint8List data) => _u8(zlib.decode(data));
Uint8List zlibEncode(Uint8List data) => _u8(ZLibCodec(level: 5).encode(data));
