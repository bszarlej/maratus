/// ENet's packet throttle for outgoing unreliable messages on each connection.
///
/// ENet tracks a send probability, from zero to [scale], for each connection.
/// It measures round-trip times over each [interval] and compares each new
/// sample with the lowest one from the previous interval. A faster round trip
/// raises the probability by [acceleration]. A sample slower than the previous
/// lowest plus twice its variance lowers the probability by [deceleration]. In
/// both cases, the change is a fraction of [scale]. Unreliable messages are
/// dropped before sending with the remaining probability. Reliable messages are
/// never throttled.
///
/// The settings apply to this endpoint's outgoing traffic from the moment a
/// connection opens. They do not change the remote endpoint's settings, so a
/// host and its clients may use different values.
final class EnetThrottle {
  /// Creates throttle settings; the defaults match ENet's own.
  ///
  /// [interval] must be 1 ms to 2^32 - 1 ms, in whole milliseconds.
  /// [acceleration] and [deceleration] must be 0..[scale]. Transports throw
  /// an [ArgumentError] for other values.
  const EnetThrottle({
    this.interval = const Duration(seconds: 5),
    this.acceleration = 2,
    this.deceleration = 2,
  });

  /// Never drops unreliable messages because of round-trip times.
  static const disabled = EnetThrottle(deceleration: 0);

  /// The fixed point that represents full send probability.
  static const scale = 32;

  /// How long ENet measures round-trip times before comparing samples
  /// against a new baseline.
  final Duration interval;

  /// How much the send probability increases after a faster round trip.
  final int acceleration;

  /// How much the send probability decreases after a slower round trip.
  final int deceleration;

  @override
  bool operator ==(Object other) =>
      other is EnetThrottle &&
      other.interval == interval &&
      other.acceleration == acceleration &&
      other.deceleration == deceleration;

  @override
  int get hashCode => Object.hash(interval, acceleration, deceleration);

  @override
  String toString() =>
      'EnetThrottle(interval: $interval, acceleration: $acceleration, '
      'deceleration: $deceleration)';
}
