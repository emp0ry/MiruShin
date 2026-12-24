enum TvKind { chromecast, airPlay }

/// Something around that can show the video.
class TvDevice {
  const TvDevice({
    required this.id,
    required this.name,
    required this.kind,
    this.model = '',
  });

  final String id;
  final String name;
  final String model;
  final TvKind kind;

  @override
  bool operator ==(Object other) =>
      other is TvDevice &&
      id == other.id &&
      name == other.name &&
      model == other.model &&
      kind == other.kind;

  @override
  int get hashCode => Object.hash(id, name, model, kind);
}
