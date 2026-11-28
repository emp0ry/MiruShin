import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mirushin/features/library/application/library_refresh_controller.dart';
import 'package:mirushin/features/tracking/application/tracker_sync_coordinator.dart';

void main() {
  test('pull after active lists loaded queues a new request', () async {
    var now = DateTime.utc(2026);
    final priority = Completer<void>();
    final full = Completer<void>();
    final calls = <(String, bool)>[];
    final refresh = LibraryRefreshController((kind, force, showPriority) async {
      calls.add((kind, force));
      await priority.future;
      showPriority();
      await full.future;
      return const TrackerLibrarySnapshot(folders: [], fromCache: false);
    }, now: () => now);
    final startup = refresh.refreshInBackground('anime', force: true);
    final first = refresh.refresh('anime');
    final next = refresh.refresh('anime');
    expect(identical(first, next), isTrue);
    priority.complete();
    expect(await first.priorityReady, isTrue);
    expect(await first.waitForForeground(), isTrue);
    expect(full.isCompleted, isFalse);
    final fresh = refresh.refresh('anime');
    expect(identical(fresh, first), isFalse);
    expect(identical(fresh, refresh.refresh('anime')), isTrue);
    expect(calls, [('anime', true)]);
    full.complete();
    await startup;
    expect(await first.result, isNull);
    expect(await fresh.result, isNull);
    await refresh.refreshInBackground('anime', force: false);
    expect(calls, [('anime', true), ('anime', true)]);
    await refresh.refreshInBackground('manga', force: false);
    expect(calls.last, ('manga', false));
    now = now.add(const Duration(minutes: 1));
    await refresh.refreshInBackground('anime', force: false);
    expect(calls.length, 4);
    await refresh.refresh('anime').result;
    expect(calls.length, 5);
  });

  test(
    'failed reads release the refresh and never mark cached data as fresh',
    () async {
      var calls = 0;
      final refresh = LibraryRefreshController((_, _, _) async {
        calls++;
        return const TrackerLibrarySnapshot(
          folders: [],
          fromCache: true,
          refreshIssue: TrackerLibraryRefreshIssue.authentication,
        );
      });
      for (var i = 0; i < 2; i++) {
        expect(
          await refresh.refresh('anime').result,
          TrackerLibraryRefreshIssue.authentication,
        );
      }
      expect(calls, 2);
    },
  );

  testWidgets('UI timeout keeps one queued read and accepts its late result', (
    tester,
  ) async {
    var calls = 0;
    final gate = Completer<TrackerLibrarySnapshot>();
    final refresh = LibraryRefreshController((_, _, _) {
      calls++;
      return gate.future;
    }, now: tester.binding.clock.now);
    final first = refresh.refresh('anime');
    expect(identical(first, refresh.refresh('anime')), isTrue);
    final visibleWait = first.waitForForeground();
    await tester.pump(const Duration(seconds: 30));
    expect(await visibleWait, isFalse);

    final retry = refresh.refresh('anime');
    await tester.pump();
    expect(calls, 1, reason: 'Retry joins the existing queued source read');
    gate.complete(const TrackerLibrarySnapshot(folders: [], fromCache: false));
    await tester.pump();
    expect(await retry.result, isNull);
    await refresh.refreshInBackground('anime', force: false);
    expect(calls, 1, reason: 'A late successful result is still fresh');
    await refresh.refresh('anime').result;
    expect(
      calls,
      2,
      reason: 'Manual refresh can start after the read finishes',
    );
  });

  testWidgets('late failure after timeout releases work for the next attempt', (
    tester,
  ) async {
    var calls = 0;
    final gate = Completer<TrackerLibrarySnapshot>();
    final refresh = LibraryRefreshController((_, _, _) {
      calls++;
      return calls == 1
          ? gate.future
          : Future.value(
              const TrackerLibrarySnapshot(folders: [], fromCache: false),
            );
    });
    final stalled = refresh.refresh('anime').waitForForeground();
    await tester.pump(const Duration(seconds: 30));
    expect(await stalled, isFalse);
    gate.completeError(StateError('late source failure'));
    await tester.pump();
    await refresh.refresh('anime').result;
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });
}
