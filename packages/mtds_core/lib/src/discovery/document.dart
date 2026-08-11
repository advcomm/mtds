import 'package:meta/meta.dart';

import '../protocol/v2/version.dart';

/// A single MTDS server entry from discovery.
@immutable
class MtdsServerEndpoint {
  const MtdsServerEndpoint({
    required this.id,
    required this.url,
    this.transports = const [],
  });

  factory MtdsServerEndpoint.fromJson(
    Map<String, Object?> json, {
    int documentVersion = 1,
  }) {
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

    final transports = _parseTransports(json['transports'], documentVersion);

    return MtdsServerEndpoint(
      id: id,
      url: parsed,
      transports: transports,
    );
  }

  final String id;
  final Uri url;

  /// Optional advertised transports (V2). Empty means unspecified (V1 defaults).
  final List<String> transports;

  bool supportsTransport(String transportId) {
    if (transports.isEmpty) {
      // Unspecified: assume WebSocket V1 for ws/wss, HTTP V2 for https.
      if (transportId == kMtdsTransportWebSocketV1) {
        return url.scheme == 'ws' ||
            url.scheme == 'wss' ||
            url.scheme == 'http' ||
            url.scheme == 'https';
      }
      if (transportId == kMtdsTransportHttp3V2 ||
          transportId == kMtdsTransportHttp2V2) {
        return url.scheme == 'https' || url.scheme == 'http';
      }
      return false;
    }
    return transports.contains(transportId);
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'url': url.toString(),
        if (transports.isNotEmpty) 'transports': transports,
      };

  static List<String> _parseTransports(Object? raw, int documentVersion) {
    if (raw == null) return const [];
    if (raw is! List) {
      throw const FormatException('server.transports must be an array');
    }
    if (documentVersion < kMtdsProtocolVersionV2 && raw.isNotEmpty) {
      // V1 docs ignore unknown fields historically; accept but ignore.
      return const [];
    }
    final out = <String>[];
    for (final entry in raw) {
      if (entry is! String || entry.isEmpty) {
        throw const FormatException(
          'server.transports entries must be non-empty strings',
        );
      }
      out.add(entry);
    }
    return List.unmodifiable(out);
  }
}

/// Discovery document (/.well-known/mtds_server.json).
///
/// Array order is protocol-significant — do not locally sort [servers].
///
/// [version] may be `1` (WebSocket V1) or `2` (HTTP session V2 + optional transports).
@immutable
class MtdsDiscoveryDocument {
  const MtdsDiscoveryDocument({
    required this.version,
    required this.epoch,
    required this.refreshAfterSeconds,
    required this.servers,
    this.fetchedAt,
    this.protocolVersions = const [2],
    this.preferredProtocol,
    this.clusterEpoch,
  });

  factory MtdsDiscoveryDocument.fromJson(
    Map<String, Object?> json, {
    DateTime? fetchedAt,
  }) {
    final version = json['version'];
    final epoch = json['epoch'];
    final refresh = json['refreshAfterSeconds'];
    final serversRaw = json['servers'];

    if (version is! num) {
      throw FormatException('discovery.version must be a number, got $version');
    }
    final versionInt = version.toInt();
    if (versionInt != 1 && versionInt != kMtdsProtocolVersionV2) {
      throw FormatException(
        'discovery.version must be 1 or $kMtdsProtocolVersionV2, got $version',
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
        documentVersion: versionInt,
      );
      if (!seenIds.add(server.id)) {
        throw FormatException('duplicate server id: ${server.id}');
      }
      servers.add(server);
    }

    final protocolVersions = <int>[];
    final pv = json['protocolVersions'];
    if (pv is List) {
      for (final e in pv) {
        if (e is num) protocolVersions.add(e.toInt());
      }
    }

    return MtdsDiscoveryDocument(
      version: versionInt,
      epoch: epoch.toInt(),
      refreshAfterSeconds: refresh.toInt(),
      servers: List.unmodifiable(servers),
      fetchedAt: fetchedAt,
      protocolVersions: protocolVersions.isEmpty
          ? (versionInt >= 2 ? const [2, 3] : const [1])
          : List.unmodifiable(protocolVersions),
      preferredProtocol: (json['preferredProtocol'] as num?)?.toInt(),
      clusterEpoch: (json['clusterEpoch'] as num?)?.toInt() ?? epoch.toInt(),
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
  final List<int> protocolVersions;
  final int? preferredProtocol;
  /// Discovery/cluster epoch (defaults to [epoch]); distinct from tenant generation.
  final int? clusterEpoch;

  Duration get refreshAfter => Duration(seconds: refreshAfterSeconds);

  bool get isV2 => version == kMtdsProtocolVersionV2;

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
      protocolVersions: protocolVersions,
      preferredProtocol: preferredProtocol,
      clusterEpoch: clusterEpoch,
    );
  }

  Map<String, Object?> toJson() => {
        'version': version,
        'epoch': epoch,
        'refreshAfterSeconds': refreshAfterSeconds,
        'servers': servers.map((s) => s.toJson()).toList(),
        if (protocolVersions.isNotEmpty) 'protocolVersions': protocolVersions,
        if (preferredProtocol != null) 'preferredProtocol': preferredProtocol,
        if (clusterEpoch != null) 'clusterEpoch': clusterEpoch,
      };
}
