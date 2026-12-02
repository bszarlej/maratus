part of 'multiplayer_session.dart';

/// The allowance of one connection under a [RateLimit], counted in
/// microsecond-messages: each message costs the limit's period in
/// microseconds, and each microsecond earns the limit's count, so the
/// arithmetic stays exact.
final class _Allowance {
  _Allowance(this.limit, this._updatedAt)
    : _period = limit.period.inMicroseconds,
      _capacity = limit.burst * limit.period.inMicroseconds,
      _value = limit.burst * limit.period.inMicroseconds;

  final RateLimit limit;
  final int _period;
  final int _capacity;
  int _value;
  Duration _updatedAt;

  /// Refills the allowance until [now] and tells whether it covers one
  /// more message.
  bool covers(Duration now) {
    final elapsed = (now - _updatedAt).inMicroseconds;
    if (elapsed > 0) {
      _updatedAt = now;
      final count = limit.count;
      final missing = _capacity - _value;
      // Comparing first keeps the product below the capacity.
      _value = elapsed >= (missing + count - 1) ~/ count
          ? _capacity
          : _value + elapsed * count;
    }
    return _value >= _period;
  }

  void spend() => _value -= _period;
}

/// The allowances of the messages sent over one connection: on a host,
/// those it receives from a client, and on a client, those it sends to the
/// host.
final class _RateLimits {
  final _rpcs = <RpcId, _Allowance>{};
  _Allowance? _allRpcs;

  /// Removed entities release their allowance with the entity itself.
  final _states = Expando<_Allowance>();
  _Allowance? _unknownStates;

  /// Spends an allowance for a call of [rpc] at [now], unless the call
  /// exceeds a limit, and then returns the action of that limit, preferring
  /// [RateLimitAction.disconnect].
  RateLimitAction? spendRpc(
    Rpc<Object?> rpc,
    ClientRateLimits limits,
    Duration now,
  ) => _spend([
    if (rpc.rateLimit case final limit?)
      _rpcs[rpc.id] ??= _Allowance(limit, now),
    if (limits.rpcs case final limit?) _allRpcs ??= _Allowance(limit, now),
  ], now);

  /// Spends an allowance for a state message for [entity] at [now], or for
  /// an entity unknown to the host if `null`, unless the message exceeds
  /// the limit, and then returns the action of the limit.
  RateLimitAction? spendState(
    NetworkEntity? entity,
    ClientRateLimits limits,
    Duration now,
  ) {
    final limit = limits.statePerEntity;
    if (limit == null) return null;
    return _spend([
      entity == null
          ? _unknownStates ??= _Allowance(limit, now)
          : _states[entity] ??= _Allowance(limit, now),
    ], now);
  }

  static RateLimitAction? _spend(List<_Allowance> allowances, Duration now) {
    RateLimitAction? exceeded;
    for (final allowance in allowances) {
      if (allowance.covers(now) || exceeded == RateLimitAction.disconnect) {
        continue;
      }
      exceeded = allowance.limit.action;
    }
    if (exceeded == null) {
      for (final allowance in allowances) {
        allowance.spend();
      }
    }
    return exceeded;
  }
}
