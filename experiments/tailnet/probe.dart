import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'package:ffi/ffi.dart';

typedef Start = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);
typedef Open = int Function(Pointer<Utf8>, Pointer<Utf8>, Pointer<Utf8>);

Future<void> main(List<String> args) async {
  final lib = DynamicLibrary.open(args[0]);
  final start = lib.lookupFunction<Start, Open>('NiomaProbeStart');
  final stop = lib.lookupFunction<Void Function(), void Function()>(
    'NiomaProbeStop',
  );
  final port = using(
    (arena) => start(
      args[1].toNativeUtf8(allocator: arena),
      args[2].toNativeUtf8(allocator: arena),
      args[3].toNativeUtf8(allocator: arena),
    ),
  );
  if (port <= 0) throw StateError('start failed $port');
  final client = HttpClient(context: SecurityContext(withTrustedRoots: false));
  client.findProxy = (_) => 'DIRECT';
  client.badCertificateCallback = (cert, host, port) =>
      base64Encode(cert.der) == args[4];
  try {
    final req = await client.getUrl(Uri.parse('https://127.0.0.1:$port/'));
    req.followRedirects = false;
    final response = await req.close();
    if (response.statusCode != 200)
      throw StateError('HTTP ${response.statusCode}');
    stdout.writeln(await response.transform(utf8.decoder).join());
  } finally {
    client.close(force: true);
    stop();
  }
}
