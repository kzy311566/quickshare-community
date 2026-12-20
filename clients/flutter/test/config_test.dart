import 'package:flutter_test/flutter_test.dart';
import 'package:quickshare_app/core/config.dart';

void main() {
  test('Only accept service origins', () {
    for (final malformed in ['ftp://host', 'https://user@host', 'http://host/path',
      'https://host:65536', 'https://host?x=1', '']) {
      expect(AppConfig.parseOrigin(malformed), isNull);
    }
    AppConfig.endpoint = AppConfig.parseOrigin('https://example.org:8443/');
    expect(AppConfig.wsBase, 'wss://example.org:8443/ws');
  });
}
