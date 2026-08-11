import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

/// Split an NDJSON byte stream into decoded JSON maps (one object per line).
Stream<Map<String, Object?>> decodeNdjsonStream(Stream<List<int>> bytes) {
  return Stream.multi((controller) {
    var buffer = '';
    late final StreamSubscription<List<int>> sub;
    sub = bytes.listen(
      (chunk) {
        buffer += utf8.decode(chunk, allowMalformed: true);
        while (true) {
          final idx = buffer.indexOf('\n');
          if (idx < 0) break;
          final line = buffer.substring(0, idx).trim();
          buffer = buffer.substring(idx + 1);
          if (line.isEmpty) continue;
          try {
            final decoded = jsonDecode(line);
            if (decoded is Map) {
              controller.add(Map<String, Object?>.from(decoded));
            } else {
              controller.addError(
                FormatException('NDJSON line must be a JSON object'),
              );
            }
          } catch (e, st) {
            controller.addError(e, st);
          }
        }
      },
      onError: controller.addError,
      onDone: () {
        final trailing = buffer.trim();
        if (trailing.isNotEmpty) {
          try {
            final decoded = jsonDecode(trailing);
            if (decoded is Map) {
              controller.add(Map<String, Object?>.from(decoded));
            }
          } catch (e, st) {
            controller.addError(e, st);
          }
        }
        controller.close();
      },
      cancelOnError: false,
    );
    controller.onCancel = () => sub.cancel();
  });
}

/// Encode maps as NDJSON bytes.
Uint8List encodeNdjson(Iterable<Map<String, Object?>> frames) {
  final buf = StringBuffer();
  for (final frame in frames) {
    buf.writeln(jsonEncode(frame));
  }
  return Uint8List.fromList(utf8.encode(buf.toString()));
}
