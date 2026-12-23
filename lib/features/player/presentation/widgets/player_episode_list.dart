import 'package:flutter/material.dart';

import '../../../../app/localization/app_localizations.dart';
import '../../../../core/widgets/episode_ranges.dart';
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
      return _season(seasons.single);
    }
    return Column(
      children: <Widget>[
        for (final Season season in seasons)
          ExpansionTile(
            initiallyExpanded: season.episodes.any(
              (Episode episode) => episode.id == currentId,
            ),
            title: Text(context.t(context.l10n.numbered(season.title))),
            children: <Widget>[_season(season)],
          ),
      ],
    );
  }

  Widget _season(Season season) => _SeasonEpisodes(
    episodes: season.episodes,
    currentId: currentId,
    onSelect: onSelect,
  );
}

class _SeasonEpisodes extends StatefulWidget {
  const _SeasonEpisodes({
    required this.episodes,
    required this.currentId,
    required this.onSelect,
  });

  final List<Episode> episodes;
  final String? currentId;
  final ValueChanged<String>? onSelect;

  @override
  State<_SeasonEpisodes> createState() => _SeasonEpisodesState();
}

class _SeasonEpisodesState extends State<_SeasonEpisodes> {
  int? _page;

  @override
  Widget build(BuildContext context) {
    final List<Episode> episodes = widget.episodes;
    final int page = episodePage(
      count: episodes.length,
      current: episodes.indexWhere(
        (Episode episode) => episode.id == widget.currentId,
      ),
      chosen: _page,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (episodes.length > episodePageSize)
          EpisodeRangeBar(
            count: episodes.length,
            page: page,
            labelAt: (int index) => '${episodes[index].number}',
            onChanged: (int value) => setState(() => _page = value),
          ),
        for (final Episode episode
            in episodes.skip(page * episodePageSize).take(episodePageSize))
          _tile(context, episode),
      ],
    );
  }

  Widget _tile(BuildContext context, Episode episode) {
    final bool current = episode.id == widget.currentId;
    final ValueChanged<String>? onSelect = widget.onSelect;
    return ListTile(
      selected: current,
      leading: CircleAvatar(child: Text(episode.number.toString())),
      title: Text(context.l10n.numbered(episode.title)),
      subtitle: episode.progress > Duration.zero
          ? Text(
              context.tf('Progress {minutes} min', <String, Object?>{
                'minutes': episode.progress.inMinutes,
              }),
            )
          : null,
      trailing: current ? const Icon(Icons.play_arrow_rounded) : null,
      onTap: onSelect == null || current ? null : () => onSelect(episode.id),
    );
  }
}
