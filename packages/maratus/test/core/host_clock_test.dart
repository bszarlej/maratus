import 'dart:async';

import 'package:maratus/maratus.dart';
import 'package:test/test.dart';

import '../protocol/protocol_test_utils.dart';

const _ms = Duration(milliseconds: 1);
const _second = Duration(seconds: 1);
const _frame = Duration(milliseconds: 16);

/// A clock that runs at [rate] times the speed of [_base], from [offset].
final class _DriftingClock implements MonotonicClock {
  _DriftingClock(this._base, {this.rate = 1, this.offset = Duration.zero});

  final ManualClock _base;
  final double rate;
  final Duration offset;

  @override
  Duration get now => offset + _base.now * rate;

  @override
  Timer schedule(Duration delay, void Function() callback) =>
      _base.schedule(delay * (1 / rate), callback);
}

/// A host and a client on a clock of its own, over an in-memory network
/// timed by the host's clock.
final class _Harness {
  _Harness({
    Duration latency = const Duration(milliseconds: 30),
    double rate = 1,
    Duration offset = const Duration(seconds: 7),
    Duration? pingInterval = _second,
  }) {
    network = InMemoryNetwork(clock: clock, latency: latency);
    host = _session(clock)..host(network.host());
    clientClock = _DriftingClock(clock, rate: rate, offset: offset);
    _join(pingInterval);
  }

  final clock = ManualClock();
  final schema = buildTestSchema();
  late final InMemoryNetwork network;
  late final MultiplayerSession host;
  late final _DriftingClock clientClock;
  late MultiplayerSession client;
  late InMemoryLink link;

  /// How many frames pass between the host's updates.
  var hostEvery = 1;
  var _frames = 0;

  /// The client's estimates of the host's time, one per frame.
  final estimates = <({Duration local, Duration estimate})>[];

  MultiplayerSession _session(
    MonotonicClock clock, {
    Duration? pingInterval = _second,
  }) {
    final session = MultiplayerSession(
      schema: schema,
      clock: clock,
      timeouts: pingInterval == null
          ? const SessionTimeouts(idle: null)
          : const SessionTimeouts(),
      pingInterval: pingInterval,
    );
    addTearDown(session.close);
    return session;
  }

  void _join(Duration? pingInterval) {
    final peer = network.connect();
    link = network.links.last;
    client = _session(clientClock, pingInterval: pingInterval)..join(peer);
  }

  /// Leaves and joins the host again with a new client session.
  void rejoin() {
    client.close();
    estimates.clear();
    _join(_second);
  }

  /// How far the client's estimate is from the host's time.
  Duration get offBy => (client.hostTime! - clock.now).abs();

  /// Runs frames for [duration], updating the host every [hostEvery]
  /// frames. Once the client has an estimate, each frame records it and,
  /// if [bounded], checks that the host's time is within its error.
  void run(Duration duration, {bool bounded = true}) {
    final end = clock.now + duration;
    while (clock.now < end) {
      clock.advance(_frame);
      if (_frames++ % hostEvery == 0) host.update();
      client.update();
      final estimate = client.hostTime;
      if (estimate == null) continue;
      if (bounded) {
        expect(
          offBy,
          lessThanOrEqualTo(client.hostTimeError!),
          reason: 'at ${clock.now}',
        );
      }
      estimates.add((local: clientClock.now, estimate: estimate));
    }
  }

  /// Checks that the estimate never jumped: between frames, it advanced at
  /// half to one and a half times the rate of the host's clock.
  void expectSmooth() {
    final rate = 1 / clientClock.rate;
    for (var i = 1; i < estimates.length; i++) {
      final local = estimates[i].local - estimates[i - 1].local;
      final advanced = estimates[i].estimate - estimates[i - 1].estimate;
      expect(
        advanced.inMicroseconds,
        inInclusiveRange(
          (local.inMicroseconds * rate * 0.5).floor() - 1,
          (local.inMicroseconds * rate * 1.5).ceil() + 1,
        ),
        reason: 'from ${estimates[i - 1]} to ${estimates[i]}',
      );
    }
  }
}

void main() {
  group('the host', () {
    test('reports its own clock, without error', () {
      final harness = _Harness();
      harness.run(_second * 3);

      final host = harness.host;
      expect(host.hostTime, harness.clock.now);
      expect(host.hostTimeError, Duration.zero);
      final diagnostics = host.diagnostics;
      expect(diagnostics.hostTime, harness.clock.now);
      expect(diagnostics.hostTimeError, Duration.zero);
      expect(diagnostics.hostClockRate, 1);

      host.close();
      expect(host.hostTime, isNull);
      expect(host.hostTimeError, isNull);
      expect(host.diagnostics.hostClockRate, isNull);
    });
  });

  group('a client', () {
    test('estimates the host clock once the host welcomes it', () {
      final harness = _Harness(latency: _ms * 40);
      final client = harness.client;
      expect(client.hostTime, isNull);
      expect(client.hostTimeError, isNull);

      while (client.state != SessionState.synchronizing &&
          client.state != SessionState.ready) {
        expect(client.hostTime, isNull);
        harness.run(_frame);
      }
      // The welcome took a round trip after the hello.
      expect(client.hostTime, isNotNull);
      expect(client.hostTimeError, lessThanOrEqualTo(_ms * 60));
      expect(harness.offBy, lessThanOrEqualTo(client.hostTimeError!));
    });

    test('converges to the host time under constant latency', () {
      final harness = _Harness()..hostEvery = 3;
      harness.run(_second * 10);

      // Half the round trip, which the host's updates every 48 ms lengthen,
      // plus a millisecond per second since the ping.
      final error = harness.client.hostTimeError!;
      expect(error, lessThanOrEqualTo(_ms * 60));
      expect(harness.offBy, lessThanOrEqualTo(error));
      expect(harness.client.diagnostics.hostClockRate, closeTo(1, 1e-3));
      harness.expectSmooth();
    });

    test('follows changing latency without jumping', () {
      final harness = _Harness(latency: _ms * 20)..hostEvery = 2;
      harness.run(_second * 5);
      final short = harness.client.hostTimeError!;

      harness.link.latency = _ms * 200;
      harness.run(_second * 5);
      // Readings with short round trips stay the most precise for a while.
      expect(harness.client.hostTimeError, lessThan(short + _ms * 10));

      harness.run(_second * 15);
      // Once they are too old, the long round trips bound the error.
      expect(harness.client.hostTimeError, greaterThan(_ms * 200));
      expect(harness.client.hostTimeError, lessThanOrEqualTo(_ms * 240));

      harness.link.latency = _ms * 5;
      harness.run(_second * 3);
      expect(harness.client.hostTimeError, lessThanOrEqualTo(_ms * 30));
      harness.expectSmooth();
    });

    for (final (description, rate) in [('fast', 1.05), ('slow', 0.95)]) {
      test('keeps up with a client clock that runs $description', () {
        final harness = _Harness(rate: rate)..hostEvery = 2;
        // The error assumes that the clocks' rates differ by a millisecond
        // per second at most until the second reading gives the rate.
        harness
          ..run(_second * 2, bounded: false)
          ..run(_second * 20);

        final diagnostics = harness.client.diagnostics;
        expect(diagnostics.hostClockRate, closeTo(1 / rate, 1e-3));
        expect(diagnostics.hostTimeError, lessThanOrEqualTo(_ms * 60));
        expect(
          (diagnostics.hostTime! - harness.clock.now).abs(),
          lessThanOrEqualTo(diagnostics.hostTimeError!),
        );
        harness.expectSmooth();
      });
    }

    test('estimates from the welcome alone without pings', () {
      final harness = _Harness(pingInterval: null);
      harness.run(_second * 5);

      expect(harness.client.hostTime, isNotNull);
      expect(harness.client.diagnostics.hostClockRate, 1);
      // The error grows by a millisecond per second since the welcome.
      expect(harness.client.hostTimeError, greaterThan(_ms * 34));
      harness.expectSmooth();
    });

    test('forgets the estimate when it leaves', () {
      final harness = _Harness();
      harness.run(_second * 2);
      final before = harness.client.hostTime!;

      harness.rejoin();
      expect(harness.client.hostTime, isNull);
      expect(harness.client.diagnostics.hostTimeError, isNull);
      harness.run(_second * 2);
      expect(harness.client.hostTime, greaterThan(before));
    });
  });
}
