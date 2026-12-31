import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/settings/domain/update_models.dart';

void main() {
  group('isNewerVersion', () {
    test(
      'orders same-version rebuilds numerically across native platforms',
      () {
        expect(isNewerVersion('v3.3.42+250', '3.3.42+249'), isTrue);
        expect(isNewerVersion('v3.3.42+1000', '3.3.42+999'), isTrue);
        expect(isNewerVersion('v3.3.42+249', '3.3.42+250'), isFalse);
        expect(isNewerVersion('v3.3.42+249', '3.3.42+249'), isFalse);
        expect(isNewerVersion('v3.3.42+250', '3.3.42'), isFalse);
        expect(isNewerVersion('v3.3.42', '3.3.42+249'), isFalse);
        expect(isNewerVersion('v3.3.42+oops', '3.3.42+249'), isFalse);
        expect(isNewerVersion('v3.3.41+999', '3.3.42+249'), isFalse);
        expect(isNewerVersion('v3.3.43+1', '3.3.42+249'), isTrue);
        expect(releaseBuild('v3.3.42', 'MiruShin v3.3.42+249'), 249);
        expect(releaseBuild('v3.3.42+250', null), 250);
        expect(releaseBuild('v3.3.42', 'MiruShin v3.3.42'), isNull);
        expect(
          () => releaseBuild('v3.3.42+250', 'MiruShin v3.3.42+249'),
          throwsFormatException,
        );
      },
    );

    test('keeps APK names and versionName stable for a build-specific tag', () {
      const name = 'MiruShin-android-v3.3.42-arm64-v8a.apk';
      for (final path in ['v3.3.42+250', 'v3.3.42%2B250', 'v3.3.42']) {
        final asset = UpdateAsset(
          name: name,
          size: 100,
          downloadUrl:
              'https://github.com/emp0ry/MiruShin/releases/download/$path/$name',
          digest: 'sha256:${"a" * 64}',
        );
        final update = UpdateInfo(
          tagName: 'v3.3.42+250',
          buildNumber: 250,
          releaseUrl: '',
          hasUpdate: true,
          assets: [asset],
        );
        expect(update.versionLabel, 'v3.3.42+250');
        expect(update.marketingTag, 'v3.3.42');
        expect(
          selectAndroidUpdateAsset(update, 'arm64-v8a'),
          path == 'v3.3.42' ? null : asset,
        );
      }
    });

    test('compares numeric version components', () {
      expect(isNewerVersion('v2.6.0', '2.5.9+48'), isTrue);
      expect(isNewerVersion('2.5.1', '2.5.0'), isTrue);
      expect(isNewerVersion('2.5.0', '2.5.0'), isFalse);
      expect(isNewerVersion('2.4.99', '2.5.0'), isFalse);
    });

    test('rejects malformed versions', () {
      expect(isNewerVersion('latest', '2.5.0'), isFalse);
      expect(isNewerVersion('2.6.0', 'unknown'), isFalse);
    });
  });

  group('selectDesktopUpdateAsset', () {
    const List<UpdateAsset> assets = <UpdateAsset>[
      UpdateAsset(
        name: 'MiruShin-windows-v2.6.0-portable.zip',
        downloadUrl: 'https://example.invalid/windows.zip',
        size: 1,
      ),
      UpdateAsset(
        name: 'MiruShin-windows-v2.6.0-setup.msi',
        downloadUrl: 'https://example.invalid/windows.msi',
        size: 2,
      ),
      UpdateAsset(
        name: 'MiruShin-windows-v2.6.0-setup.exe',
        downloadUrl: 'https://example.invalid/windows.exe',
        size: 3,
      ),
      UpdateAsset(
        name: 'MiruShin-macos-v2.6.0.dmg',
        downloadUrl: 'https://example.invalid/macos.dmg',
        size: 4,
      ),
      UpdateAsset(
        name: 'MiruShin-linux-v2.6.0.AppImage',
        downloadUrl: 'https://example.invalid/linux.AppImage',
        size: 5,
      ),
      UpdateAsset(
        name: 'MiruShin-linux-v2.6.0.tar.gz',
        downloadUrl: 'https://example.invalid/linux.tar.gz',
        size: 6,
      ),
    ];

    test('prefers the Windows setup executable', () {
      final UpdateAsset? selected = selectDesktopUpdateAsset(
        assets,
        DesktopUpdatePlatform.windows,
      );
      expect(selected?.name, endsWith('setup.exe'));
    });

    test('selects only replaceable macOS and Linux packages', () {
      expect(
        selectDesktopUpdateAsset(assets, DesktopUpdatePlatform.macos)?.name,
        endsWith('.dmg'),
      );
      expect(
        selectDesktopUpdateAsset(assets, DesktopUpdatePlatform.linux)?.name,
        endsWith('.AppImage'),
      );
    });
  });

  test('normalizes only valid SHA-256 release digests', () {
    final String hex = List<String>.filled(64, 'A').join();
    expect(normalizeSha256Digest('sha256:$hex'), hex.toLowerCase());
    expect(normalizeSha256Digest(hex), isNull);
    expect(normalizeSha256Digest('sha256:1234'), isNull);
  });
}
