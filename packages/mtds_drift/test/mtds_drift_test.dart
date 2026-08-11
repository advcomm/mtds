import 'package:mtds_drift/mtds_drift.dart';
import 'package:test/test.dart';

void main() {
  test('MtdsConfig defaults are sensible', () {
    const config = MtdsConfig();
    expect(config.autoDiscoverTables, isTrue);
    expect(config.mutationBatchSize, greaterThan(0));
    expect(config.isTableExcluded('mtds_cdc'), isTrue);
    expect(config.isTableExcluded('customers'), isFalse);
  });

  test('public exports include MtdsClient type', () {
    expect(MtdsClient, isNotNull);
  });
}
