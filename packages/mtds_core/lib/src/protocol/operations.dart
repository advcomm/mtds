/// Protocol operation names used on the wire.
enum MtdsOperation {
  upsert('upsert'),
  delete('delete');

  const MtdsOperation(this.wire);

  final String wire;

  static MtdsOperation parse(String value) {
    final v = value.toLowerCase();
    for (final o in values) {
      if (o.wire == v) return o;
    }
    throw FormatException('Unknown operation: $value');
  }
}
