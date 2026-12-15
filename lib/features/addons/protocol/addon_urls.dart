class AddonException implements Exception {
  const AddonException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

class AddonLocalPermissionRequired extends AddonException {
  const AddonLocalPermissionRequired()
    : super('This addon needs permission to use the local network.');
}

bool isStremioInstallInput(String input) {
  final uri = Uri.tryParse(input.trim());
  return uri?.scheme.toLowerCase() == 'stremio' ||
      uri?.path.endsWith('/manifest.json') == true;
}

bool isLocalAddonHost(String host) {
  final String name = host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (name.contains(':')) {
    return name == '::1' ||
        name.startsWith('fc') ||
        name.startsWith('fd') ||
        name.startsWith('fe8') ||
        name.startsWith('fe9') ||
        name.startsWith('fea') ||
        name.startsWith('feb');
  }
  final List<String> parts = name.split('.');
  final List<int?> octets = parts.map(int.tryParse).toList();
  if (octets.length == 4 &&
      octets.every((int? n) => n != null && n >= 0 && n <= 255)) {
    return octets[0] == 10 ||
        octets[0] == 127 ||
        (octets[0] == 172 && octets[1]! >= 16 && octets[1]! <= 31) ||
        (octets[0] == 192 && octets[1] == 168);
  }
  return name == 'localhost' ||
      name.endsWith('.localhost') ||
      name.endsWith('.local') ||
      !name.contains('.');
}

Uri addonHttpUri(String raw) {
  final Uri? uri = Uri.tryParse(raw);
  if (raw.length > 8192 ||
      raw.contains(RegExp(r'[\u0000-\u0020\u007f\\]')) ||
      uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.authority.contains('@') ||
      uri.hasFragment ||
      uri.port == 0 ||
      uri.port > 65535) {
    throw const AddonException('Enter a valid HTTP or HTTPS URL.');
  }
  return uri;
}

Uri addonManifestUri(String input) {
  String raw = input.trim();
  if (raw.toLowerCase().startsWith('stremio://')) {
    final Uri? link = Uri.tryParse(raw);
    if (link == null) {
      throw const AddonException('Invalid Stremio install link.');
    }
    final String scheme = isLocalAddonHost(link.host) ? 'http' : 'https';
    raw = '$scheme:${raw.substring('stremio:'.length)}';
  }
  final Uri uri = addonHttpUri(raw);
  if (!uri.path.endsWith('/manifest.json')) {
    throw const AddonException('Enter the addon URL ending in /manifest.json.');
  }
  return uri;
}

Uri addonEndpoint(Uri manifest, String path) {
  final String cleanPath = manifest.path.substring(
    0,
    manifest.path.length - 'manifest.json'.length,
  );
  return manifest.replace(path: '$cleanPath$path');
}

Uri addonConfigureUri(Uri manifest) => addonEndpoint(manifest, 'configure');

bool safeAddonRouteValue(String value) =>
    value.isNotEmpty &&
    value.length <= 512 &&
    value != '.' &&
    value != '..' &&
    !value.contains(RegExp(r'[\u0000-\u001f\u007f]'));

String addonRouteValue(String value) {
  if (!safeAddonRouteValue(value)) {
    throw const AddonException('Addon resource identifier is invalid.');
  }
  return Uri.encodeComponent(value);
}

/// Local input only. Syntax checks do not establish confidentiality or
/// routability. Native transport must still validate resolved destinations.
bool canMatchAddonAddress(String input) {
  if (input.length > 512 ||
      !RegExp(
        r'^https://(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}(?:/[A-Za-z0-9_-][A-Za-z0-9._~-]{0,95})*/manifest\.json$',
      ).hasMatch(input)) {
    return false;
  }
  final url = Uri.tryParse(input);
  return url != null &&
      url.toString() == input &&
      url.host.length <= 253 &&
      !isLocalAddonHost(url.host) &&
      !RegExp(
        r'\.(?:internal|invalid|test|onion|home|arpa)$',
      ).hasMatch(url.host);
}
