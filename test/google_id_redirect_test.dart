import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/mirushin_id/data/mirushin_id_client.dart';

void main() {
  test('Web return origin and app path are fixed for each deployment', () {
    MirushinIdConfig config(String tier) => MirushinIdConfig(
      url: 'https://auth.example.com',
      publishableKey: 'sb_publishable_fixture',
      environment: tier,
      googleEnabled: true,
      captchaPage: 'https://auth.example.com/challenge',
    );
    final staging = config('staging');
    final production = config('production');
    final local = Uri.parse('http://127.0.0.1:7357/app/settings');
    final live = Uri.parse('https://mirushin.emp0ry.com/app/');
    expect(production.webReturnFor(live), MirushinIdClient.webCallback);
    expect(
      staging.webReturnFor(local)?.toString(),
      'http://127.0.0.1:7357/app/id-callback.html',
    );
    expect(staging.webReturnFor(live), isNull);
    expect(production.webReturnFor(local), isNull);
    for (final page in [
      local.replace(port: 7358),
      local.replace(host: 'localhost'),
      local.replace(userInfo: 'other'),
      local.replace(path: '/apps/'),
      live.replace(host: 'mirushin.emp0ry.com.example.com'),
      live.replace(scheme: 'http'),
      live.replace(path: '/'),
      live.replace(port: 8443),
    ]) {
      expect(staging.webReturnFor(page), isNull);
      expect(production.webReturnFor(page), isNull);
    }
  });
}
