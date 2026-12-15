import 'dart:io' show Directory, File, Platform;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import '../../app/app_routes.dart';
import '../../core/content/content_safety_policy.dart';
import '../../core/utils/serial_async_executor.dart';
import '../../shared/models/anilist_models.dart';
import 'airing_notification_scope.dart';

class AiringNotificationScheduler {
  AiringNotificationScheduler._();

  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static final _updates = SerialAsyncExecutor();
  static final _scheduled = <int, (DateTime, String, String)>{};

  static bool _initialized = false;
  static bool _channelsCreated = false;
  static bool _permissionsRequested = false;
  static bool _timeZonesInitialized = false;
  static bool _initializationFailureLogged = false;

  static bool get isSupported {
    if (kIsWeb) return false;
    return Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
  }

  static Future<void> syncAnimeList(
    List<AniListAnimeListFolder> folders, {
    required bool enabled,
    AiringNotificationScope scope = AiringNotificationScope.all,
    String titleLanguage = 'ENGLISH',
  }) => _updates
      .run(() async {
        if (!isSupported) return;
        if (!enabled) {
          await _cancelAll();
          return;
        }
        if (!await _ensureReady()) return;

        final now = DateTime.now();
        final pending = {
          for (final request in await _plugin.pendingNotificationRequests())
            request.id: request,
        };
        final desired = <int>{};
        var failed = false;
        final entries =
            folders
                .expand((folder) => folder.entries)
                // A notification may outlive the account, session and age
                // signal. Never put opt-in metadata on the lock screen.
                .where(
                  (entry) => const ContentSafetyPolicy(
                    showMature: false,
                  ).allowsRecommendation(entry.mediaItem),
                )
                .where((entry) => _shouldSchedule(entry, now, scope: scope))
                .toList()
              ..sort((a, b) => a.airingAt!.compareTo(b.airingAt!));
        // iOS retains a limited number of pending requests. Keep the soonest ones.
        final upcoming = Platform.isIOS ? entries.take(60) : entries;
        for (final entry in upcoming) {
          final media = MediaItemSnapshot.fromEntry(entry);
          final id = _notificationId(media.anilistId, entry.nextEpisode!);
          if (!desired.add(id)) continue;
          final signature = (entry.airingAt!, media.title, titleLanguage);
          if (_scheduled[id] == signature && pending.containsKey(id)) continue;
          try {
            await _scheduleEntry(entry, titleLanguage: titleLanguage);
            _scheduled[id] = signature;
          } on Object catch (error) {
            failed = true;
            debugPrint('Unable to schedule airing notification: $error');
          }
        }
        if (failed) return;
        for (final request in pending.values) {
          if (desired.contains(request.id) ||
              request.payload?.startsWith('/media/') != true) {
            continue;
          }
          await _plugin.cancel(id: request.id);
          _scheduled.remove(request.id);
        }
      })
      .catchError((Object error) {
        debugPrint('Could not reconcile airing notifications: $error');
      });

  static Future<void> cancelAll() => _updates.run(_cancelAll);

  static Future<void> _cancelAll() async {
    if (!isSupported || !await _ensureInitialized()) return;
    try {
      await _plugin.cancelAll();
      _scheduled.clear();
    } on Object catch (error) {
      debugPrint('Unable to clear airing notifications: $error');
    }
  }

  static bool _shouldSchedule(
    AniListAnimeListEntry entry,
    DateTime now, {
    required AiringNotificationScope scope,
  }) {
    final DateTime? airingAt = entry.airingAt;
    final int? nextEpisode = entry.nextEpisode;
    if (airingAt == null || nextEpisode == null) return false;
    if (!airingAt.isAfter(now.add(const Duration(minutes: 1)))) return false;
    return scope.includesStatus(entry.status);
  }

  static Future<void> _scheduleEntry(
    AniListAnimeListEntry entry, {
    String titleLanguage = 'ENGLISH',
  }) async {
    final DateTime airingAt = entry.airingAt!;
    final int episode = entry.nextEpisode!;
    final MediaItemSnapshot media = MediaItemSnapshot.fromEntry(entry);
    final String? imagePath = await _downloadPoster(
      media,
    ).timeout(const Duration(milliseconds: 500), onTimeout: () => null);
    final tz.TZDateTime scheduledDate = tz.TZDateTime.from(airingAt, tz.local);
    final String body = titleLanguage == 'RUSSIAN'
        ? 'Эпизод $episode уже доступен'
        : 'Episode $episode is now available';

    final NotificationDetails details = NotificationDetails(
      android: AndroidNotificationDetails(
        'airing_episode_channel',
        'Episode releases',
        channelDescription: 'Notifications when new anime episodes air',
        importance: Importance.high,
        priority: Priority.high,
        styleInformation: imagePath == null
            ? null
            : BigPictureStyleInformation(
                FilePathAndroidBitmap(imagePath),
                largeIcon: FilePathAndroidBitmap(imagePath),
                contentTitle: media.title,
                summaryText: body,
              ),
      ),
      iOS: DarwinNotificationDetails(
        attachments: imagePath == null
            ? null
            : <DarwinNotificationAttachment>[
                DarwinNotificationAttachment(imagePath),
              ],
      ),
      macOS: DarwinNotificationDetails(
        attachments: imagePath == null
            ? null
            : <DarwinNotificationAttachment>[
                DarwinNotificationAttachment(imagePath),
              ],
      ),
    );

    final int id = _notificationId(media.anilistId, episode);
    try {
      await _plugin.zonedSchedule(
        id: id,
        title: media.title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: details,
        payload: AppRoutes.mediaDetailsPath(media.routeId),
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
      );
    } catch (_) {
      await _plugin.zonedSchedule(
        id: id,
        title: media.title,
        body: body,
        scheduledDate: scheduledDate,
        notificationDetails: details,
        payload: AppRoutes.mediaDetailsPath(media.routeId),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
      );
    }
  }

  static Future<bool> _ensureReady() async {
    if (!await _ensureInitialized()) return false;
    _ensureTimeZones();
    await _ensurePermissions();
    await _ensureAndroidChannel();
    return true;
  }

  static Future<bool> _ensureInitialized() async {
    if (_initialized) return true;
    const DarwinInitializationSettings darwin = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    try {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@mipmap/ic_launcher'),
          iOS: darwin,
          macOS: darwin,
        ),
      );
      _initialized = true;
      _initializationFailureLogged = false;
      return true;
    } catch (error) {
      if (kDebugMode && !_initializationFailureLogged) {
        _initializationFailureLogged = true;
        debugPrint('Airing notifications are unavailable: $error');
      }
      return false;
    }
  }

  static void _ensureTimeZones() {
    if (_timeZonesInitialized) return;
    tz_data.initializeTimeZones();
    _timeZonesInitialized = true;
  }

  static Future<void> _ensurePermissions() async {
    if (_permissionsRequested) return;
    if (Platform.isIOS) {
      final IOSFlutterLocalNotificationsPlugin? ios = _plugin
          .resolvePlatformSpecificImplementation<
            IOSFlutterLocalNotificationsPlugin
          >();
      await ios?.requestPermissions(alert: true, badge: true, sound: true);
    } else if (Platform.isMacOS) {
      final MacOSFlutterLocalNotificationsPlugin? mac = _plugin
          .resolvePlatformSpecificImplementation<
            MacOSFlutterLocalNotificationsPlugin
          >();
      await mac?.requestPermissions(alert: true, badge: true, sound: true);
    } else if (Platform.isAndroid) {
      final AndroidFlutterLocalNotificationsPlugin? android = _plugin
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await android?.requestNotificationsPermission();
    }
    _permissionsRequested = true;
  }

  static Future<void> _ensureAndroidChannel() async {
    if (_channelsCreated || !Platform.isAndroid) return;
    final AndroidFlutterLocalNotificationsPlugin? android = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();
    await android?.createNotificationChannel(
      const AndroidNotificationChannel(
        'airing_episode_channel',
        'Episode releases',
        description: 'Notifications when new anime episodes air',
        importance: Importance.high,
      ),
    );
    _channelsCreated = true;
  }

  static Future<String?> _downloadPoster(MediaItemSnapshot media) async {
    final Uri? uri = Uri.tryParse(media.posterUrl);
    if (uri == null || !uri.hasScheme) return null;
    try {
      final Directory directory = await getTemporaryDirectory();
      final String fileName = _safeFileName(media.title, media.anilistId);
      final String filePath = p.join(directory.path, fileName);
      final File file = File(filePath);
      if (await file.exists()) return filePath;
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 2),
          receiveTimeout: const Duration(seconds: 2),
        ),
      );
      try {
        await dio.downloadUri(uri, filePath);
      } finally {
        dio.close();
      }
      return filePath;
    } catch (_) {
      return null;
    }
  }

  static String _safeFileName(String title, int mediaId) {
    final String cleaned = title
        .replaceAll(RegExp(r'[^\w\d]+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .toLowerCase();
    return 'airing_${mediaId}_$cleaned.jpg';
  }

  static int _notificationId(int mediaId, int episode) {
    return (((mediaId & 0x1fffff) * 1000) + (episode % 1000)) & 0x7fffffff;
  }
}

class MediaItemSnapshot {
  const MediaItemSnapshot({
    required this.anilistId,
    required this.routeId,
    required this.title,
    required this.posterUrl,
  });

  final int anilistId;
  final String routeId;
  final String title;
  final String posterUrl;

  factory MediaItemSnapshot.fromEntry(AniListAnimeListEntry entry) {
    final String? externalId = entry.mediaItem.externalIds['anilist'];
    final int anilistId =
        int.tryParse(externalId ?? '') ??
        int.tryParse(entry.mediaItem.id.split(':').last) ??
        entry.id;
    final String routeId = entry.mediaItem.id.startsWith('anilist')
        ? entry.mediaItem.id
        : 'anilist:$anilistId';
    return MediaItemSnapshot(
      anilistId: anilistId,
      routeId: routeId,
      title: entry.mediaItem.title,
      posterUrl: entry.mediaItem.posterUrl,
    );
  }
}
