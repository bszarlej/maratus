import 'package:maratus/maratus.dart';
import 'package:test/test.dart';

const _interval = Duration(milliseconds: 50);
const _grace = Duration(seconds: 5);

/// An avatar whose owner writes its aim, on its own lane, and whose
/// authority writes its health, and a whisper for one peer.
final class _Schema {
  _Schema() {
    final builder = ProtocolSchemaBuilder();
    avatar = builder.addSpawnType(
      const SpawnTypeId('test.avatar'),
      const StringCodec(maxLength: 16),
    );
    aim = builder.addField(
      const FieldId('test.aim'),
      const IntCodec(min: 0, max: 1000),
      deliveryMode: DeliveryMode.unreliableOrdered,
      channel: 1,
      writer: FieldWriter.owner,
    );
    health = builder.addField(
      const FieldId('test.health'),
      const IntCodec(min: 0, max: 1000),
    );
    whisper = builder.addRpc(
      const RpcId('test.whisper'),
      const StringCodec(maxLength: 16),
      target: RpcTarget.peer,
    );
    schema = builder.build();
  }

  late final SpawnType<String> avatar;
  late final SyncField<int> aim;
  late final SyncField<int> health;
  late final Rpc<String> whisper;
  late final ProtocolSchema schema;
}

/// One peer's copy of an avatar.
final class _Avatar {
  _Avatar(MultiplayerSession session, NetworkEntity entity, _Schema schema) {
    session.attachEntity(entity, isReady: () => true, isValid: () => true)
      ..synchronize([
        schema.aim.property(
          get: () => aim,
          set: (value) => aim = value,
          mode: SyncMode.always,
        ),
        schema.health.property(
          get: () => health,
          set: (value) => health = value,
        ),
      ], interval: _interval)
      ..bindRpc(schema.whisper, (_, payload) => whispers.add(payload));
  }

  var aim = 0;
  var health = 0;
  final whispers = <String>[];
}

/// A host that resumes clients for [_grace], and the clients that join it
/// over an in-memory network.
final class _Harness {
  _Harness({
    SessionTimeouts hostTimeouts = const SessionTimeouts(resume: _grace),
  }) {
    network = InMemoryNetwork(
      clock: clock,
      deliveryModes: DeliveryMode.values.toSet(),
      channelCount: 2,
    );
    host = _session(hostTimeouts)..host(network.host());
  }

  final clock = ManualClock();
  final schema = _Schema();
  late final InMemoryNetwork network;
  late final MultiplayerSession host;
  final _sessions = <MultiplayerSession>[];
  final _avatars = <(MultiplayerSession, EntityId), _Avatar>{};
  final _links = <MultiplayerSession, InMemoryLink>{};

  /// Sessions that stop updating, as if their game had frozen.
  final paused = <MultiplayerSession>{};

  /// Sessions whose spawn handlers leave entities pending, so that the
  /// sessions keep synchronizing.
  final loading = <MultiplayerSession>{};

  MultiplayerSession _session(SessionTimeouts timeouts) {
    final session = MultiplayerSession(
      schema: schema.schema,
      clock: clock,
      timeouts: timeouts,
    );
    session.bindSpawn(
      schema.avatar,
      onSpawn: (context) {
        if (loading.contains(session)) return;
        _avatars[(session, context.entity.id)] = _Avatar(
          session,
          context.entity,
          schema,
        );
      },
    );
    addTearDown(session.close);
    _sessions.add(session);
    return session;
  }

  /// Starts a client that joins the host, and runs until it is ready.
  MultiplayerSession join({
    SessionTimeouts timeouts = const SessionTimeouts(),
  }) {
    final client = _session(timeouts);
    connect(client);
    run();
    expect(client.state, SessionState.ready);
    return client;
  }

  /// Connects [client] to the host over a new link, presenting [resume].
  void connect(MultiplayerSession client, {ResumeTicket? resume}) {
    final peer = network.connect();
    _links[client] = peer.link;
    client.join(peer, resume: resume);
  }

  /// Reconnects [client] with its ticket, and runs until it is done.
  void resume(MultiplayerSession client) {
    connect(client, resume: client.resumeTicket);
    run();
  }

  /// Breaks [client]'s connection to the host, and lets both sides notice.
  void lose(MultiplayerSession client) {
    _links[client]!.disconnect();
    run();
  }

  InMemoryLink link(MultiplayerSession client) => _links[client]!;

  /// Spawns an avatar owned by [owner] that is despawned when its owner
  /// leaves.
  NetworkEntity spawn(PeerId owner, {bool publicVisibility = true}) {
    final entity = host.spawn(
      schema.avatar,
      'avatar',
      owner: owner,
      authority: PeerId.host,
      onOwnerLeft: OwnerLeftPolicy.despawn,
      publicVisibility: publicVisibility,
    );
    run();
    return entity;
  }

  /// [session]'s avatar of [entity].
  _Avatar avatar(MultiplayerSession session, NetworkEntity entity) =>
      _avatars[(session, entity.id)]!;

  /// Advances the clock by [step] and updates every session that is not
  /// [paused], [rounds] times.
  void run({Duration step = Duration.zero, int rounds = 6}) {
    for (var i = 0; i < rounds; i++) {
      clock.advance(step);
      for (final session in _sessions.toList()) {
        if (!paused.contains(session)) session.update();
      }
    }
  }

  /// After an interval, captures state on every session that is not
  /// [paused], and delivers it.
  void tick() {
    clock.advance(_interval);
    for (final session in _sessions) {
      if (!paused.contains(session)) session.captureState();
    }
    run();
  }
}

/// Takes the pending membership events of [session], dropping the others.
List<SessionEvent> _membership(MultiplayerSession session) => [
  for (var event = session.poll(); event != null; event = session.poll())
    if (event is PeerJoined ||
        event is PeerReady ||
        event is PeerSuspended ||
        event is PeerResumed ||
        event is PeerLeft)
      event,
];

void main() {
  group('a client that loses its connection', () {
    test('resumes as the same peer, with its entities, ownership, and '
        'visibility', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final other = harness.join();
      final peer = client.localPeer!;
      final avatar = harness.spawn(peer);
      final secret = harness.spawn(PeerId.host, publicVisibility: false);
      host.setVisibilityFor(secret, peer, true);
      harness.run();
      _membership(host);
      _membership(other);
      _membership(client);

      harness.lose(client);

      expect(_membership(host), [
        PeerSuspended(peer, DisconnectReason.transportError),
      ]);
      expect(_membership(other), [
        PeerSuspended(peer, DisconnectReason.transportError),
      ]);
      expect(client.state, SessionState.disconnected);
      expect(client.disconnectReason, DisconnectReason.transportError);
      expect(client.resumeTicket?.peer, peer);
      expect(client.resumeTicket?.epoch, host.epoch);
      for (final session in [host, other]) {
        expect(session.peers, contains(peer));
        expect(session.isSuspended(peer), isTrue);
        expect(session.isReady(peer), isFalse);
      }
      expect(avatar.state, isNot(EntityState.removed));
      expect(avatar.owner, peer);
      expect(other.registry[avatar.id], isNotNull);

      harness.resume(client);

      expect(client.state, SessionState.ready);
      expect(client.localPeer, peer);
      expect(client.registry[avatar.id]?.owner, peer);
      expect(client.registry[secret.id], isNotNull);
      expect(host.isVisibleTo(secret, peer), isTrue);
      expect(_membership(host), [PeerResumed(peer)]);
      expect(_membership(other), [PeerResumed(peer)]);
      expect(_membership(client), [
        PeerJoined(other.localPeer!),
        PeerReady(other.localPeer!),
      ]);
      for (final session in [host, other]) {
        expect(session.isSuspended(peer), isFalse);
        expect(session.isReady(peer), isTrue);
      }
    });

    test('is suspended when the host stops hearing from it', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      _membership(host);

      harness.paused.add(client);
      harness.run(step: const Duration(seconds: 1), rounds: 10);

      expect(_membership(host), [
        PeerSuspended(peer, DisconnectReason.timeout),
      ]);

      harness.paused.remove(client);
      harness.run();

      expect(client.disconnectReason, DisconnectReason.timeout);
      harness.resume(client);
      expect(client.localPeer, peer);
      expect(_membership(host), [PeerResumed(peer)]);
    });

    test('takes over its peer if it reconnects before the host notices', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join(
        timeouts: const SessionTimeouts(idle: Duration(seconds: 2)),
      );
      final peer = client.localPeer!;
      final avatar = harness.spawn(peer);
      _membership(host);

      // Nothing on the old link arrives any more, but neither end closes.
      harness.link(client).latency = const Duration(hours: 1);
      harness.run(step: const Duration(milliseconds: 500), rounds: 5);
      expect(client.disconnectReason, DisconnectReason.timeout);
      expect(host.isReady(peer), isTrue);

      harness.resume(client);

      expect(client.localPeer, peer);
      expect(client.registry[avatar.id]?.owner, peer);
      expect(_membership(host), [
        PeerSuspended(peer, DisconnectReason.transportError),
        PeerResumed(peer),
      ]);
    });

    test('keeps its owned state flowing after it resumes', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final entity = harness.spawn(client.localPeer!);
      for (var aim = 1; aim <= 5; aim++) {
        harness.avatar(client, entity).aim = aim;
        harness.tick();
      }
      expect(harness.avatar(host, entity).aim, 5);

      harness.lose(client);
      harness.avatar(host, entity).health = 40;
      harness.tick();
      harness.resume(client);

      expect(harness.avatar(client, entity).health, 40);
      harness.avatar(client, entity).aim = 9;
      harness.tick();
      harness.tick();
      expect(harness.avatar(host, entity).aim, 9);
    });

    test('continues from the owned state that the host kept', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final entity = harness.spawn(client.localPeer!);
      harness.avatar(client, entity).aim = 5;
      harness.tick();
      harness.tick();
      expect(harness.avatar(host, entity).aim, 5);

      harness.lose(client);
      harness.resume(client);
      harness.tick();
      harness.tick();

      final events = [
        for (var e = client.poll(); e != null; e = client.poll()) e,
      ];
      expect(events, isNot(contains(isA<StateRejected>())));
      expect(harness.avatar(client, entity).aim, 5);
      expect(harness.avatar(host, entity).aim, 5);
    });

    test('receives no RPCs or state while suspended, and none queues', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      harness.lose(client);
      host.poll();
      while (host.poll() != null) {}

      expect(
        host.callRpc(entity, harness.schema.whisper, 'hi', peer: peer),
        isFalse,
      );
      expect(
        host.poll(),
        isA<RpcRejected>().having(
          (event) => event.reason,
          'reason',
          RpcRejection.invalidTarget,
        ),
      );
      for (var health = 1; health <= 20; health++) {
        harness.avatar(host, entity).health = health;
        harness.tick();
      }
      expect(host.diagnostics.heldState, (messages: 0, bytes: 0));

      harness.resume(client);

      expect(harness.avatar(client, entity).health, 20);
      expect(harness.avatar(client, entity).whispers, isEmpty);
    });

    test('is known to clients that join while it is suspended', () {
      final harness = _Harness();
      final client = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      harness.lose(client);

      final late = harness.join();

      expect(_membership(late), [
        PeerJoined(peer),
        PeerSuspended(peer, DisconnectReason.transportError),
      ]);
      expect(late.isSuspended(peer), isTrue);
      expect(late.registry[entity.id]?.owner, peer);

      harness.resume(client);

      expect(_membership(late), [PeerResumed(peer)]);
      expect(late.isReady(peer), isTrue);
    });

    test('stays suspended until its original deadline if it loses its '
        'connection again while resuming', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      harness.lose(client);
      _membership(host);

      harness.loading.add(client);
      harness.run(step: const Duration(seconds: 1), rounds: 1);
      harness.resume(client);
      expect(client.state, SessionState.synchronizing);
      harness.lose(client);

      expect(_membership(host), isEmpty);
      expect(host.isSuspended(peer), isTrue);

      harness.run(step: const Duration(seconds: 1), rounds: 4);
      expect(_membership(host), [
        PeerLeft(peer, DisconnectReason.transportError),
      ]);
      expect(entity.state, EntityState.removed);
    });

    test('resumes with the ticket it received while resuming', () {
      final harness = _Harness();
      final client = harness.join();
      final peer = client.localPeer!;
      harness.lose(client);
      harness.loading.add(client);
      harness.resume(client);
      harness.lose(client);

      harness.loading.remove(client);
      harness.resume(client);

      expect(client.localPeer, peer);
      expect(client.state, SessionState.ready);
    });
  });

  test('a client resumes with its previous ticket if the welcome with its '
      'new one was lost', () {
    final harness = _Harness();
    final host = harness.host;
    final client = harness.join();
    final peer = client.localPeer!;
    harness.lose(client);
    final ticket = client.resumeTicket;

    harness.connect(client, resume: ticket);
    while (client.state != SessionState.handshaking) {
      harness.run(rounds: 1);
    }
    // The host's welcome is still on its way when the link breaks.
    harness.link(client).latency = const Duration(seconds: 1);
    harness.run();
    expect(host.diagnostics.peers.map((peer) => peer.peer), contains(peer));
    harness.lose(client);

    expect(client.disconnectReason, DisconnectReason.transportError);
    expect(client.resumeTicket, same(ticket));
    harness.resume(client);
    expect(client.localPeer, peer);
    expect(client.state, SessionState.ready);
  });

  group('a client that cannot resume', () {
    test('leaves when the wait ends, and its entities follow their policy, '
        'then joins as a new peer', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final other = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      harness.lose(client);
      _membership(host);
      _membership(other);

      harness.run(step: const Duration(seconds: 1), rounds: 4);
      expect(_membership(host), isEmpty);
      harness.run(step: const Duration(seconds: 1), rounds: 1);
      harness.run();

      expect(_membership(host), [
        PeerLeft(peer, DisconnectReason.transportError),
      ]);
      expect(_membership(other), [
        PeerLeft(peer, DisconnectReason.transportError),
      ]);
      expect(entity.state, EntityState.removed);
      expect(host.peers, isNot(contains(peer)));

      harness.resume(client);

      expect(client.state, SessionState.ready);
      expect(client.localPeer, isNot(peer));
      expect(_membership(host), [
        PeerJoined(client.localPeer!),
        PeerReady(client.localPeer!),
      ]);
    });

    test('with a ticket from another host joins as a new peer', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      harness.lose(client);

      final elsewhere = _Harness();
      final stranger = elsewhere.join();
      expect(stranger.localPeer, peer);
      elsewhere.lose(stranger);
      final forged = stranger.resumeTicket!;

      final impostor = harness.join();
      impostor.close();
      harness.connect(impostor, resume: forged);
      harness.run();

      expect(impostor.state, SessionState.ready);
      expect(impostor.localPeer, isNot(peer));
      expect(host.isSuspended(peer), isTrue);
      expect(impostor.registry[entity.id]?.owner, peer);

      harness.run(step: _grace, rounds: 1);
      expect(entity.state, EntityState.removed);
    });

    test('with a ticket that was already used joins as a new peer', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      harness.lose(client);
      final used = client.resumeTicket!;
      harness.resume(client);
      harness.lose(client);

      final impostor = harness.join();
      impostor.close();
      harness.connect(impostor, resume: used);
      harness.run();

      expect(impostor.localPeer, isNot(peer));
      expect(host.isSuspended(peer), isTrue);

      harness.resume(client);
      expect(client.localPeer, peer);
    });

    test('with a ticket of a connected client does not disturb it', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      harness.lose(client);
      final used = client.resumeTicket!;
      harness.resume(client);
      _membership(host);

      final impostor = harness.join();
      impostor.close();
      harness.connect(impostor, resume: used);
      harness.run();

      expect(impostor.localPeer, isNot(peer));
      expect(client.state, SessionState.ready);
      expect(host.isReady(peer), isTrue);
      expect(_membership(host), isNot(contains(isA<PeerSuspended>())));
    });
  });

  group('a client that leaves on purpose', () {
    test('leaves at once and keeps no ticket', () {
      final harness = _Harness();
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      final entity = harness.spawn(peer);
      _membership(host);

      client.close();
      harness.run();

      expect(_membership(host), [
        PeerLeft(peer, DisconnectReason.remoteClosed),
      ]);
      expect(entity.state, EntityState.removed);
      expect(client.resumeTicket, isNull);
    });

    test('is not suspended when kicked, and a suspended one leaves when '
        'kicked', () {
      final harness = _Harness();
      final host = harness.host;
      final kicked = harness.join();
      final suspended = harness.join();
      final suspendedPeer = suspended.localPeer!;
      final entity = harness.spawn(suspendedPeer);
      harness.lose(suspended);
      _membership(host);

      expect(host.kick(kicked.localPeer!), isTrue);
      expect(host.kick(suspendedPeer), isTrue);
      harness.run();

      expect(_membership(host), [
        PeerLeft(kicked.localPeer ?? const PeerId(2), DisconnectReason.kicked),
        PeerLeft(suspendedPeer, DisconnectReason.kicked),
      ]);
      expect(kicked.resumeTicket, isNull);
      expect(entity.state, EntityState.removed);
      expect(host.peers, isEmpty);
    });
  });

  test('a host that closes reports its suspended clients as left', () {
    final harness = _Harness();
    final host = harness.host;
    final client = harness.join();
    final peer = client.localPeer!;
    harness.lose(client);
    _membership(host);

    host.close();

    expect(_membership(host), [PeerLeft(peer, DisconnectReason.closed)]);
    expect(host.peers, isEmpty);
  });

  group('a host that does not resume clients', () {
    test('gives no tickets and removes a client that loses its connection', () {
      final harness = _Harness(hostTimeouts: const SessionTimeouts());
      final host = harness.host;
      final client = harness.join();
      final peer = client.localPeer!;
      _membership(host);

      expect(client.resumeTicket, isNull);
      harness.lose(client);

      expect(_membership(host), [
        PeerLeft(peer, DisconnectReason.transportError),
      ]);
    });
  });

  test('rejects a resume timeout that is not positive', () {
    expect(
      () => MultiplayerSession(
        schema: _Schema().schema,
        timeouts: const SessionTimeouts(resume: Duration.zero),
      ),
      throwsArgumentError,
    );
  });
}
