/// ENet bandwidth limits for an endpoint, in bytes per second.
///
/// [outgoing] caps this endpoint's total upload across all of its
/// connections. Above it, ENet drops outgoing unreliable messages and limits
/// how much reliable data is in flight, so reliable messages arrive more
/// slowly but still arrive.
///
/// [incoming] is advertised to the remote side. A host divides it among its
/// connected clients, and each remote sends at most its share.
final class EnetBandwidth {
  /// Creates bandwidth limits; null means unlimited.
  ///
  /// Limits must be 1..4294967295 bytes per second. Transports throw an
  /// [ArgumentError] for other values.
  const EnetBandwidth({this.incoming, this.outgoing});

  /// No limit in either direction, ENet's default.
  static const unlimited = EnetBandwidth();

  /// The most this endpoint asks remotes to send, or null for no limit.
  final int? incoming;

  /// The most this endpoint sends, or null for no limit.
  final int? outgoing;

  @override
  bool operator ==(Object other) =>
      other is EnetBandwidth &&
      other.incoming == incoming &&
      other.outgoing == outgoing;

  @override
  int get hashCode => Object.hash(incoming, outgoing);

  @override
  String toString() =>
      'EnetBandwidth(incoming: $incoming, outgoing: $outgoing)';
}
