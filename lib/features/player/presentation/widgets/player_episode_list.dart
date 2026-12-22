import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../domain/player_models.dart';

/// Episodes of the title being played. Seasons fold only when there are
/// several of them. A single season is a plain list.
class PlayerEpisodeList extends StatelessWidget {
  const PlayerEpisodeList({
    required this.seasons,
    this.currentId,
    this.onSelect,
    super.key,
  });

  final List<Season> seasons;
  final String? currentId;
  final ValueChanged<String>? onSelect;

  @override
  Widget build(BuildContext context) {
    if (seasons.isEmpty) {
      return ListTile(title: Text(context.t('No episode data was provided.')));
    }
    if (seasons.length == 1) {
      return Column(children: _episodes(context, seasons.single));
    }
    return Column(
      children: <Widget>[
        for (final Season season in seasons)
          ExpansionTile(
            initiallyExpanded: season.episodes.any(
              (Episode episode) => episode.id == currentId,
            ),
            title: Text(context.t(context.l10n.numbered(season.title))),
            children: _episodes(context, season),
          ),
      ],
    );
  }

  List<Widget> _episodes(BuildContext context, Season season) => <Widget>[
    for (final Episode episode in season.episodes)
      ListTile(
        selected: episode.id == currentId,
        leading: CircleAvatar(child: Text(episode.number.toString())),
        title: Text(context.l10n.numbered(episode.title)),
        subtitle: episode.progress > Duration.zero
            ? Text(
                context.tf('Progress {minutes} min', <String, Object?>{
                  'minutes': episode.progress.inMinutes,
                }),
              )
            : null,
        trailing: episode.id == currentId
            ? const Icon(Icons.play_arrow_rounded)
            : null,
        onTap: onSelect == null || episode.id == currentId
            ? null
            : () => onSelect!(episode.id),
      ),
  ];
}
