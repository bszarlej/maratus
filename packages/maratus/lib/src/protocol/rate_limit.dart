/// What a host does with a message that a client sends over a [RateLimit].
enum RateLimitAction {
  /// Ignore the message, and report it on the host with an `RpcRejected` or
  /// `StateRejected` event. The client stays connected.
  drop('drop'),

  /// Disconnect the client with `DisconnectReason.rateLimited`, which the
  /// client also reports as its disconnect reason.
  disconnect('disconnect');

  const RateLimitAction(this.code);

  /// The stable code included in the application's schema fingerprint.
  final String code;
}

/// How often the host accepts a kind of message from each client: [count]
/// messages per [period] on average, with bursts of up to [burst] messages.
///
/// Each client has its own allowance of [burst] messages, which every
/// message spends one of and which refills at [count] per [period], never
/// beyond [burst]. A message that arrives with nothing left to spend is over
/// the limit, and the host applies [action] to it. Messages that the host
/// drops spend nothing.
///
/// For example, `RateLimit(10, Duration(seconds: 1), burst: 20)` lets a
/// client send 20 messages at once, and then 10 every second.
final class RateLimit {
  /// Allows [count] messages per [period] on average, with bursts of up to
  /// [burst] messages, by default [count], and applies [action] to the
  /// messages over the limit.
  ///
  /// Schema registration throws an [ArgumentError] unless [count], [period],
  /// and [burst] are positive.
  const RateLimit(
    this.count,
    this.period, {
    int? burst,
    this.action = RateLimitAction.drop,
  }) : burst = burst ?? count;

  /// How many messages the allowance regains per [period].
  final int count;

  /// The time in which the allowance regains [count] messages.
  final Duration period;

  /// The most messages that a client can send at once, after sending none
  /// for long enough.
  final int burst;

  /// What the host does with a message over this limit.
  final RateLimitAction action;

  @override
  String toString() =>
      'RateLimit($count per $period, burst: $burst, ${action.name})';
}

/// The limits that a host applies to the messages of each client across the
/// schema, in addition to the [RateLimit] of each RPC.
final class ClientRateLimits {
  /// Limits the [rpcs] of each client, all together, and the state messages
  /// that it sends [statePerEntity].
  const ClientRateLimits({this.rpcs, this.statePerEntity});

  /// The limit on every RPC call that a client sends, whichever its method,
  /// or `null` for none.
  final RateLimit? rpcs;

  /// The limit on the state messages that a client sends for each entity,
  /// with the fields that it writes as the entity's owner or authority, or
  /// `null` for none.
  ///
  /// A client sends one state message per capture for each delivery mode
  /// and channel among the changed fields that it writes, or more if a
  /// message would exceed the transport's size limit. Counting per entity
  /// keeps the limit independent of how many entities the host gives the
  /// client to write. Messages for entities that the host does not know
  /// share one allowance.
  final RateLimit? statePerEntity;
}
