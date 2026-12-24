/// A TV or a streaming stick that takes videos from other devices.
class CastDevice {
  const CastDevice({
    required this.id,
    required this.name,
    required this.host,
    this.model = '',
    this.port = 8009,
    this.hasVideo = true,
  });

  /// Reads what a device says about itself on the network.
  factory CastDevice.fromRecord({
    required String instance,
    required String host,
    required int port,
    required Map<String, String> details,
  }) {
    final int? abilities = int.tryParse(details['ca'] ?? '');
    final String name = (details['fn'] ?? '').trim();
    return CastDevice(
      id: details['id'] ?? instance,
      name: name.isEmpty ? instance : name,
      model: (details['md'] ?? '').trim(),
      host: host,
      port: port,
      // The first bit stands for a picture. Speakers and groups lack it.
      hasVideo: abilities == null || abilities & 1 != 0,
    );
  }

  final String id;
  final String name;
  final String model;
  final String host;
  final int port;
  final bool hasVideo;

  @override
  bool operator ==(Object other) =>
      other is CastDevice &&
      id == other.id &&
      name == other.name &&
      model == other.model &&
      host == other.host &&
      port == other.port &&
      hasVideo == other.hasVideo;

  @override
  int get hashCode => Object.hash(id, name, model, host, port, hasVideo);
}
