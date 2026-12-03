import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/models/calendar_item.dart';
import '../../metadata/application/metadata_providers.dart';

typedef CalendarRange = ({DateTime from, DateTime to});

final calendarItemsProvider = FutureProvider.autoDispose.family<List<CalendarItem>, CalendarRange>((ref,range) async {
  final catalog = ref.watch(activeCatalogRepositoryProvider);
  if (catalog == null) return [];
  return catalog.calendar(from:range.from,to:range.to);
});
