import 'package:meta/meta.dart';

/// A single MTDS server entry from discovery.
@immutable
class MtdsServerEndpoint {
  const MtdsServerEndpoint({
    required this.id,
    required this.url,
  });

  factory MtdsServerEndpoint.fromJson(Map<String, Object?> json) {
    final id = json['id'];
    final url = json['url'];
    if (id is! String || id.isEmpty) {
      throw const FormatException('server.id must be a non-empty string');
    }
    if (url is! String || url.isEmpty) {
      throw const FormatException('server.url must be a non-empty string');
    }
    final parsed = Uri.tryParse(url);
    if (parsed == null || !(parsed.hasScheme && parsed.hasAuthority)) {
      throw FormatException('server.url is not a valid URI: $url');
    }
    if (parsed.scheme != 'ws' &&
        parsed.scheme != 'wss' &&
        parsed.scheme != 'http' &&
        parsed.scheme != 'https') {
      throw FormatException('server.url has unsupported scheme: ${parsed.scheme}');
    }
    return MtdsServerEndpoint(id: id, url: parsed);
  }

  final String id;
  final Uri url;

  Map<String, Object?> toJson() => {
        'id': id,
        'url': url.toString(),
      };
}

/// Discovery document (/.well-known/mtds_server.json).
///
/// Array order is protocol-significant — do not locally sort [servers].
@immutable
class MtdsDiscoveryDocument {
  const MtdsDiscoveryDocument({
    required this.version,
    required this.epoch,
    required this.refreshAfterSeconds,
    required this.servers,
    this.fetchedAt,
  });

  factory MtdsDiscoveryDocument.fromJson(
    Map<String, Object?> json, {
    DateTime? fetchedAt,
  }) {
    final version = json['version'];
    final epoch = json['epoch'];
    final refresh = json['refreshAfterSeconds'];
    final serversRaw = json['servers'];

    if (version is! num || version.toInt() != 1) {
      throw FormatException(
        'discovery.version must be 1, got $version',
      );
    }
    if (epoch is! num) {
      throw const FormatException('discovery.epoch must be a number');
    }
    if (refresh is! num || refresh.toInt() <= 0) {
      throw const FormatException(
        'discovery.refreshAfterSeconds must be a positive number',
      );
    }
    if (serversRaw is! List || serversRaw.isEmpty) {
      throw const FormatException(
        'discovery.servers must be a non-empty array',
      );
    }

    final servers = <MtdsServerEndpoint>[];
    final seenIds = <String>{};
    for (final entry in serversRaw) {
      if (entry is! Map) {
        throw const FormatException('discovery.servers entries must be objects');
      }
      final server = MtdsServerEndpoint.fromJson(
        Map<String, Object?>.from(entry),
      );
      if (!seenIds.add(server.id)) {
        throw FormatException('duplicate server id: ${server.id}');
      }
      servers.add(server);
    }

    return MtdsDiscoveryDocument(
      version: version.toInt(),
      epoch: epoch.toInt(),
      refreshAfterSeconds: refresh.toInt(),
      servers: List.unmodifiable(servers),
      fetchedAt: fetchedAt,
    );
  }

  static MtdsDiscoveryDocument parse(
    Object? raw, {
    DateTime? fetchedAt,
  }) {
    if (raw is! Map) {
      throw const FormatException('discovery document must be a JSON object');
    }
    return MtdsDiscoveryDocument.fromJson(
      Map<String, Object?>.from(raw),
      fetchedAt: fetchedAt,
    );
  }

  final int version;
  final int epoch;
  final int refreshAfterSeconds;
  final List<MtdsServerEndpoint> servers;
  final DateTime? fetchedAt;

  Duration get refreshAfter => Duration(seconds: refreshAfterSeconds);

  bool get isExpired {
    if (fetchedAt == null) return false;
    return DateTime.now().isAfter(fetchedAt!.add(refreshAfter));
  }

  MtdsDiscoveryDocument copyWithFetchedAt(DateTime at) {
    return MtdsDiscoveryDocument(
      version: version,
      epoch: epoch,
      refreshAfterSeconds: refreshAfterSeconds,
      servers: servers,
      fetchedAt: at,
    );
  }

  Map<String, Object?> toJson() => {
        'version': version,
        'epoch': epoch,
        'refreshAfterSeconds': refreshAfterSeconds,
        'servers': servers.map((s) => s.toJson()).toList(),
      };
}
