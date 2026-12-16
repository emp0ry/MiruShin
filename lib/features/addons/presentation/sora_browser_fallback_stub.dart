import 'package:flutter/widgets.dart';

import '../../../shared/models/media_item.dart';
import '../domain/sora_models.dart';

Widget soraBrowserFallback(
  MediaItem item,
  SoraSearchResult source,
  SoraEpisode episode,
) => const SizedBox.shrink();
