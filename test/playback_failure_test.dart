import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/addons/data/addon_media_session.dart';
import 'package:mirushin/features/addons/protocol/addon_urls.dart';
import 'package:mirushin/features/player/domain/playback_failure.dart';

void main() {
  test(
    'decoder startup issues permit backend fallback without a source refresh',
    () {
      for (final issue in DecoderStartupFailure.values) {
        final failure = PlaybackFailure.classify(issue);
        expect(failure, PlaybackFailure.decoder);
        expect(failure.stop || failure.refresh, false);
      }
    },
  );
  test('typed origin refusals win over decoder strings and URL components', () {
    expect(
      PlaybackFailure.classify(const AddonException('decoder', status: 403)),
      PlaybackFailure.expired,
    );
    expect(
      PlaybackFailure.classify(
        'decoder failed https://example.org/movie/403/hls',
      ),
      PlaybackFailure.decoder,
    );
    expect(PlaybackFailure.classify('HTTP/2 404'), PlaybackFailure.missing);
    expect(
      PlaybackFailure.classify('hardware decoder'),
      PlaybackFailure.hardware,
    );
    expect(
      PlaybackFailure.classify('unsupported codec'),
      PlaybackFailure.codec,
    );
    expect(PlaybackFailure.classify('demux failed'), PlaybackFailure.container);
    expect(
      PlaybackFailure.classify(
        DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.connectionTimeout,
        ),
      ),
      PlaybackFailure.offline,
    );
  });
  test(
    'explicit cancellation, policy, throttle and unavailable swarms do not retry',
    () {
      for (final cause in [
        DioException(
          requestOptions: RequestOptions(),
          type: DioExceptionType.cancel,
        ),
        const AddonLocalPermissionRequired(),
        const AddonException('busy', status: 429),
        ...TorrentFailure.values,
      ]) {
        final failure = PlaybackFailure.classify(cause);
        expect(failure.stop, isTrue);
        expect(failure.refresh, isFalse);
      }
    },
  );
}
