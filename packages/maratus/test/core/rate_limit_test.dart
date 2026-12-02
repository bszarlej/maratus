import 'package:maratus/maratus.dart';
import 'package:maratus/src/protocol/messages.dart';
import 'package:maratus/src/protocol/protocol_codec.dart';
import 'package:maratus/src/protocol/state_batch_codec.dart';
import 'package:test/test.dart';

const _entityId = EntityId(7);
const _otherEntityId = EntityId(8);
const _second = Duration(seconds: 1);

List<SessionEvent> _drain(MultiplayerSession session) => [
  for (var event = session.poll(); event != null; event = session.poll()) event,
];

/// An RPC handler invocation on one peer.
typedef _Invocation = ({PeerId target, RpcId rpc, PeerId sender, int payload});

/// A host whose schema has two RPCs and an owner-written field, with the
/// given limits, and the raw and real clients that join it.
final class _Harness {
  _Harness({
    RateLimit? chatLimit,
    RateLimit? emoteLimit,
    ClientRateLimits limits = const ClientRateLimits(),
    RpcTarget chatTarget = RpcTarget.host,
  }) {
    final builder = ProtocolSchemaBuilder()..setClientRateLimits(limits);
    chat = builder.addRpc(
      const RpcId('test.chat'),
      const IntCodec(min: 0, max: 100),
      target: chatTarget,
      rateLimit: chatLimit,
    );
    emote = builder.addRpc(
      const RpcId('test.emote'),
      const IntCodec(min: 0, max: 100),
      rateLimit: emoteLimit,
    );
    input = builder.addField(
      const FieldId('test.input'),
      const IntCodec(min: 0, max: 100),
      writer: FieldWriter.owner,
    );
    schema = builder.build();
    network = InMemoryNetwork(clock: clock);
    host = MultiplayerSession(
      schema: schema,
      clock: clock,
      onMessage: (sender, envelope) =>
          states.add((sender, envelope.message as StateMessage)),
    )..host(network.host());
    _updates.add(host.update);
    addTearDown(host.close);
  }

  final clock = ManualClock();
  late final InMemoryNetwork network;
  late final ProtocolSchema schema;
  late final Rpc<int> chat;
  late final Rpc<int> emote;
  late final SyncField<int> input;
  late final MultiplayerSession host;
  final invocations = <_Invocation>[];

  /// The state messages that the host accepted, with their senders.
  final states = <(PeerId, StateMessage)>[];
  final _updates = <void Function()>[];

  void run() {
    for (var i = 0; i < 8; i++) {
      clock.advance(Duration.zero);
      for (final update in _updates) {
        update();
      }
    }
  }

  /// A client that sends whatever a test asks it to, ignoring every limit.
  _RawClient rawClient() {
    final raw = _RawClient(network.connect(), schema);
    _updates.add(raw.update);
    run();
    raw.send(HelloMessage(fingerprint: schema.fingerprint));
    run();
    raw.ready();
    run();
    expect(host.isReady(raw.id!), isTrue);
    return raw;
  }

  /// A ready client session.
  MultiplayerSession client() {
    final session = MultiplayerSession(schema: schema, clock: clock)
      ..join(network.connect());
    _updates.add(session.update);
    addTearDown(session.close);
    run();
    expect(session.state, SessionState.ready);
    return session;
  }

  /// Registers entity [id], owned by [owner], on each of [sessions], and
  /// records the RPCs that their handlers receive.
  void register(
    List<MultiplayerSession> sessions, {
    EntityId id = _entityId,
    required PeerId owner,
  }) {
    for (final session in sessions) {
      final entity = session.registry.register(
        id,
        owner: owner,
        authority: PeerId.host,
      );
      session.registry.markReady(entity.id);
      for (final rpc in [chat, emote]) {
        session.bindRpc(entity, rpc, (context, payload) {
          invocations.add((
            target: context.target,
            rpc: context.rpc,
            sender: context.sender,
            payload: payload,
          ));
        });
      }
      _drain(session);
    }
  }

  /// The payloads of [rpc] that the host's handler received from [sender].
  List<int> hostReceived(Rpc<int> rpc, PeerId sender) => [
    for (final call in invocations)
      if (call.target == PeerId.host &&
          call.rpc == rpc.id &&
          call.sender == sender)
        call.payload,
  ];

  /// The reasons of the RPCs that [session] rejected.
  static List<RpcRejection> rpcRejections(MultiplayerSession session) => [
    for (final event in _drain(session))
      if (event case RpcRejected(:final reason)) reason,
  ];
}

final class _RawClient {
  _RawClient(this.peer, ProtocolSchema schema) : codec = ProtocolCodec(schema);

  final InMemoryClient peer;
  final ProtocolCodec codec;
  PeerConnection? connection;
  PeerId? id;
  var generation = 0;
  var baseline = 0;
  final received = <ProtocolMessage>[];

  void update() {
    for (var event = peer.poll(); event != null; event = peer.poll()) {
      switch (event) {
        case ConnectionOpened(:final connection):
          this.connection = connection;
        case MessageReceived(:final message):
          // The host may batch the state that it relays.
          for (final child in const StateBatchCodec().decode(message)) {
            final envelope = codec.decode(child);
            if (envelope.message case WelcomeMessage(:final peer)) {
              id = peer;
              generation = envelope.generation;
              baseline = envelope.revision;
            }
            received.add(envelope.message);
          }
        case ConnectionClosed():
          break;
      }
    }
  }

  void send(ProtocolMessage message, {int? revision}) => connection!.send(
    codec.encode(
      MessageEnvelope(message, generation: generation, revision: revision ?? 0),
    ),
  );

  void ready() => send(const ReadyMessage(), revision: baseline);

  void call(Rpc<int> rpc, int payload, {EntityId entity = _entityId}) =>
      send(RpcMessage(entity: entity, rpc: rpc.id, payload: payload));

  void write(SyncField<int> field, int value, {EntityId entity = _entityId}) =>
      send(
        StateMessage(
          entity: entity,
          values: {field.id: value},
          sampledAt: Duration.zero,
        ),
      );
}

void main() {
  group('RPC rate limits', () {
    test('drop calls over the limit and deliver the others unchanged', () {
      final harness = _Harness(
        chatLimit: const RateLimit(2, _second, burst: 3),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      for (var payload = 1; payload <= 5; payload++) {
        raw.call(harness.chat, payload);
      }
      harness.run();

      expect(harness.hostReceived(harness.chat, raw.id!), [1, 2, 3]);
      final rejected = _drain(harness.host).whereType<RpcRejected>().toList();
      expect(rejected, hasLength(2));
      for (final rejection in rejected) {
        expect(rejection.reason, RpcRejection.rateLimited);
        expect(rejection.sender, raw.id);
        expect(rejection.rpc, harness.chat.id);
        expect(rejection.entity, _entityId);
      }
      expect(harness.host.isReady(raw.id!), isTrue);

      // The allowance refills at two calls per second.
      harness.clock.advance(const Duration(milliseconds: 499));
      raw.call(harness.chat, 6);
      harness.run();
      harness.clock.advance(const Duration(milliseconds: 1));
      raw.call(harness.chat, 7);
      raw.call(harness.chat, 8);
      harness.run();
      expect(harness.hostReceived(harness.chat, raw.id!), [1, 2, 3, 7]);
      expect(_Harness.rpcRejections(harness.host), [
        RpcRejection.rateLimited,
        RpcRejection.rateLimited,
      ]);

      // A long pause refills the allowance only up to its burst.
      harness.clock.advance(const Duration(hours: 1));
      for (var payload = 10; payload < 15; payload++) {
        raw.call(harness.chat, payload);
      }
      harness.run();
      expect(harness.hostReceived(harness.chat, raw.id!).skip(4), [10, 11, 12]);
    });

    test('count each RPC separately and all RPCs together', () {
      final harness = _Harness(
        chatLimit: const RateLimit(1, _second),
        limits: const ClientRateLimits(rpcs: RateLimit(3, _second)),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      raw
        ..call(harness.chat, 1)
        ..call(harness.chat, 2)
        ..call(harness.emote, 3)
        ..call(harness.emote, 4)
        ..call(harness.emote, 5);
      harness.run();

      // The second chat exceeds its own limit and, being dropped, spends
      // nothing of the session-wide one, which the third emote exceeds.
      expect(harness.hostReceived(harness.chat, raw.id!), [1]);
      expect(harness.hostReceived(harness.emote, raw.id!), [3, 4]);
      expect(_Harness.rpcRejections(harness.host), [
        RpcRejection.rateLimited,
        RpcRejection.rateLimited,
      ]);
    });

    test('count every call that a client sends, even ones rejected later', () {
      final harness = _Harness(chatLimit: const RateLimit(1, _second));
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      raw
        ..call(harness.chat, 1, entity: const EntityId(99))
        ..call(harness.chat, 2);
      harness.run();

      expect(harness.hostReceived(harness.chat, raw.id!), isEmpty);
      expect(_Harness.rpcRejections(harness.host), [
        RpcRejection.unknownEntity,
        RpcRejection.rateLimited,
      ]);
    });

    test('count the calls of each client separately', () {
      final harness = _Harness(
        chatLimit: const RateLimit(1, _second, burst: 2),
        limits: const ClientRateLimits(rpcs: RateLimit(2, _second)),
      );
      final flooding = harness.rawClient();
      final other = harness.rawClient();
      harness.register([harness.host], owner: flooding.id!);

      for (var payload = 1; payload <= 10; payload++) {
        flooding.call(harness.chat, payload);
      }
      other
        ..call(harness.chat, 50)
        ..call(harness.chat, 51);
      harness.run();

      expect(harness.hostReceived(harness.chat, flooding.id!), [1, 2]);
      expect(harness.hostReceived(harness.chat, other.id!), [50, 51]);
      final rejected = _drain(harness.host).whereType<RpcRejected>();
      expect(rejected.map((event) => event.sender).toSet(), {flooding.id});
    });

    test('disconnect a client that exceeds a disconnecting limit', () {
      final harness = _Harness(
        chatLimit: const RateLimit(
          1,
          _second,
          burst: 2,
          action: RateLimitAction.disconnect,
        ),
      );
      final observer = harness.client();
      final raw = harness.rawClient();
      final other = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);
      _drain(harness.host);
      _drain(observer);

      for (var payload = 1; payload <= 4; payload++) {
        raw.call(harness.chat, payload);
      }
      other.call(harness.chat, 50);
      harness.run();

      expect(harness.hostReceived(harness.chat, raw.id!), [1, 2]);
      expect(harness.hostReceived(harness.chat, other.id!), [50]);
      final events = _drain(harness.host);
      expect(events, contains(PeerLeft(raw.id!, DisconnectReason.rateLimited)));
      expect(events.whereType<RpcRejected>(), isEmpty);
      expect(
        raw.received.whereType<GoodbyeMessage>().single.reason,
        GoodbyeReason.rateLimited,
      );
      expect(harness.host.isReady(other.id!), isTrue);
      expect(
        _drain(observer),
        contains(PeerLeft(raw.id!, DisconnectReason.rateLimited)),
      );
    });

    test('disconnect when any exceeded limit disconnects', () {
      final harness = _Harness(
        chatLimit: const RateLimit(1, _second),
        limits: const ClientRateLimits(
          rpcs: RateLimit(1, _second, action: RateLimitAction.disconnect),
        ),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      raw
        ..call(harness.chat, 1)
        ..call(harness.chat, 2);
      harness.run();

      expect(harness.hostReceived(harness.chat, raw.id!), [1]);
      expect(
        _drain(harness.host),
        contains(PeerLeft(raw.id!, DisconnectReason.rateLimited)),
      );
    });

    test('never limit the host or the calls it delivers for a client', () {
      final harness = _Harness(
        chatLimit: const RateLimit(1, _second),
        limits: const ClientRateLimits(rpcs: RateLimit(1, _second)),
        chatTarget: RpcTarget.all,
      );
      final first = harness.client();
      final second = harness.client();
      final third = harness.client();
      final sessions = [harness.host, first, second, third];
      harness.register(sessions, owner: first.localPeer!);
      final entities = {
        for (final session in sessions) session: session.registry[_entityId]!,
      };

      for (var payload = 1; payload <= 3; payload++) {
        expect(
          harness.host.callRpc(entities[harness.host]!, harness.chat, payload),
          isTrue,
        );
      }
      expect(first.callRpc(entities[first]!, harness.chat, 10), isTrue);
      expect(third.callRpc(entities[third]!, harness.chat, 30), isTrue);
      harness.run();

      List<int> receivedBy(MultiplayerSession session) => [
        for (final call in harness.invocations)
          if (call.target == session.localPeer) call.payload,
      ];
      expect(receivedBy(harness.host), [10, 30]);
      expect(receivedBy(first), [1, 2, 3, 30]);
      expect(receivedBy(second), [1, 2, 3, 10, 30]);
      expect(receivedBy(third), [1, 2, 3, 10]);
      for (final session in sessions) {
        expect(_Harness.rpcRejections(session), isEmpty);
      }
    });

    test('a client keeps its own calls within the limits', () {
      final harness = _Harness(
        chatLimit: const RateLimit(
          1,
          _second,
          burst: 2,
          action: RateLimitAction.disconnect,
        ),
        limits: const ClientRateLimits(rpcs: RateLimit(10, _second)),
      );
      final client = harness.client();
      harness.register([harness.host, client], owner: client.localPeer!);
      final entity = client.registry[_entityId]!;

      expect(client.callRpc(entity, harness.chat, 1), isTrue);
      expect(client.callRpc(entity, harness.chat, 2), isTrue);
      expect(client.callRpc(entity, harness.chat, 3), isFalse);
      final rejected = _drain(client).whereType<RpcRejected>().single;
      expect(rejected.reason, RpcRejection.rateLimited);
      expect(rejected.sender, client.localPeer);
      expect(rejected.rpc, harness.chat.id);
      harness.run();

      expect(harness.hostReceived(harness.chat, client.localPeer!), [1, 2]);
      expect(_drain(harness.host).whereType<RpcRejected>(), isEmpty);
      expect(client.state, SessionState.ready);

      harness.clock.advance(_second);
      expect(client.callRpc(entity, harness.chat, 4), isTrue);
      harness.run();
      expect(harness.hostReceived(harness.chat, client.localPeer!), [1, 2, 4]);
    });

    test('a client reports a disconnect for exceeding a limit', () {
      final harness = _Harness();
      final network = InMemoryNetwork(clock: harness.clock);
      final host = network.host();
      final codec = ProtocolCodec(harness.schema);
      final client = MultiplayerSession(
        schema: harness.schema,
        clock: harness.clock,
      )..join(network.connect());
      addTearDown(client.close);
      PeerConnection? connection;
      void run() {
        for (var i = 0; i < 4; i++) {
          harness.clock.advance(Duration.zero);
          for (var event = host.poll(); event != null; event = host.poll()) {
            if (event case ConnectionOpened(connection: final opened)) {
              connection = opened;
            }
          }
          client.update();
        }
      }

      void send(ProtocolMessage message) => connection!.send(
        codec.encode(MessageEnvelope(message, generation: 5)),
      );

      run();
      send(const WelcomeMessage(peer: PeerId(2), epoch: 20));
      send(const SyncedMessage());
      run();
      expect(client.state, SessionState.ready);
      send(const GoodbyeMessage(GoodbyeReason.rateLimited));
      run();

      expect(client.state, SessionState.disconnected);
      expect(client.disconnectReason, DisconnectReason.rateLimited);
    });
  });

  group('state rate limits', () {
    test('drop state over the limit and apply the rest unchanged', () {
      final harness = _Harness(
        limits: const ClientRateLimits(
          statePerEntity: RateLimit(10, _second, burst: 2),
        ),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      for (var value = 1; value <= 4; value++) {
        raw.write(harness.input, value);
      }
      harness.run();

      expect(
        [
          for (final (sender, message) in harness.states)
            if (sender == raw.id) message.values[harness.input.id],
        ],
        [1, 2],
      );
      final rejected = _drain(harness.host).whereType<StateRejected>().toList();
      expect(rejected, hasLength(2));
      for (final rejection in rejected) {
        expect(rejection.reason, StateRejection.rateLimited);
        expect(rejection.sender, raw.id);
        expect(rejection.entity, _entityId);
      }
      expect(harness.host.isReady(raw.id!), isTrue);

      harness.clock.advance(const Duration(milliseconds: 100));
      raw.write(harness.input, 5);
      harness.run();
      expect(harness.states.last.$2.values[harness.input.id], 5);
    });

    test('count each entity and each client separately', () {
      final harness = _Harness(
        limits: const ClientRateLimits(statePerEntity: RateLimit(1, _second)),
      );
      final raw = harness.rawClient();
      final other = harness.rawClient();
      harness
        ..register([harness.host], owner: raw.id!)
        ..register([harness.host], id: _otherEntityId, owner: other.id!);
      // Another entity of the same client has an allowance of its own.
      final third = harness.host.registry.register(
        const EntityId(9),
        owner: raw.id!,
        authority: PeerId.host,
      );
      harness.host.registry.markReady(third.id);

      raw
        ..write(harness.input, 1)
        ..write(harness.input, 2)
        ..write(harness.input, 3, entity: third.id);
      other
        ..write(harness.input, 4, entity: _otherEntityId)
        ..write(harness.input, 5, entity: _otherEntityId);
      harness.run();

      expect(
        {
          for (final (sender, message) in harness.states)
            (sender, message.entity, message.values[harness.input.id]),
        },
        {
          (raw.id, _entityId, 1),
          (raw.id, third.id, 3),
          (other.id, _otherEntityId, 4),
        },
      );
      expect(
        [
          for (final event in _drain(harness.host))
            if (event case StateRejected(:final sender, :final entity))
              (sender, entity),
        ],
        [(raw.id, _entityId), (other.id, _otherEntityId)],
      );
    });

    test('share one allowance for entities that the host does not know', () {
      final harness = _Harness(
        limits: const ClientRateLimits(
          statePerEntity: RateLimit(1, _second, burst: 2),
        ),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      for (var id = 100; id < 104; id++) {
        raw.write(harness.input, 1, entity: EntityId(id));
      }
      raw.write(harness.input, 2);
      harness.run();

      expect(
        [
          for (final event in _drain(harness.host))
            if (event case StateRejected(:final reason)) reason,
        ],
        [
          StateRejection.unknownEntity,
          StateRejection.unknownEntity,
          StateRejection.rateLimited,
          StateRejection.rateLimited,
        ],
      );
      expect(harness.states.single.$2.values[harness.input.id], 2);
    });

    test('disconnect a client that exceeds a disconnecting limit', () {
      final harness = _Harness(
        limits: const ClientRateLimits(
          statePerEntity: RateLimit(
            1,
            _second,
            action: RateLimitAction.disconnect,
          ),
        ),
      );
      final raw = harness.rawClient();
      harness.register([harness.host], owner: raw.id!);

      raw
        ..write(harness.input, 1)
        ..write(harness.input, 2);
      harness.run();

      expect(harness.states, hasLength(1));
      expect(
        _drain(harness.host),
        contains(PeerLeft(raw.id!, DisconnectReason.rateLimited)),
      );
      expect(
        raw.received.whereType<GoodbyeMessage>().single.reason,
        GoodbyeReason.rateLimited,
      );
    });
  });
}
