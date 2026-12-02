part of 'multiplayer_session.dart';

/// The host's time as a peer knows it, the error of that, and the rate of
/// the host's clock relative to the peer's.
typedef _HostTime = ({Duration time, Duration error, double rate});

/// One reading of the host's clock: the host's time, read at some moment
/// within a round trip whose midpoint and half length are measured on the
/// local clock. All values are in microseconds.
typedef _ClockSample = ({double midpoint, double host, double halfRoundTrip});

/// A client's estimate of the host's monotonic clock, from the times that
/// the host reports in its welcome and in its answers to the client's pings.
///
/// Each reading bounds the host's time to within half its round trip. The
/// estimate follows the reading with the smallest bound, counting the
/// bound's growth with age, and advances at the rate of the host's clock
/// relative to the local one, which the recent readings give. A new
/// estimate does not replace the old one at once: the difference is
/// corrected over at least [_correctionTime], at no more than half the
/// estimated rate, so the estimate never jumps and never runs backwards.
final class _HostClock {
  /// The most readings kept.
  static const _window = 16;

  /// How much the bound of a reading grows per microsecond of its age, as
  /// the estimated rate may be off: a millisecond per second.
  static const _ageError = 1e-3;

  /// The shortest time over which a correction is spread, in microseconds.
  static const _correctionTime = 1e6;

  /// The fastest correction, as a fraction of the rate.
  static const _maxCorrection = 0.5;

  /// Added to the bound of a reading when weighing it, in microseconds, so
  /// that a reading with a round trip near zero does not outweigh the rest
  /// entirely.
  static const _weightFloor = 1000.0;

  /// The span of readings, in microseconds, below which the rate between
  /// the clocks is taken to be one.
  static const _minRateSpan = 1e5;

  /// The rates accepted; a clock outside them is broken.
  static const _minRate = 0.5;
  static const _maxRate = 2.0;

  final _samples = ListQueue<_ClockSample>();

  /// The estimate before corrections: [_host] at the local time [_local],
  /// advancing at [_rate], with the error [_error] at [_local].
  var _local = 0.0;
  var _host = 0.0;
  var _rate = 1.0;
  var _error = 0.0;

  /// The difference still being corrected: [_residual] at the local time
  /// [_correctedAt], shrinking to zero over [_correction] microseconds.
  var _residual = 0.0;
  var _correctedAt = 0.0;
  var _correction = 1.0;

  /// The latest estimate read, which later ones never fall below.
  var _last = 0.0;

  /// Forgets the host's clock.
  void clear() {
    _samples.clear();
    _rate = 1;
    _residual = 0;
    _last = 0;
  }

  /// Adds a reading: the host's clock showed [host] at a moment after
  /// [sentAt] and before [receivedAt], on the local clock.
  void add({
    required Duration sentAt,
    required Duration receivedAt,
    required Duration host,
  }) {
    final now = receivedAt.inMicroseconds.toDouble();
    final sent = sentAt.inMicroseconds.toDouble();
    final previous = _samples.isEmpty ? null : _estimate(now);
    _samples.add((
      midpoint: (sent + now) / 2,
      host: host.inMicroseconds.toDouble(),
      halfRoundTrip: (now - sent) / 2,
    ));
    if (_samples.length > _window) _samples.removeFirst();
    _rate = _estimateRate();
    _ClockSample? best;
    var bound = double.infinity;
    for (final sample in _samples) {
      final error = _bound(sample, now);
      if (error <= bound) {
        best = sample;
        bound = error;
      }
    }
    _local = best!.midpoint;
    _host = best.host;
    _error = best.halfRoundTrip * _rate;
    if (previous == null) {
      _residual = 0;
      return;
    }
    // Starting from the previous estimate keeps the estimate continuous.
    _residual = _target(now) - previous;
    _correctedAt = now;
    _correction = max(
      _correctionTime,
      _residual.abs() / (_maxCorrection * _rate),
    );
  }

  /// The host's time at the local time [now], its error, and the rate of
  /// the host's clock relative to the local one, or `null` before the first
  /// reading.
  ///
  /// [now] must not decrease between calls, nor precede the latest reading.
  _HostTime? read(Duration now) {
    if (_samples.isEmpty) return null;
    final local = now.inMicroseconds.toDouble();
    _last = max(_last, _estimate(local));
    return (
      time: Duration(microseconds: _last.round()),
      error: Duration(
        microseconds:
            (_error +
                    (local - _local).abs() * _ageError +
                    _remaining(local).abs())
                .round(),
      ),
      rate: _rate,
    );
  }

  /// The estimate before corrections at the local time [local].
  double _target(double local) => _host + _rate * (local - _local);

  /// The estimate at the local time [local], never negative.
  double _estimate(double local) => max(0, _target(local) - _remaining(local));

  /// The part of the correction still to be made at the local time [local].
  double _remaining(double local) =>
      _residual * max(0, 1 - (local - _correctedAt) / _correction);

  /// The bound of the error of [sample], projected to the local time [now].
  double _bound(_ClockSample sample, double now) =>
      sample.halfRoundTrip * _rate + (now - sample.midpoint).abs() * _ageError;

  /// The rate of the host's clock relative to the local one: the slope of
  /// a least-squares fit of the readings, each weighed by the inverse
  /// square of its bound.
  double _estimateRate() {
    if (_samples.length < 2 ||
        _samples.last.midpoint - _samples.first.midpoint < _minRateSpan) {
      return 1;
    }
    var weights = 0.0;
    var local = 0.0;
    var host = 0.0;
    for (final sample in _samples) {
      final weight = _weight(sample);
      weights += weight;
      local += weight * sample.midpoint;
      host += weight * sample.host;
    }
    local /= weights;
    host /= weights;
    var covariance = 0.0;
    var variance = 0.0;
    for (final sample in _samples) {
      final weight = _weight(sample);
      final dx = sample.midpoint - local;
      covariance += weight * dx * (sample.host - host);
      variance += weight * dx * dx;
    }
    if (variance <= 0) return 1;
    return (covariance / variance).clamp(_minRate, _maxRate);
  }

  static double _weight(_ClockSample sample) {
    final bound = sample.halfRoundTrip + _weightFloor;
    return 1 / (bound * bound);
  }
}
