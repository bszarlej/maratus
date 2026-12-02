import 'dart:async';
import 'dart:collection';
import 'dart:math';
import 'dart:typed_data';

import '../protocol/identifiers.dart';
import '../protocol/input_stream.dart';
import '../protocol/messages.dart';
import '../protocol/protocol_codec.dart';
import '../protocol/protocol_exception.dart';
import '../protocol/rate_limit.dart';
import '../protocol/rpc.dart';
import '../protocol/schema.dart';
import '../protocol/spawn_type.dart';
import '../protocol/state_batch_codec.dart';
import '../protocol/static_entity.dart';
import '../protocol/sync_field.dart';
import '../protocol/value_codec.dart';
import '../protocol/wire_codec.dart';
import '../transport/multiplayer_peer.dart';
import 'admission.dart';
import 'clock.dart';
import 'entity_registry.dart';
import 'session_events.dart';

part 'rpc_dispatcher.dart';
part 'entity_attachment.dart';
part 'host_clock.dart';
part 'rate_limits.dart';
part 'session_diagnostics.dart';
part 'session_membership.dart';
part 'session_delivery.dart';
part 'session_resume.dart';
part 'state_batches.dart';
part '../replication/authority_replicator.dart';
part '../replication/interpolation.dart';
part '../replication/ownership_replicator.dart';
part '../replication/prediction.dart';
part '../replication/spawn_replicator.dart';
part '../replication/state_replicator.dart';
part '../replication/visibility.dart';

/// How long a session waits for each stage of joining, for an accepted
/// peer that has gone quiet, and for a client to resume.
final class SessionTimeouts {
  /// Creates timeouts for the [handshake], the [bootstrap], an [idle]
  /// connection, and a client to [resume].
  const SessionTimeouts({
    this.handshake = const Duration(seconds: 10),
    this.bootstrap = const Duration(seconds: 30),
    this.idle = const Duration(seconds: 10),
    this.resume,
  });

  /// How long a client may take from starting to join until the host
  /// accepts it, and how long a host waits for a new connection's hello and
  /// the decision of its [MultiplayerSession.onJoinRequest] handler, from
  /// the update that handles the connection.
  final Duration handshake;

  /// How long a client may take, once accepted, to become ready: to receive
  /// the host's baseline and install its entities, for example while their
  /// components load.
  final Duration bootstrap;

  /// How long a session waits for any message from an accepted peer before
  /// dropping it with [DisconnectReason.timeout], 10 seconds by default, or
  /// `null` to wait as long as its transport stays open.
  ///
  /// Each peer pings the other at its [MultiplayerSession.pingInterval], so
  /// an updating peer is never idle. This detects a peer whose connection
  /// broke without closing, such as a phone that lost its signal, which
  /// some transports would otherwise report only minutes later. It also
  /// detects a peer that stopped calling [MultiplayerSession.update], for
  /// example because its game loop is paused or its app is suspended: a
  /// client that pauses for longer is dropped, and a host loses its clients.
  /// Applications that pause on purpose need a longer timeout, or `null`.
  /// Requires a ping interval shorter than this timeout.
  final Duration? idle;

  /// How long a host keeps a ready client whose connection it lost, for the
  /// client to resume as the same peer, or `null`, the default, to remove
  /// such a client at once. A client ignores it.
  ///
  /// A host that resumes clients gives each client a [ResumeTicket] when it
  /// welcomes it. When the connection of a ready client times out or fails,
  /// rather than closing, the host suspends the client instead of removing
  /// it, which [PeerSuspended] reports: the client keeps its peer ID, the
  /// entities that it owns or is the authority of, and its visibility
  /// settings, and its entities' [OwnerLeftPolicy] does not apply yet. A
  /// suspended client is not ready, so the host neither sends it nor queues
  /// for it any state or RPCs. A client that kicks, closes its session, or
  /// is removed for another reason leaves at once.
  ///
  /// The client resumes by joining again with its ticket, from
  /// [MultiplayerSession.resumeTicket], before this time has passed. The
  /// host then admits it without consulting
  /// [MultiplayerSession.onJoinRequest] or [MultiplayerSession.admitting],
  /// and sends it the current baseline, as to a client that joins late.
  /// Once the client reports ready, [PeerResumed] reports it. A client that
  /// resumes later, or with a ticket that the host does not accept, joins as
  /// a new peer, and the suspended client leaves when this time has passed,
  /// which [PeerLeft] reports with the reason it was suspended for.
  final Duration? resume;
}

/// Observes a state message after the session accepted it, with its sender.
///
/// A message is accepted once its sender may write its fields, even if
/// some of its values then fail validation. A sequenced sample that is
/// older than the newest sample of each of its fields is obsolete and is
/// not passed on.
///
/// The session itself applies state to [MultiplayerSynchronizer]s; a handler
/// only observes it, for example to count replication traffic. Spawn and
/// despawn records reach [MultiplayerSession.bindSpawn] handlers, and RPCs
/// [MultiplayerSession.bindRpc] handlers.
typedef SessionMessageHandler =
    void Function(PeerId sender, MessageEnvelope envelope);

/// One multiplayer session: a host and the clients connected to it.
///
/// A session runs over a [MultiplayerPeer]: [host] hosts on a host peer, and
/// [join] joins a host through a client peer. Transport events are handled in
/// [update], which runs the handshake and enforces [timeouts]. Local actions
/// such as [close] take effect immediately. Changes are
/// reported as [SessionEvent]s, taken with [poll].
///
/// The host accepts a client's hello only if the client's schema has the
/// same fingerprint, and admits the client only while [admitting] and if its
/// [onJoinRequest] handler, if any, agrees. It then welcomes the client with
/// a [PeerId] and a connection generation; until then, nothing replicated
/// reaches the client. Every later message on that connection carries the
/// generation, and messages that carry another one are dropped as stale.
/// The host attributes each message to the connection it arrived on, never
/// to an identity that the message claims.
///
/// Each time a session starts hosting, it chooses a new [epoch], and its
/// peer IDs and entity IDs start over. A client that joins again, even the
/// same host, gets a new peer ID and generation, and starts from an empty
/// [registry]. A host that resumes clients, with [SessionTimeouts.resume],
/// instead keeps a client whose connection it lost for a while, so that
/// the client can join again with its [resumeTicket] as the same peer, and
/// keep its entities.
///
/// Once a connection is accepted, each side pings the other at
/// [pingInterval] to measure the round trip, which [diagnostics] reports
/// with the session's traffic, queues, and resources. A client also
/// estimates the host's clock from the host's answers, as [hostTime]. A peer
/// that sends nothing for [SessionTimeouts.idle] is dropped.
///
/// Reliable control changes are ordered by a single [revision] that the host
/// advances. The host welcomes a client with the revision of its baseline,
/// and the client applies later changes only in increasing revision order.
/// A joining client keeps applying them while it installs the baseline, and
/// reports ready, with the latest revision it applied, once every entity of
/// the baseline is ready. Membership is replicated the same way: every
/// client learns which other clients joined, became ready, and left, from
/// its baseline and then in revision order, so it learns about a client
/// before any entity that the client owns.
/// RPCs and live fields select their delivery mode and channel in the schema.
/// Independent state uses per-field sequences instead of [revision]. A
/// client that is not ready yet receives it on the reliable control channel
/// instead, and each such update advances [revision] once.
///
/// The schema's static entities exist on every peer, with the same IDs, as
/// soon as it starts hosting or joining; [staticEntity] returns them. The
/// host creates replicated entities with [spawn] and removes them with
/// [despawn]; each peer creates their local representation through
/// [bindSpawn] handlers. Each synchronized field has one writer per entity:
/// the entity's authority, or for owner-written fields, its owner. The
/// writer sends the field when [captureState] runs, and the host accepts it
/// only from that writer and relays it. The host can move an entity's
/// authority to another peer with [transferAuthority], and its owner, with
/// or without its authority, with [transferOwnership]. With
/// [EntityAttachment.predict], an entity's owner sends its
/// inputs to the host, which applies them to compute the entity's state,
/// and predicts that state until the host's arrives. A joining client
/// receives the live entities, their owners
/// and authorities, and their latest values in its baseline, and every
/// later change after it.
///
/// The host decides which replicated entities each client sees. Every
/// client sees every entity unless [setPublicVisibility],
/// [setVisibilityFor], or a filter added with [addVisibilityFilter] hides
/// it. An entity that comes into a client's view reaches it as in a
/// baseline: its spawn record, then its latest values. One that leaves the
/// client's view is despawned for that client, which receives none of its
/// state and RPCs meanwhile. [isVisibleTo] describes the rules.
final class MultiplayerSession {
  /// Creates a session for the messages of [schema], timed by [clock].
  ///
  /// [random] chooses epochs. State messages that the session accepts are
  /// also passed to [onMessage]; RPCs use [bindRpc], spawned entities
  /// [bindSpawn], and synchronized properties [EntityAttachment.synchronize].
  /// All [timeouts] must be positive, as must all [pendingRpcLimits],
  /// [pendingDeliveryLimits], [stateBackpressure], and a [pingInterval], or an
  /// [ArgumentError] is thrown. An idle timeout, which is on by default, also
  /// requires a shorter [pingInterval]; disable it to send no pings.
  MultiplayerSession({
    required ProtocolSchema schema,
    MonotonicClock clock = const SystemClock(),
    this.timeouts = const SessionTimeouts(),
    this.pendingRpcLimits = const PendingRpcLimits(),
    this.pendingDeliveryLimits = const QueueLimits(),
    this.pingInterval = const Duration(seconds: 1),
    this.stateBackpressure = const QueueLimits(
      maxMessages: 256,
      maxBytes: 1024 * 1024,
    ),
    Random? random,
    SessionMessageHandler? onMessage,
  }) : _schema = schema,
       _codec = ProtocolCodec(schema),
       _clock = clock,
       _random = random ?? Random(),
       _onMessage = onMessage {
    final idle = timeouts.idle;
    final resume = timeouts.resume;
    if (timeouts.handshake <= Duration.zero ||
        timeouts.bootstrap <= Duration.zero ||
        (idle != null && idle <= Duration.zero) ||
        (resume != null && resume <= Duration.zero)) {
      throw ArgumentError.value(timeouts, 'timeouts', 'must be positive');
    }
    final ping = pingInterval;
    if (ping != null && ping <= Duration.zero) {
      throw ArgumentError.value(ping, 'pingInterval', 'must be positive');
    }
    if (idle != null && (ping == null || ping >= idle)) {
      throw ArgumentError.value(
        ping,
        'pingInterval',
        'must be shorter than the idle timeout; set SessionTimeouts.idle to '
            'null to disable it',
      );
    }
    if (stateBackpressure.maxMessages <= 0 || stateBackpressure.maxBytes <= 0) {
      throw ArgumentError.value(
        stateBackpressure,
        'stateBackpressure',
        'limits must be positive',
      );
    }
    if (pendingRpcLimits.maxMessages <= 0 ||
        pendingRpcLimits.maxBytes <= 0 ||
        pendingRpcLimits.maxAge <= Duration.zero) {
      throw ArgumentError.value(
        pendingRpcLimits,
        'pendingRpcLimits',
        'limits must be positive',
      );
    }
    if (pendingDeliveryLimits.maxMessages <= 0 ||
        pendingDeliveryLimits.maxBytes <= 0) {
      throw ArgumentError.value(
        pendingDeliveryLimits,
        'pendingDeliveryLimits',
        'limits must be positive',
      );
    }
  }

  final ProtocolSchema _schema;
  final ProtocolCodec _codec;
  final MonotonicClock _clock;
  final Random _random;
  final SessionMessageHandler? _onMessage;
  late final _rpcDispatcher = _RpcDispatcher(this);
  late final _attachments = _EntityAttachments(this);
  late final _membership = _SessionMembership(this);
  late final _spawns = _SpawnReplicator(this);
  late final _authorities = _AuthorityReplicator(this);
  late final _ownership = _OwnershipReplicator(this);
  late final _states = _StateReplicator(this);
  late final _inputs = _InputReplicator(this);
  late final _visibility = _VisibilityReplicator(this);
  late final _delivery = _SessionDelivery(this);
  late final _batches = _StateBatches(this);

  /// How long this session waits for each stage of joining, and for an
  /// accepted peer that has gone quiet.
  final SessionTimeouts timeouts;

  /// Bounds local RPCs waiting for an attached entity's update boundary.
  final PendingRpcLimits pendingRpcLimits;

  /// Bounds reliable messages on other channels waiting for lifecycle
  /// changes on channel zero. Overflow disconnects the sender; waiting
  /// longer than [SessionTimeouts.bootstrap] disconnects it with a timeout.
  /// Unreliable messages that overtake their dependencies are discarded.
  final QueueLimits pendingDeliveryLimits;

  /// How often this session pings each accepted peer to measure the round
  /// trip, and on a client, to estimate the host's clock, or `null` to send
  /// no pings.
  ///
  /// The first ping follows one interval after the peer is accepted, and a
  /// session waits for each answer before sending the next ping. A session
  /// always answers the other side's pings.
  final Duration? pingInterval;

  /// The outgoing queue depth at which a connection is congested, so that
  /// state for it waits in the session instead of its transport.
  ///
  /// Synchronized state is replaceable: while a connection's
  /// [PeerConnection.outgoing] queue reaches either limit, as when its peer
  /// stops polling, newer state for an entity replaces state that has not
  /// been sent, keeping one waiting entry per entity and writer, so an
  /// owner's newer input replaces its unsent input too. Waiting state is sent
  /// once the queue drains, and before any other message is sent to that
  /// peer. Pending state batches also count toward these limits.
  /// Delivery ordering depends on each field's mode and channel. Other
  /// messages are not replaceable and still close a connection whose
  /// transport queue overflows.
  final QueueLimits stateBackpressure;

  /// Decides whether this host admits each client that asks to join, or
  /// `null`, the default, to admit every client while [admitting].
  ///
  /// The host calls it during [update], once a client's hello arrives with
  /// the same schema fingerprint, with the client's validated join request
  /// and the peer ID that the client gets if admitted. Until the decision,
  /// the client receives nothing from the session, and the host neither
  /// lists it in [peers] nor reports it: [PeerJoined] follows admission. A
  /// decision that the handler completes later takes effect at the next
  /// [update]. The handshake timeout covers the decision, so a client that
  /// is still undecided when it expires is turned away with
  /// [DisconnectReason.timeout].
  ///
  /// A rejected client disconnects with [DisconnectReason.rejected] and the
  /// reason given to [Admission.reject] as its [rejectionReason]. A handler
  /// that throws, or whose future fails, rejects the client without a reason
  /// and reports [AdmissionFailed].
  AdmissionHandler? onJoinRequest;

  /// Whether this host admits new clients, `true` by default.
  ///
  /// While `false`, the host turns away each client whose hello arrives with
  /// [DisconnectReason.notAdmitting], without calling [onJoinRequest], for
  /// example once a match has started. Clients whose request is already
  /// being decided are unaffected; a handler can check this flag itself,
  /// for example after awaiting a backend.
  bool admitting = true;

  /// The number of accepted local RPCs awaiting attachment readiness/update.
  int get pendingRpcCount => _attachments.pendingCount;

  /// The encoded delivery-envelope bytes retained by pending local RPCs.
  int get pendingRpcBytes => _attachments.pendingBytes;

  /// The networked entities of the current session.
  final registry = EntityRegistry();

  /// The static entities of the current session, by declaration.
  final _staticEntities = <StaticEntity, NetworkEntity>{};

  final _events = Queue<SessionEvent>();
  final _remotes = <PeerConnection, _Remote>{};
  final _peers = <PeerId, _Remote>{};

  /// On a host, the clients it lost the connections of, which it keeps for
  /// them to resume.
  final _suspended = <PeerId, _Suspension>{};
  final _tokens = _ResumeTokens();

  /// On a client, the ticket to resume its peer with.
  ResumeTicket? _ticket;
  MultiplayerPeer? _peer;
  var _isHost = false;
  var _state = SessionState.disconnected;
  DisconnectReason? _disconnectReason;
  String? _rejectionReason;
  PeerId? _localPeer;
  int? _epoch;
  int? _lastEpoch;
  var _revision = 0;
  var _nextClient = 2;
  var _nextGeneration = 1;
  Duration? _joinDeadline;

  /// The wire value of a joining client's request, sent with its hello.
  Object? _joinRequest;
  var _staleMessages = 0;
  var _obsoleteMessages = 0;
  var _updating = false;
  final _sent = _Traffic();
  final _received = _Traffic();
  var _coalescedStates = 0;
  final _hostClock = _HostClock();

  /// The state of this session.
  SessionState get state => _state;

  /// Whether this session hosts, or last hosted, rather than joined.
  bool get isHost => _isHost;

  /// Why this session disconnected, or `null` if it is not disconnected or
  /// has never started.
  DisconnectReason? get disconnectReason => _disconnectReason;

  /// For a client that the host rejected, with [DisconnectReason.rejected],
  /// the reason that the host gave, if any; otherwise `null`.
  String? get rejectionReason => _rejectionReason;

  /// The ID of this peer: [PeerId.host] while hosting, and the ID the host
  /// assigned while joined. `null` otherwise.
  PeerId? get localPeer => _localPeer;

  /// Identifies the host's session: chosen when hosting starts, and learned
  /// from the host when joined. `null` otherwise.
  int? get epoch => _epoch;

  /// For a joined client, the generation of its connection to the host;
  /// otherwise `null`.
  int? get generation => _isHost ? null : _peers[PeerId.host]?.generation;

  /// The replication revision: on a host, the latest one it assigned; on a
  /// client, the latest one it applied.
  int get revision => _revision;

  /// The other peers of this session: on a host, the clients it admitted,
  /// including those that are suspended; on a client, once the host
  /// accepted this client, the host and the other clients that the host has
  /// told it about.
  ///
  /// A client learns about the other clients in revision order, so its list
  /// follows the host's: a client joins it before any entity that it owns
  /// arrives, and leaves it before the host's reaction to its departure,
  /// such as despawning its entities. [PeerJoined] and [PeerLeft] report
  /// each change on every peer, though a client does not report the host or
  /// itself. The list never includes the local peer.
  List<PeerId> get peers => List.unmodifiable(
    _isHost
        ? [..._peers.keys, ..._suspended.keys]
        : [..._peers.keys, ..._membership.members],
  );

  /// Whether [peer] takes part in gameplay: on a host, whether the client
  /// reported ready; on a client, whether the host has told it that the
  /// other client [peer] is ready or, for [PeerId.host], whether this client
  /// is ready.
  ///
  /// On a client, this tells which peers a call with [RpcTarget.peer] can
  /// reach, as of the latest revision that the client applied.
  bool isReady(PeerId peer) =>
      _peers[peer]?.state == _RemoteState.ready || _membership.isReady(peer);

  /// Whether the client [peer] is suspended: whether the host lost its
  /// connection and waits for it to resume, as [PeerSuspended] and
  /// [PeerResumed] report. See [SessionTimeouts.resume].
  bool isSuspended(PeerId peer) =>
      _suspended.containsKey(peer) ||
      _peers[peer]?.resuming != null ||
      _membership.isSuspended(peer);

  /// On a client, the ticket that lets it rejoin the host as the same peer
  /// after losing its connection, with [join], or `null` if it has none.
  ///
  /// The host gives the client a ticket when it welcomes the client, if it
  /// resumes clients; see [SessionTimeouts.resume]. The client keeps it
  /// after it disconnects with [DisconnectReason.timeout] or
  /// [DisconnectReason.transportError], including when an attempt to
  /// resume fails for those reasons, and forgets it after any other
  /// disconnection.
  ResumeTicket? get resumeTicket => _ticket;

  /// The number of messages dropped because they carried the generation of
  /// another connection.
  int get staleMessageCount => _staleMessages;

  /// The number of replicated messages dropped because their revision was
  /// not newer than the client's.
  int get obsoleteMessageCount => _obsoleteMessages;

  /// While a client synchronizes, the number of live entities from its
  /// baseline that are not ready yet; otherwise zero.
  ///
  /// The client reports ready once the whole baseline has arrived and this
  /// count is zero, so it can serve as loading progress.
  int get pendingBaselineCount => _spawns.pendingBaselineCount;

  /// The time on the host's monotonic clock: on a host, its own clock's
  /// time; on a client, an estimate of it. `null` while disconnected, and on
  /// a client until the host welcomes it.
  ///
  /// A client estimates the host's time from the time that the host's
  /// welcome reports, and then from the host's answers to the client's
  /// pings, at [pingInterval]. Each answer bounds the host's time to within
  /// half its round trip, and the estimate follows the answers with the
  /// shortest round trips. It advances at the rate of the host's clock
  /// relative to this session's, which the answers of recent pings give, so
  /// it keeps up with a clock that runs fast or slow. A new estimate does
  /// not replace the previous one at once: the estimate runs faster or
  /// slower until it catches up, over at least a second and never at less
  /// than half or more than one and a half times the rate, so it neither
  /// jumps nor runs backwards. Without pings, the welcome alone gives the
  /// estimate.
  ///
  /// Peers that compare this time agree to within the sum of their
  /// [hostTimeError]s, for example to schedule an event for the same moment
  /// on every peer.
  Duration? get hostTime => _readHostClock()?.time;

  /// How far [hostTime] may be from the host's actual time: zero on a host,
  /// and on a client, half the round trip of the answer that the estimate
  /// follows, plus a millisecond per second since that answer and the part
  /// of a correction still to be made. `null` while [hostTime] is.
  ///
  /// It assumes that the estimated rate of the host's clock is off by at
  /// most a millisecond per second; until two answers give the rate, the
  /// clocks are taken to run at the same rate.
  Duration? get hostTimeError => _readHostClock()?.error;

  _HostTime? _readHostClock() {
    if (_peer == null) return null;
    if (_isHost) return (time: _clock.now, error: Duration.zero, rate: 1.0);
    return _hostClock.read(_clock.now);
  }

  /// A new snapshot of this session's resources, traffic, and peer
  /// connections, including their queues and round trips.
  SessionDiagnostics get diagnostics => SessionDiagnostics._(
    hostTime: hostTime,
    hostTimeError: hostTimeError,
    hostClockRate: _readHostClock()?.rate,
    entities: registry.entities.length,
    replicatedEntities: _spawns._records.length,
    attachments: _attachments._attached.values
        .where((attachment) => !attachment.isDisposed)
        .length,
    synchronizers: _states._synchronizers.values
        .where((synchronizer) => !synchronizer.isDisposed)
        .length,
    predictions: _inputs.count,
    rpcBindings: _rpcDispatcher._bindings.values
        .where((binding) => !binding.isDisposed)
        .length,
    spawnBindings: _spawns._bindings.values
        .where((binding) => !binding.isDisposed)
        .length,
    pendingRpcs: (
      messages: _attachments.pendingCount,
      bytes: _attachments.pendingBytes,
    ),
    pendingBaselineEntities: _spawns.pendingBaselineCount,
    pendingConnections: _remotes.length - _peers.length,
    staleMessages: _staleMessages,
    obsoleteMessages: _obsoleteMessages,
    sent: TrafficCounts._(_sent),
    received: TrafficCounts._(_received),
    heldState: _peers.values.fold<QueueDepth>(
      (messages: 0, bytes: 0),
      (total, remote) => (
        messages: total.messages + remote.held.length,
        bytes: total.bytes + remote.heldBytes,
      ),
    ),
    coalescedStates: _coalescedStates,
    peers: List.unmodifiable([
      for (final MapEntry(key: peer, value: remote) in _peers.entries)
        PeerDiagnostics._(
          peer: peer,
          isReady: remote.state == _RemoteState.ready,
          incoming: remote.connection.incoming,
          outgoing: remote.connection.outgoing,
          roundTripTime: remote.roundTripTime,
          smoothedRoundTripTime: remote.smoothedRoundTripTime,
          lastReceivedAt: remote.lastReceivedAt,
          sent: TrafficCounts._(remote.sent),
          received: TrafficCounts._(remote.received),
          heldState: (messages: remote.held.length, bytes: remote.heldBytes),
          coalescedStates: remote.coalescedStates,
        ),
    ]),
  );

  /// Starts hosting a new session on [peer], with a new [epoch].
  ///
  /// The session takes over [peer] and closes it when it disconnects.
  /// Throws an [ArgumentError] if [peer] is not a host peer, and a
  /// [StateError] if the session is not disconnected.
  /// Throws [UnsupportedError] before taking ownership if [peer] cannot
  /// provide every delivery mode and channel required by the schema.
  void host(MultiplayerPeer peer) {
    if (!peer.isHost) {
      throw ArgumentError.value(peer, 'peer', 'must be a host peer');
    }
    _start(peer, isHost: true);
    int epoch;
    do {
      epoch = 1 + _random.nextInt(0xffffffff);
    } while (epoch == _lastEpoch);
    _epoch = _lastEpoch = epoch;
    _localPeer = PeerId.host;
    _setState(SessionState.hosting);
  }

  /// Starts joining the host that [peer] connects to, asking to be admitted
  /// with [request].
  ///
  /// The session takes over [peer] and closes it when it disconnects.
  /// [request] is the data for the host's [onJoinRequest] handler, such as a
  /// player name or an access token, encoded with the join request codec
  /// that the schema sets with [ProtocolSchemaBuilder.setJoinRequest]. It
  /// must be `null` if the schema sets none.
  ///
  /// Throws an [ArgumentError] if [peer] is a host peer, or if [request] is
  /// invalid for the codec, cannot make a codec and wire round trip, or is
  /// given without a codec. Throws a [StateError] if the session is not
  /// disconnected.
  /// Throws [UnsupportedError] before taking ownership if [peer] cannot
  /// provide every delivery mode and channel required by the schema.
  ///
  /// With a [resume] ticket, the client asks to resume the peer that it was
  /// before it lost its connection, such as the [resumeTicket] of this
  /// session; see [SessionTimeouts.resume]. If the host resumes it, the
  /// client gets that peer's ID again and receives the host's current
  /// baseline, as a client that joins late does. Otherwise, the host decides
  /// [request] as for any other client.
  void join(MultiplayerPeer peer, {Object? request, ResumeTicket? resume}) {
    if (peer.isHost) {
      throw ArgumentError.value(peer, 'peer', 'must be a client peer');
    }
    final wire = _encodeJoinRequest(request);
    _start(peer, isHost: false);
    _ticket = resume;
    _joinRequest = wire;
    _joinDeadline = _clock.now + timeouts.handshake;
    _setState(SessionState.connecting);
  }

  /// Encodes a joining client's [request] as the wire value of its hello,
  /// with its own copy of the data.
  ///
  /// Throws an [ArgumentError] unless [request] makes a round trip through
  /// the schema's join request codec within the wire limits, or if the schema
  /// sets no codec and [request] is not `null`.
  Object? _encodeJoinRequest(Object? request) {
    final entry = _schema.joinRequest;
    if (entry == null) {
      if (request == null) return null;
      throw ArgumentError.value(
        request,
        'request',
        'requires a join request codec in the schema',
      );
    }
    final bytes = _codec.encode(
      MessageEnvelope(
        HelloMessage(
          fingerprint: _schema.fingerprint,
          request: entry.encode(request),
        ),
      ),
    );
    try {
      final hello = _codec.decode(bytes).message as HelloMessage;
      entry.decode(hello.request);
      return hello.request;
    } on ProtocolException catch (error) {
      throw ArgumentError('The join request cannot be decoded: $error');
    }
  }

  /// Takes the peer's events, advances the handshake, and enforces
  /// [timeouts].
  ///
  /// Received spawn, despawn, and state records are applied as their events
  /// are handled. A host then applies the admission decisions completed
  /// since the previous update. Ready synchronizers then receive the latest
  /// values of the fields this peer does not write, or their interpolated
  /// values, and owners reconcile their [Predictor]s with them. The host
  /// then applies the inputs it received to the predictions it computes,
  /// before queued RPCs for attached entities run. A joining client then
  /// reports ready if every entity of its baseline is ready, and pings that
  /// are due are sent.
  /// Deadlines are checked last, at this update boundary, so a queued reply,
  /// a completed decision, or a completed installation takes precedence even
  /// when this method runs after the deadline.
  /// Has no effect while the session is disconnected.
  /// Throws a [StateError] if called recursively, during [captureState], or
  /// from an RPC or spawn handler, including a handler invoked by a local
  /// [callRpc] or [spawn].
  void update() {
    _checkNotRunning();
    final peer = _peer;
    if (peer == null) return;
    _updating = true;
    _batches.begin();
    try {
      _rpcDispatcher.prune();
      _attachments.reconcile();
      for (var event = peer.poll(); event != null; event = peer.poll()) {
        _handle(event);
        if (_peer != peer) return;
      }
      _applyAdmissions();
      if (_peer != peer) return;
      _delivery.drain();
      if (_peer != peer) return;
      _states.apply();
      if (_peer != peer) return;
      _inputs.simulate();
      if (_peer != peer) return;
      _attachments.flush();
      if (_peer != peer) return;
      _install();
      if (_peer != peer) return;
      _drainHeld();
      if (_peer != peer) return;
      _ping();
      if (_peer != peer) return;
      _enforceDeadlines();
    } finally {
      try {
        _batches.end();
      } finally {
        _updating = false;
      }
    }
  }

  /// Samples the synchronized properties that this peer writes, and sends
  /// the fields that are due: the authority-written fields of the entities
  /// it is the authority of, and the owner-written fields of the entities
  /// it owns. A client first sends the inputs that its [Predictor]s
  /// recorded since it last sent.
  ///
  /// Call this after gameplay has updated those properties, as
  /// `MultiplayerScope` does after `captureNetworkState`. Each
  /// [MultiplayerSynchronizer] samples at most once per interval of the
  /// session's clock, however often this runs, and only while its attachment
  /// is ready. A host sends each change to every joined client that sees the
  /// entity; a client sends it to the host, which relays it to the other
  /// clients that see the entity. State for a congested peer waits,
  /// replaced by newer values, as [stateBackpressure] describes. Failures
  /// are reported as [PropertySyncFailed] events. Has no effect unless
  /// hosting or ready. State from multiple entities may share a packet when
  /// its delivery mode and channel match. Packets flush before this returns.
  /// Throws a [StateError] if called recursively, during
  /// [update], or from an RPC or spawn handler.
  void captureState() {
    _checkNotRunning();
    if (_state != SessionState.hosting && _state != SessionState.ready) return;
    _batches.begin();
    try {
      _inputs.send();
      if (_peer == null) return;
      _states.capture();
      _drainHeld();
    } finally {
      _batches.end();
    }
  }

  void _checkNotRunning() {
    if (_updating ||
        _states.isCapturing ||
        _rpcDispatcher.isInvoking ||
        _spawns.isInvoking ||
        _visibility.isFiltering) {
      throw StateError('A session update or handler is already running.');
    }
  }

  /// Removes and returns the oldest pending event, or returns `null` if
  /// there is none.
  SessionEvent? poll() => _events.isEmpty ? null : _events.removeFirst();

  /// Attaches an entity to a local lifecycle whose readiness may be delayed.
  ///
  /// The predicates are checked during [update] and before dispatch. They must
  /// synchronously report whether this attachment still belongs to its local
  /// lifecycle and whether it may handle RPCs. A false [isValid] disposes the
  /// attachment permanently; false [isReady] retains accepted calls within
  /// [pendingRpcLimits]. Readiness marks a pending registry entity ready.
  ///
  /// Bind handlers through the returned attachment. All its local calls run
  /// during [update], including calls to an already ready entity from the host.
  /// An entity may have one live attachment and no existing unmanaged bindings.
  /// Throws [ArgumentError] for a foreign or removed entity, and [StateError]
  /// for a duplicate attachment or conflicting unmanaged bindings.
  EntityAttachment attachEntity(
    NetworkEntity entity, {
    required bool Function() isReady,
    required bool Function() isValid,
  }) => _attachments.attach(entity, isReady: isReady, isValid: isValid);

  /// Binds [handler] to a registered [rpc] on this registry's [entity].
  ///
  /// A pending entity may be bound before it is ready. Calls run only while
  /// the entity is ready and the returned binding has not been disposed.
  /// Duplicate live bindings throw a [StateError]; foreign handles or
  /// entities throw an [ArgumentError]. Disconnecting disposes all bindings.
  /// Attached entities must instead use [EntityAttachment.bindRpc].
  RpcBinding bindRpc<T>(
    NetworkEntity entity,
    Rpc<T> rpc,
    RpcHandler<T> handler,
  ) => _rpcDispatcher.bind(entity, rpc, handler);

  /// Invokes [rpc] on [entity], optionally selecting [peer] for [RpcTarget.peer].
  ///
  /// Clients enqueue a request to the host. The host validates permission,
  /// chooses ready destinations, and dispatches locally or enqueues deliveries.
  /// A caller executes only if selected and [Rpc.local] is [RpcLocal.include].
  /// The host rejects a request for an entity that it does not show the
  /// caller, and never delivers a call to a client that does not see the
  /// entity: [RpcTarget.all] leaves such clients out, and the other routes
  /// reject them.
  ///
  /// Returns local queue/dispatch acceptance, not a remote acknowledgement or
  /// gameplay result. On a host, all selected deliveries must be accepted;
  /// a broadcast may partially enqueue before returning false. No selected
  /// destinations returns false. Rejections and handler errors are reported
  /// by [RpcRejected] and [RpcHandlerFailed] events. A client does not send
  /// a call over the RPC's [Rpc.rateLimit] or the schema's
  /// [ClientRateLimits.rpcs], and reports it with [RpcRejection.rateLimited]
  /// instead; the host never limits its own calls.
  ///
  /// Throws [StateError] unless hosting or ready, and [ArgumentError] for a
  /// foreign RPC handle or payload that cannot make a codec/wire round trip.
  /// Unattached local host handlers run during this call. Attached handlers
  /// always run in [update], after their lifecycle reports ready. A pending
  /// attached entity may accept calls before its component is ready.
  bool callRpc<T>(
    NetworkEntity entity,
    Rpc<T> rpc,
    T payload, {
    PeerId? peer,
  }) => _rpcDispatcher.call(entity, rpc, payload, peer: peer);

  /// The entity of the static [entity] declared in the schema, in the current
  /// session.
  ///
  /// Each session registers the schema's static entities when it starts
  /// hosting or joining, before it handles any message, so they exist on
  /// every peer with the same IDs. The host owns them and is their
  /// authority until it transfers one with [transferAuthority]. Like any
  /// entity, each starts pending until an attachment or
  /// [EntityRegistry.markReady] makes it ready. Static entities are not
  /// spawned, so [despawn] does not remove them; they are removed when the
  /// session disconnects, and the next session registers them again.
  ///
  /// Throws an [ArgumentError] for a foreign [entity] handle, and a
  /// [StateError] while the session is disconnected.
  NetworkEntity staticEntity(StaticEntity entity) {
    if (!identical(_schema.staticEntityDefinition(entity.id), entity)) {
      throw ArgumentError.value(
        entity,
        'entity',
        'must belong to the session schema',
      );
    }
    return _staticEntities[entity] ??
        (throw StateError('The session is disconnected.'));
  }

  /// Spawns a replicated entity of [type], built from [data], on the host and
  /// the clients that see it.
  ///
  /// Only a hosting session spawns entities. It allocates the entity ID,
  /// decides which joined clients see the entity, including clients that
  /// are still synchronizing, sends them the spawn record with a new
  /// replication revision, and then calls the handler bound to [type] with
  /// [bindSpawn], if any. The visibility filters run before that handler.
  /// Clients that join later receive the entity in their baseline if they
  /// see it, and clients that see it later as it comes into their view. The
  /// returned entity starts pending; an attachment or
  /// [EntityRegistry.markReady] makes it ready.
  ///
  /// [owner] controls the entity's input and must be the host or a joined
  /// client. [authority] must be the host or [owner]; [transferAuthority]
  /// can move it to another peer later. A [parent] must be a replicated
  /// entity of this session; despawning it also despawns this entity.
  /// [onOwnerLeft] decides what happens to the entity when a client [owner]
  /// leaves. [publicVisibility] is the entity's initial public visibility;
  /// see [setPublicVisibility].
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for a foreign [type] handle, invalid
  /// metadata, or [data] that cannot make a codec and wire round trip.
  /// Nothing is spawned when it throws.
  NetworkEntity spawn<T>(
    SpawnType<T> type,
    T data, {
    PeerId owner = PeerId.host,
    PeerId authority = PeerId.host,
    NetworkEntity? parent,
    OwnerLeftPolicy onOwnerLeft = OwnerLeftPolicy.keep,
    bool publicVisibility = true,
  }) => _spawns.spawn(
    type,
    data,
    owner: owner,
    authority: authority,
    parent: parent,
    onOwnerLeft: onOwnerLeft,
    publicVisibility: publicVisibility,
  );

  /// Despawns the replicated [entity] and its descendants on every peer.
  ///
  /// Only a hosting session despawns entities. It sends a single despawn
  /// record, with a new replication revision, to every joined client that
  /// sees the entity, then calls the bound despawn handlers, children
  /// before their parents. Returns `false`, sending nothing, if this
  /// session's [entity] was already removed, so reacting to a despawn
  /// cannot echo another one.
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for an entity of another registry, or a
  /// live one that was not spawned.
  bool despawn(NetworkEntity entity) => _spawns.despawn(entity);

  /// Transfers the authority of the replicated or static [entity] to
  /// [authority], on every peer.
  ///
  /// Only a hosting session transfers authority. The host applies the
  /// transfer at once, then replicates it to every joined client in
  /// revision order, after the state that preceded it. A joining client
  /// receives each entity's current authority in its baseline. Every peer
  /// reports the change as an [AuthorityChanged] event while applying it.
  ///
  /// Each authority-written field keeps a single writer. A client that the
  /// transfer makes, or stops being, the authority acknowledges the
  /// transfer as it applies it. The host drops the authority-written state
  /// that such a client sent before its acknowledgement, without reporting
  /// it: state that the previous authority sent before it learned of the
  /// transfer, and state that a new authority sent before applying it. The
  /// new authority's synchronizer then samples its local state, and every
  /// other synchronizer applies the values received from it. Owner-written
  /// fields keep their writer, and the host keeps accepting them from the
  /// entity's owner throughout. RPCs keep their routing: from the transfer
  /// on, the host checks [RpcCaller.authority] and selects
  /// [RpcTarget.authority] with the new authority.
  ///
  /// When a client that is the authority of an entity leaves, and the
  /// entity's [OwnerLeftPolicy] keeps it, the host takes the authority back
  /// with a transfer to itself. This includes a new authority that leaves
  /// before acknowledging its transfer. A previous authority that leaves
  /// during a transfer does not affect it.
  ///
  /// The authority of a replicated entity always sees it. The host first
  /// shows the entity, and its ancestors, to a client [authority] that does
  /// not see it, and replicates the transfer to the clients that see the
  /// entity. A previous client authority then keeps seeing the entity only
  /// as its visibility decides; see [isVisibleTo].
  ///
  /// [authority] must be the host or a ready client. Returns `false`,
  /// changing nothing, if it is already the entity's authority.
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for an entity that is not a live
  /// replicated or static entity of this session, or for an [authority]
  /// that is neither the host nor a ready client.
  bool transferAuthority(NetworkEntity entity, PeerId authority) =>
      _authorities.transfer(entity, authority);

  /// Transfers the ownership of the replicated or static [entity] to
  /// [owner], on every peer, and with [withAuthority], its authority too.
  ///
  /// Only a hosting session transfers ownership. The host applies the
  /// transfer at once, then replicates it to every joined client in
  /// revision order, after the state that preceded it, as a single change
  /// even when it moves the authority too. A joining client receives each
  /// entity's current owner in its baseline. Every peer reports the change
  /// as an [OwnerChanged] event while applying it, preceded by an
  /// [AuthorityChanged] event if the authority moved with it.
  ///
  /// The entity keeps a single owner. A client that the transfer makes, or
  /// stops being, the owner or the authority acknowledges the transfer as
  /// it applies it. Until then, the host drops what such a client sent
  /// before applying it, without reporting it: its inputs, its
  /// owner-written state, and, if the authority moved, its
  /// authority-written state. The previous owner stops sending inputs and
  /// owner-written fields, and the host sends it the owner-written values
  /// it accepted from it. Owner-only RPCs and owner-written state that the
  /// previous owner sends after it applied the transfer are rejected, as
  /// they are from any peer that is not the owner. From the transfer on,
  /// the host checks [RpcCaller.owner] and selects [RpcTarget.owner] with
  /// the new owner.
  ///
  /// With [EntityAttachment.predict], the entity's input stream starts
  /// over: the previous owner drops the inputs that the host has not
  /// applied and follows the authority's state, the host forgets the
  /// inputs it received, and the new owner numbers its inputs from 1 and
  /// predicts from the latest authoritative state. The new owner's
  /// synchronizer applies the latest owner-written values it received
  /// before it samples its own.
  ///
  /// Ownership and authority are separate roles: without [withAuthority],
  /// the authority stays with its peer. The entity's owner predicts and
  /// sends inputs only while the host or the owner itself is the
  /// authority, so for an entity whose owner is also its authority, such
  /// as a client-authoritative avatar, set [withAuthority] to hand both
  /// over together. Transferring only the ownership of such an entity
  /// leaves the previous owner its authority.
  ///
  /// The entity's [OwnerLeftPolicy] applies to its owner at the time it
  /// leaves. A new owner that leaves before acknowledging the transfer
  /// leaves as the entity's owner, so the policy applies to the entity. A
  /// previous owner that leaves during a transfer does not affect it.
  /// Peer IDs are never reused, so a client that joins again as a new peer
  /// can reclaim an entity kept with [OwnerLeftPolicy.keep] only through a
  /// transfer. A client that resumes keeps its entities instead; see
  /// [SessionTimeouts.resume].
  ///
  /// The owner of a replicated entity always sees it. The host first shows
  /// the entity, and its ancestors, to a client [owner] that does not see
  /// it. A previous client owner then keeps seeing the entity only as its
  /// visibility decides; see [isVisibleTo]. The entity's descendants keep
  /// their owners; transfer each one that should move with it.
  ///
  /// [owner] must be the host or a ready client. Returns `false`, changing
  /// nothing, if it is already the entity's owner and, with
  /// [withAuthority], its authority. If it is the owner but not the
  /// authority, [withAuthority] transfers the authority alone, as
  /// [transferAuthority] does.
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for an entity that is not a live
  /// replicated or static entity of this session, or for an [owner] that
  /// is neither the host nor a ready client.
  bool transferOwnership(
    NetworkEntity entity,
    PeerId owner, {
    bool withAuthority = false,
  }) => _ownership.transfer(entity, owner, withAuthority);

  /// Whether the replicated or static [entity] is visible to [peer]: whether
  /// [peer] has the entity.
  ///
  /// The host sees every entity, and every client sees the static entities.
  /// A client sees a replicated entity while the host shows it to the
  /// client, and the host decides what each client sees:
  ///
  /// 1. A client always sees the entities that it owns or is the authority
  ///    of, and their ancestors.
  /// 2. Otherwise, it never sees an entity whose parent it does not see.
  /// 3. Otherwise, the client's own visibility of the entity, set with
  ///    [setVisibilityFor], decides.
  /// 4. Without one, the client sees the entity if its public visibility,
  ///    set with [setPublicVisibility] or when it was spawned, is `true`,
  ///    and every filter added with [addVisibilityFilter] accepted it.
  ///
  /// The host shows an entity that comes into a client's view as in a
  /// baseline: it sends the client the entity's spawn record, then its
  /// latest values, so the client's spawn handler runs and its synchronizer
  /// starts from the current state. An entity that leaves a client's view
  /// is despawned for that client, with its descendants, and the client's
  /// despawn handler runs. Meanwhile, the client receives none of the
  /// entity's state and RPCs. When the entity comes into view again, the
  /// client registers it under the same ID, as a new [NetworkEntity].
  /// RPCs are moments, so a client never receives those it missed.
  ///
  /// Returns `false` for a [peer] that is not a client of this host.
  ///
  /// Throws a [StateError] unless hosting, and an [ArgumentError] for an
  /// entity that is not a live replicated or static entity of this session.
  bool isVisibleTo(NetworkEntity entity, PeerId peer) =>
      _visibility.isVisibleTo(entity, peer);

  /// Sets whether the replicated [entity] is visible to the clients that
  /// have no visibility of their own for it, with the filters' agreement.
  ///
  /// An entity's public visibility starts as the `publicVisibility` that
  /// [spawn] was given, `true` by default. The host shows and hides the
  /// entity for the affected clients at once, using the filters' latest
  /// decisions; see [isVisibleTo].
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for an entity that is not a live
  /// replicated entity of this session.
  void setPublicVisibility(NetworkEntity entity, bool visible) =>
      _visibility.setPublic(entity, visible);

  /// Sets whether the replicated [entity] is visible to the client [peer],
  /// regardless of the entity's public visibility and the filters, or with
  /// `null`, removes the client's own visibility of the entity.
  ///
  /// The host shows or hides the entity for [peer] at once. A client keeps
  /// its own visibility of the entity until it leaves or the entity
  /// despawns, including while it is suspended, when the host shows or
  /// hides the entity once the client resumes. It always sees the entities that it owns or is the authority
  /// of, and never an entity whose parent it does not see; see
  /// [isVisibleTo].
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for an entity that is not a live
  /// replicated entity of this session, or for a [peer] that is not a
  /// client of this host.
  void setVisibilityFor(NetworkEntity entity, PeerId peer, bool? visible) =>
      _visibility.setFor(entity, peer, visible);

  /// Adds [filter], which together with the other filters decides which
  /// clients see the replicated entities whose visibility is public.
  ///
  /// A client sees such an entity only if every filter returns `true` for
  /// the entity and the client. The host runs the filters for an entity and
  /// each client when it spawns the entity, for each entity and a client
  /// when the client joins, and for the entities and clients that
  /// [updateVisibility] names. It keeps their decisions until then, so a
  /// filter added or removed changes nothing before the next of those.
  ///
  /// The filters run synchronously on the host and must not change the
  /// session: spawning, despawning, transferring authority, or changing
  /// visibility from a filter throws a [StateError]. For a new entity, they
  /// run before the host's spawn handler, so a filter that keeps entity data
  /// in components may not know the entity yet. A filter that throws
  /// rejects the entity for that client, and the session reports a
  /// [VisibilityFilterFailed] event.
  ///
  /// Filters stay added across session restarts until they are removed.
  /// Adding a filter again has no effect. Throws a [StateError] if called
  /// from a filter.
  void addVisibilityFilter(VisibilityFilter filter) =>
      _visibility.addFilter(filter);

  /// Removes [filter], and returns whether it was added.
  ///
  /// The filters' decisions remain until [updateVisibility] or another
  /// evaluation runs them again; see [addVisibilityFilter]. Throws a
  /// [StateError] if called from a filter.
  bool removeVisibilityFilter(VisibilityFilter filter) =>
      _visibility.removeFilter(filter);

  /// Runs the visibility filters for every replicated entity and every
  /// client, or only [peer], then shows and hides entities as their
  /// visibility now decides.
  ///
  /// Call it whenever the filters may decide differently, for example a few
  /// times per second for filters that depend on distances. Entities and
  /// their descendants that leave a client's view are despawned for it
  /// first; then the entities that come into view are shown, parents first.
  ///
  /// Throws a [StateError] unless hosting, or if called from a visibility
  /// filter, and an [ArgumentError] for a [peer] that is not a client of
  /// this host.
  void updateVisibility({PeerId? peer}) => _visibility.update(peer);

  /// Binds handlers that create and release the local representation of
  /// replicated entities of [type], such as their components.
  ///
  /// [onSpawn] runs at once for each live entity of [type], in spawn order,
  /// then for each one spawned while the binding is live: on the host inside
  /// [spawn], and on a client during [update], as the spawn record is
  /// applied. A handler can therefore attach an entity before RPCs that
  /// arrive in the same update are dispatched. [onDespawn] runs when one of
  /// those entities is despawned, including by its owner's departure or the
  /// end of the session. Each handler receives its own copy of the
  /// construction data. Handler exceptions are reported as
  /// [SpawnHandlerFailed] events.
  ///
  /// A joining client reports ready only once the entities of its baseline
  /// are ready, so [onSpawn] must attach them, as a component does, or mark
  /// them ready. If [onSpawn] throws for a baseline entity that is not ready
  /// yet, the client leaves with [DisconnectReason.bootstrapFailed].
  ///
  /// A type has at most one live binding. Bindings survive session restarts
  /// until they are disposed. Throws an [ArgumentError] for a foreign [type]
  /// handle and a [StateError] if [type] already has a live binding.
  SpawnBinding bindSpawn<T>(
    SpawnType<T> type, {
    required SpawnHandler<T> onSpawn,
    DespawnHandler? onDespawn,
  }) => _spawns.bind(type, onSpawn: onSpawn, onDespawn: onDespawn);

  /// Advances the replication [revision] for a new replicated change, and
  /// returns it.
  ///
  /// Throws a [StateError] if all wire-safe revision numbers have been used.
  int _nextRevision() {
    if (_revision == IntCodec.maxSafe) {
      throw StateError('No replication revisions are left in this session.');
    }
    return ++_revision;
  }

  /// Throws a [StateError] if no replication revision is left for another
  /// change, before the change is made.
  void _checkRevisionsLeft() {
    if (_revision == IntCodec.maxSafe) {
      throw StateError('No replication revisions are left in this session.');
    }
  }

  /// Sends a membership, spawn, despawn, authority, or ownership [message]
  /// with a new
  /// revision to every joined client except [except], or only to those
  /// among [to], then removes the clients whose transports refused it.
  /// Returns the message's revision.
  ///
  /// Each client's held state is sent first, so the message follows it. The
  /// revision is taken afterward, so it exceeds the revisions of that state.
  /// Removal waits until every client has been offered the message, so the
  /// cleanup of a departure never interleaves with it.
  int _replicate(ProtocolMessage message, {_Remote? except, Set<PeerId>? to}) {
    final refused = <_Remote>[];
    final remotes = [
      for (final MapEntry(key: peer, value: remote) in _peers.entries)
        if (!identical(remote, except) && (to?.contains(peer) ?? true)) remote,
    ];
    for (final remote in remotes) {
      if (!_flush(remote, all: true)) refused.add(remote);
    }
    final revision = _nextRevision();
    for (final remote in remotes) {
      if (refused.contains(remote)) continue;
      if (!_transmit(remote, message, revision: revision)) refused.add(remote);
    }
    refused.forEach(_refused);
    return revision;
  }

  /// Sends a state [message] about [entity], whose fields encode as [fields],
  /// to every joined client that sees [entity] except [except], with a new
  /// revision.
  ///
  /// Independent state takes a revision only if a client that is not ready
  /// yet receives it on the control channel, and those clients share it.
  /// Clients with held state or a congested connection hold the message
  /// instead; see [stateBackpressure].
  void _replicateState(
    NetworkEntity entity,
    StateMessage message,
    Map<FieldId, Uint8List> fields, {
    _Remote? except,
  }) {
    var revision = _delivery.independent(message) ? null : _nextRevision();
    final refused = <_Remote>[];
    final audience = _visibility.audience(entity);
    for (final MapEntry(key: peer, value: remote) in _peers.entries.toList()) {
      if (identical(remote, except) || !(audience?.contains(peer) ?? true)) {
        continue;
      }
      if (remote.held.isNotEmpty || _congested(remote)) {
        _hold(remote, entity, message, fields);
        continue;
      }
      if (!_delivery.sequenced(remote, message)) revision ??= _nextRevision();
      if (!_delivery.transmitState(remote, message, revision: revision)) {
        refused.add(remote);
      }
    }
    refused.forEach(_refused);
  }

  /// Sends a state [message] about [entity] from a client to the host
  /// [remote], or holds it if the connection is congested. Returns `false`
  /// if the transport refused it, which removes [remote].
  bool _sendState(
    _Remote remote,
    NetworkEntity entity,
    StateMessage message,
    Map<FieldId, Uint8List> fields,
  ) {
    if (remote.held.isNotEmpty || _congested(remote)) {
      _hold(remote, entity, message, fields);
      return true;
    }
    if (_delivery.transmitState(remote, message)) return true;
    _refused(remote);
    return false;
  }

  /// Whether [remote]'s outgoing queue reached [stateBackpressure].
  bool _congested(_Remote remote) =>
      !stateBackpressure.accepts(_batches.outgoing(remote), 0);

  /// Holds state [message] for [remote], replacing the held values of the
  /// same fields of [entity] and moving its entry behind the others.
  ///
  /// Each message carries the fields of one writer, sampled on its clock,
  /// so the entity's owner-written and authority-written fields are held
  /// in separate entries.
  void _hold(
    _Remote remote,
    NetworkEntity entity,
    StateMessage message,
    Map<FieldId, Uint8List> fields,
  ) {
    final key = (
      entity: entity.id,
      writer: _states.writerOf(message.values.keys.first),
    );
    final previous = remote.held.remove(key);
    if (previous != null) {
      remote.coalescedStates++;
      _coalescedStates++;
    }
    // Each value keeps the applied input that accompanied it.
    final inputs = {...?previous?.inputs}
      ..removeWhere((field, _) => fields.containsKey(field));
    if (message.inputSequence case final input?) {
      for (final field in fields.keys) {
        inputs[field] = input;
      }
    }
    // Only a writer's samples and their relays are held, and they all
    // carry a sample time.
    remote.held[key] = _HeldState(
      entity,
      {...?previous?.fields, ...fields},
      message.sampledAt!,
      inputs,
    );
  }

  /// Sends [remote]'s held state, oldest entry first: all of it, or as long
  /// as its connection is not congested. A host gives each message a new
  /// revision, which keeps its revisions increasing for that client.
  ///
  /// State for entities removed in the meantime, or hidden from [remote], is
  /// dropped. Returns `false` if the transport refused a message; the caller
  /// then removes [remote] with [_refused].
  bool _flush(_Remote remote, {required bool all}) {
    while (remote.held.isNotEmpty && (all || !_congested(remote))) {
      final held = remote.held.remove(remote.held.keys.first)!;
      final entity = held.entity;
      if (!identical(registry[entity.id], entity) ||
          entity.state == EntityState.removed ||
          !_visibility.sees(remote.peer!, entity)) {
        continue;
      }
      for (final message in _states._messages(
        entity,
        held.fields,
        sampledAt: held.sampledAt,
        inputs: held.inputs,
      )) {
        if (!_delivery.transmitState(remote, message)) return false;
      }
    }
    return true;
  }

  /// Sends the held state of every peer whose connection is no longer
  /// congested.
  void _drainHeld() {
    for (final remote in _peers.values.toList()) {
      if (remote.held.isEmpty || _flush(remote, all: false)) continue;
      _refused(remote);
      if (_peer == null) return;
    }
  }

  /// Removes the client [peer], telling it that it was kicked. A suspended
  /// client leaves at once, without being told.
  ///
  /// Returns whether [peer] was a client of this host.
  bool kick(PeerId peer) {
    if (_isHost && _suspended.containsKey(peer)) {
      _suspended.remove(peer);
      _leave(peer, DisconnectReason.kicked);
      return true;
    }
    final remote = _isHost ? _peers[peer] : null;
    if (remote == null) return false;
    _drop(remote, DisconnectReason.kicked, notify: true);
    return true;
  }

  /// Closes the session and its peer.
  ///
  /// A host removes every client, without despawning their entities or
  /// taking back their authority for each other first. Closing a
  /// disconnected session has no effect.
  void close() {
    if (_peer == null) return;
    if (_isHost) {
      for (final remote in _remotes.values.toList()) {
        _drop(remote, DisconnectReason.closed, release: false);
      }
      for (final peer in _suspended.keys.toList()) {
        _suspended.remove(peer);
        _leave(peer, DisconnectReason.closed, release: false);
      }
    }
    _disconnect(DisconnectReason.closed);
  }

  void _start(MultiplayerPeer peer, {required bool isHost}) {
    if (_state != SessionState.disconnected) {
      throw StateError('The session is already ${_state.name}.');
    }
    _delivery.checkCapabilities(peer.capabilities);
    _peer = peer;
    _isHost = isHost;
    _rejectionReason = null;
    _joinRequest = null;
    _ticket = null;
    _suspended.clear();
    _revision = 0;
    _nextClient = 2;
    _nextGeneration = 1;
    _staleMessages = 0;
    _obsoleteMessages = 0;
    _sent.clear();
    _received.clear();
    _coalescedStates = 0;
    _rpcDispatcher.clear();
    _membership.clear();
    _spawns.clear();
    _authorities.clear();
    _ownership.clear();
    _states.clear();
    _inputs.clear();
    _delivery.clear();
    _batches.clear();
    registry.clear();
    _staticEntities.clear();
    // Every peer of the session takes the same IDs for the static entities,
    // before handling any message that could refer to them.
    for (final entity in _schema.staticEntities) {
      _staticEntities[entity] = registry.create(
        owner: PeerId.host,
        authority: PeerId.host,
      );
    }
  }

  void _handle(PeerEvent event) {
    switch (event) {
      case ConnectionOpened(:final connection):
        _opened(connection);
      case MessageReceived(
        :final connection,
        :final message,
        :final mode,
        :final channel,
      ):
        final remote = _remotes[connection];
        if (remote != null) _receive(remote, message, mode, channel);
      case ConnectionClosed(:final connection, :final reason):
        final remote = _remotes[connection];
        if (remote != null) {
          _drop(remote, _closeReason(reason));
        } else if (!_isHost) {
          // The connection to the host closed before it opened.
          _disconnect(_closeReason(reason));
        }
    }
  }

  void _opened(PeerConnection connection) {
    if (_isHost) {
      _remotes[connection] = _Remote(
        connection,
        deadline: _clock.now + timeouts.handshake,
      );
      return;
    }
    final remote = _remotes[connection] = _Remote(
      connection,
      deadline: _joinDeadline,
    );
    remote.helloSentAt = _clock.now;
    final ticket = _ticket;
    if (!_send(
      remote,
      HelloMessage(
        fingerprint: _schema.fingerprint,
        request: _joinRequest,
        resume: ticket == null
            ? null
            : (peer: ticket.peer, token: ticket._token),
      ),
    )) {
      return;
    }
    _joinRequest = null;
    _setState(SessionState.handshaking);
  }

  void _receive(
    _Remote remote,
    Uint8List bytes,
    DeliveryMode mode,
    int channel,
  ) {
    final List<Uint8List> messages;
    final List<MessageEnvelope> envelopes;
    try {
      messages = _batches.codec.decode(bytes);
      // Validate every child before allowing any to affect the session.
      envelopes = [for (final message in messages) _codec.decode(message)];
    } on ProtocolException catch (error) {
      _count(remote.received, _received, null, bytes.length);
      _drop(
        remote,
        error.code == ProtocolErrorCode.unsupportedVersion
            ? DisconnectReason.versionMismatch
            : DisconnectReason.protocolViolation,
        notify: true,
      );
      return;
    }
    for (var i = 0; i < envelopes.length; i++) {
      final envelope = envelopes[i];
      final share =
          bytes.length ~/ envelopes.length +
          (i < bytes.length % envelopes.length ? 1 : 0);
      _count(remote.received, _received, envelope.message.kind, share);
    }
    if (envelopes.length > 1 &&
        envelopes.any(
          (envelope) =>
              envelope.generation == remote.generation &&
              !_delivery._valid(envelope.message, (
                mode: mode,
                channel: channel,
              )),
        )) {
      _drop(remote, DisconnectReason.protocolViolation, notify: true);
      return;
    }
    for (var i = 0; i < envelopes.length; i++) {
      if (_remotes[remote.connection] != remote) break;
      final envelope = envelopes[i];
      // A welcome assigns the connection's generation.
      final assigning =
          !_isHost &&
          remote.state == _RemoteState.handshaking &&
          envelope.message is WelcomeMessage;
      if (!assigning && envelope.generation != remote.generation) {
        _staleMessages++;
        continue;
      }
      if (remote.peer != null) remote.lastReceivedAt = _clock.now;
      _delivery.receive(remote, envelope, mode, channel, messages[i].length);
    }
  }

  void _dispatch(_Remote remote, MessageEnvelope envelope) {
    if (_isHost) {
      _receiveFromClient(remote, envelope);
    } else {
      _receiveFromHost(remote, envelope);
    }
  }

  void _receiveFromClient(_Remote remote, MessageEnvelope envelope) {
    switch ((remote.state, envelope.message)) {
      case (_, GoodbyeMessage(:final reason)):
        _drop(remote, _goodbyeReason(reason));
      case (
        _RemoteState.synchronizing || _RemoteState.ready,
        PingMessage(:final sequence),
      ):
        _answer(remote, sequence);
      case (
        _RemoteState.synchronizing || _RemoteState.ready,
        PongMessage(:final sequence),
      ):
        _pong(remote, sequence, null);
      case (
        _RemoteState.handshaking,
        HelloMessage(:final fingerprint, :final request, :final resume),
      ):
        if (fingerprint == _schema.fingerprint) {
          _requestAdmission(remote, request, resume);
        } else {
          _drop(remote, DisconnectReason.schemaMismatch, notify: true);
        }
      case (_RemoteState.synchronizing, ReadyMessage())
          when envelope.revision >= remote.baseline &&
              envelope.revision <= _revision:
        // The client acknowledges the latest revision it applied: its
        // baseline, or a later change sent while it installed the baseline.
        final resumed = remote.resuming != null;
        remote
          ..state = _RemoteState.ready
          ..deadline = null
          ..resuming = null;
        if (resumed) {
          _emit(PeerResumed(remote.peer!));
          _membership.resumed(remote);
        } else {
          _emit(PeerReady(remote.peer!));
          _membership.ready(remote);
        }
      case (_RemoteState.ready, RpcMessage message):
        final rpc = _schema.rpcDefinition(message.rpc);
        final exceeded = rpc == null
            ? null
            : remote.limits.spendRpc(rpc, _schema.clientRateLimits, _clock.now);
        if (_withinLimits(
          remote,
          exceeded,
          () => _rpcDispatcher._reject(
            message.entity,
            message.rpc,
            remote.peer!,
            RpcRejection.rateLimited,
          ),
        )) {
          _rpcDispatcher.route(remote.peer!, message);
        }
      // A client sends only state that it sampled, with its sample time,
      // and never reports applied inputs.
      case (
        _RemoteState.ready,
        StateMessage(:final entity, sampledAt: _?, inputSequence: null),
      ):
        final exceeded = remote.limits.spendState(
          registry[entity],
          _schema.clientRateLimits,
          _clock.now,
        );
        if (_withinLimits(
          remote,
          exceeded,
          () => _emit(
            StateRejected(
              entity: entity,
              sender: remote.peer!,
              reason: StateRejection.rateLimited,
            ),
          ),
        )) {
          _states.receive(remote.peer!, envelope, origin: remote);
        }
      case (_RemoteState.ready, InputMessage message):
        _inputs.receive(remote.peer!, message);
      // A client that is still synchronizing may lose the authority of an
      // entity it owns.
      case (
        _RemoteState.synchronizing || _RemoteState.ready,
        AuthorityAckMessage message,
      ):
        if (!_authorities.acknowledge(
          remote.peer!,
          message,
          envelope.revision,
        )) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      // A client that is still synchronizing may lose the ownership of an
      // entity.
      case (
        _RemoteState.synchronizing || _RemoteState.ready,
        OwnershipAckMessage message,
      ):
        if (!_ownership.acknowledge(remote.peer!, message, envelope.revision)) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      default:
        _drop(remote, DisconnectReason.protocolViolation, notify: true);
    }
  }

  /// Whether a message from the client [remote] is within its rate limits;
  /// otherwise, [reject]s the message or drops [remote], as the [exceeded]
  /// limit's action says.
  bool _withinLimits(
    _Remote remote,
    RateLimitAction? exceeded,
    void Function() reject,
  ) {
    switch (exceeded) {
      case null:
        return true;
      case RateLimitAction.drop:
        reject();
      case RateLimitAction.disconnect:
        _drop(remote, DisconnectReason.rateLimited, notify: true);
    }
    return false;
  }

  /// Validates a hello before consulting application code. A reserved ID
  /// stays separate from membership until the decision is applied.
  ///
  /// A client that presents a valid [resume] token is resumed instead.
  void _requestAdmission(
    _Remote remote,
    Object? wire,
    ({PeerId peer, String token})? resume,
  ) {
    final Object? data;
    try {
      final entry = _schema.joinRequest;
      if (entry == null && wire != null) {
        throw const ProtocolException(
          ProtocolErrorCode.invalidValue,
          'The schema does not accept join request data.',
        );
      }
      data = entry?.decode(wire);
    } on ProtocolException {
      _drop(remote, DisconnectReason.protocolViolation, notify: true);
      return;
    }
    if (resume != null && _resume(remote, resume.peer, resume.token)) return;
    if (!admitting) {
      _drop(remote, DisconnectReason.notAdmitting, notify: true);
      return;
    }
    final peer = PeerId(_nextClient++);
    remote
      ..candidate = peer
      ..state = _RemoteState.admitting;
    final handler = onJoinRequest;
    if (handler == null) {
      _welcome(remote);
      return;
    }
    final FutureOr<Admission> result;
    try {
      result = handler(JoinRequest(peer: peer, data: data));
    } on Object catch (error, stackTrace) {
      _failAdmission(remote, error, stackTrace);
      _applyAdmission(remote);
      return;
    }
    if (result is Future<Admission>) {
      unawaited(
        result.then<void>(
          (decision) => _recordAdmission(remote, decision),
          onError: (Object error, StackTrace stackTrace) =>
              _failAdmission(remote, error, stackTrace),
        ),
      );
    } else {
      _recordAdmission(remote, result);
      _applyAdmission(remote);
    }
  }

  bool _awaitingAdmission(_Remote remote) =>
      identical(_remotes[remote.connection], remote) &&
      remote.state == _RemoteState.admitting;

  void _recordAdmission(_Remote remote, Admission decision) {
    if (_awaitingAdmission(remote)) remote.admission = decision;
  }

  void _failAdmission(_Remote remote, Object error, StackTrace stackTrace) {
    if (!_awaitingAdmission(remote)) return;
    remote
      ..admission = Admission.reject()
      ..admissionFailure = AdmissionFailed(
        peer: remote.candidate!,
        error: error,
        stackTrace: stackTrace,
      );
  }

  /// Future callbacks only store their result; membership and events change
  /// at an update boundary, after queued disconnects have been handled.
  void _applyAdmissions() {
    for (final remote in _remotes.values.toList()) {
      _applyAdmission(remote);
    }
  }

  void _applyAdmission(_Remote remote) {
    final decision = remote.admission;
    if (decision == null || !_awaitingAdmission(remote)) return;
    remote.admission = null;
    if (remote.admissionFailure case final failure?) {
      remote.admissionFailure = null;
      _emit(failure);
    }
    if (decision.isAdmitted) {
      _welcome(remote);
    } else {
      _drop(
        remote,
        DisconnectReason.rejected,
        notify: true,
        detail: decision.reason,
      );
    }
  }

  /// Resumes the suspended client [peer] on [remote], whose hello presented
  /// [token]. Returns `false` if the client is to join as a new peer
  /// instead.
  ///
  /// A client may reconnect before the host notices that its previous
  /// connection broke, so a valid token for a client that is still
  /// connected suspends that client first, closing its previous connection.
  bool _resume(_Remote remote, PeerId peer, String token) {
    if (timeouts.resume == null) return false;
    final current = _peers[peer];
    if (current != null &&
        _acceptsToken(current.resuming?.tokens ?? [?current.token], token)) {
      _drop(current, DisconnectReason.transportError);
      // Replicating the suspension may have removed this client too.
      if (!identical(_remotes[remote.connection], remote)) return true;
    }
    final suspension = _suspended[peer];
    if (suspension == null || !suspension.accepts(token)) return false;
    _suspended.remove(peer);
    // The client numbers its inputs and samples from the start again.
    for (final entity in registry.entities.toList()) {
      if (entity.owner == peer) _states.ownerTransferred(entity, peer);
      if (entity.authority == peer) _states.transferred(entity, peer);
    }
    remote
      ..candidate = peer
      ..state = _RemoteState.admitting
      ..resuming = _Suspension(
        // The client may not receive its new token.
        tokens: {token},
        deadline: suspension.deadline,
        reason: suspension.reason,
      );
    _welcome(remote);
    return true;
  }

  void _welcome(_Remote remote) {
    final peer = remote.candidate!;
    final resuming = remote.resuming != null;
    // The other clients learn about the new client first, so its baseline
    // follows that change and leaves out any client removed meanwhile. A
    // resuming client is already one of them.
    if (!resuming) _membership.joined(peer);
    remote
      ..peer = peer
      ..generation = _nextGeneration++
      ..baseline = _revision
      ..state = _RemoteState.synchronizing
      ..deadline = _clock.now + timeouts.bootstrap
      ..token = timeouts.resume == null ? null : _tokens.next();
    remote.resuming?.tokens.add(remote.token!);
    _accepted(remote);
    _peers[peer] = remote;
    if (!resuming) _emit(PeerJoined(peer));
    _visibility.joined(remote);
    // A filter may have removed the client or closed the session.
    if (!identical(_peers[peer], remote)) return;
    // The baseline holds the other clients, the live entities that the
    // client sees, and then their latest values.
    if (!_send(
          remote,
          WelcomeMessage(
            peer: peer,
            epoch: _epoch!,
            time: _clock.now,
            resumeToken: remote.token,
          ),
          revision: _revision,
        ) ||
        !_membership.sendBaseline(remote) ||
        !_spawns.sendBaseline(remote) ||
        !_authorities.sendBaseline(remote) ||
        !_ownership.sendBaseline(remote) ||
        !_states.sendBaseline(remote)) {
      return;
    }
    _send(remote, const SyncedMessage(), revision: _revision);
  }

  void _receiveFromHost(_Remote remote, MessageEnvelope envelope) {
    switch ((remote.state, envelope.message)) {
      case (_, GoodbyeMessage(:final reason, :final detail)):
        _drop(remote, _goodbyeReason(reason), detail: detail);
      case (!= _RemoteState.handshaking, PingMessage(:final sequence)):
        _answer(remote, sequence);
      case (
        != _RemoteState.handshaking,
        PongMessage(:final sequence, :final time),
      ):
        _pong(remote, sequence, time);
      case (
            _RemoteState.handshaking,
            WelcomeMessage(
              :final peer,
              :final epoch,
              :final time,
              :final resumeToken,
            ),
          )
          when envelope.generation > 0:
        _ticket = resumeToken == null
            ? null
            : ResumeTicket._(peer, epoch, resumeToken);
        _hostClock.add(
          sentAt: remote.helloSentAt!,
          receivedAt: _clock.now,
          host: time,
        );
        remote
          ..peer = PeerId.host
          ..generation = envelope.generation
          ..state = _RemoteState.synchronizing
          ..deadline = _clock.now + timeouts.bootstrap;
        _accepted(remote);
        _peers[PeerId.host] = remote;
        _localPeer = peer;
        _epoch = epoch;
        _revision = envelope.revision;
        _setState(SessionState.synchronizing);
      case (
            _RemoteState.synchronizing,
            PeerJoinedMessage() || PeerReadyMessage() || PeerSuspendedMessage(),
          )
          when envelope.revision == _revision:
        // A baseline record: a client that joined before this one.
        if (!_membership.apply(envelope.message)) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      case (_RemoteState.synchronizing, SpawnMessage message)
          when envelope.revision == _revision:
        // A baseline record: an entity that existed when the host welcomed
        // this client.
        if (!_spawns.applySpawn(
          message,
          revision: envelope.revision,
          baseline: true,
        )) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      case (_RemoteState.synchronizing, AuthorityMessage message)
          when envelope.revision == _revision:
        // The authority of a static entity that the host transferred.
        if (!_authorities.apply(message, envelope.revision)) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      case (_RemoteState.synchronizing, OwnershipMessage message)
          when envelope.revision == _revision && message.authority == null:
        // The owner of a static entity that the host transferred.
        if (!_ownership.apply(message, envelope.revision)) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        }
      case (_RemoteState.synchronizing, StateMessage())
          when envelope.revision == _revision:
        // Baseline values of an entity.
        _states.receive(PeerId.host, envelope);
      case (_RemoteState.synchronizing, SyncedMessage())
          when envelope.revision == _revision:
        // The whole baseline arrived. Later changes keep arriving while its
        // entities are installed; [_install] reports ready afterward.
        remote.state = _RemoteState.installing;
      case (
        _RemoteState.installing || _RemoteState.ready,
        PeerJoinedMessage() ||
            PeerReadyMessage() ||
            PeerSuspendedMessage() ||
            PeerResumedMessage() ||
            PeerLeftMessage() ||
            SpawnMessage() ||
            DespawnMessage() ||
            AuthorityMessage() ||
            OwnershipMessage() ||
            StateMessage(),
      ):
        if (envelope.revision <= _revision) {
          _obsoleteMessages++;
          return;
        }
        _revision = envelope.revision;
        final consistent = switch (envelope.message) {
          PeerJoinedMessage() ||
          PeerReadyMessage() ||
          PeerSuspendedMessage() ||
          PeerResumedMessage() ||
          PeerLeftMessage() => _membership.apply(envelope.message),
          SpawnMessage message => _spawns.applySpawn(
            message,
            revision: envelope.revision,
          ),
          DespawnMessage message => _spawns.applyDespawn(message),
          AuthorityMessage message => _authorities.apply(
            message,
            envelope.revision,
          ),
          OwnershipMessage message => _ownership.apply(
            message,
            envelope.revision,
          ),
          _ => true,
        };
        if (!consistent) {
          _drop(remote, DisconnectReason.protocolViolation, notify: true);
        } else if (envelope.message is StateMessage) {
          _states.receive(PeerId.host, envelope);
        }
      case (_RemoteState.ready, RpcDeliveryMessage message):
        _rpcDispatcher.deliver(message);
      default:
        _drop(remote, DisconnectReason.protocolViolation, notify: true);
    }
  }

  /// Reports a joining client ready once every live entity of its baseline
  /// is ready, acknowledging the latest revision it applied, or leaves if
  /// the baseline cannot be installed.
  void _install() {
    final remote = _isHost ? null : _peers[PeerId.host];
    if (remote == null || remote.state != _RemoteState.installing) return;
    if (_spawns.baselineFailed) {
      _drop(remote, DisconnectReason.bootstrapFailed, notify: true);
      return;
    }
    // Count entities whose attachments became ready during this update, such
    // as those attached by spawn handlers. Their synchronizers have already
    // received the latest values.
    _attachments.reconcile();
    if (!identical(_peers[PeerId.host], remote) ||
        _spawns.pendingBaselineCount != 0 ||
        !_send(remote, const ReadyMessage(), revision: _revision)) {
      return;
    }
    remote
      ..state = _RemoteState.ready
      ..deadline = null;
    _setState(SessionState.ready);
  }

  /// Starts measuring round trips and idle time for [remote], which was
  /// just accepted.
  void _accepted(_Remote remote) {
    final now = _clock.now;
    remote.lastReceivedAt = now;
    if (pingInterval case final interval?) remote.nextPingAt = now + interval;
  }

  /// Sends a ping to each accepted peer that is due one and has answered
  /// the previous ping.
  ///
  /// Pings and their answers carry no game state, so a refused one leaves
  /// the connection to its transport: a refusing transport reports the
  /// connection closed, after any queued messages that say why.
  void _ping() {
    final now = _clock.now;
    for (final remote in _peers.values.toList()) {
      final due = remote.nextPingAt;
      if (due == null || remote.pingSentAt != null || now < due) continue;
      final sequence = remote.nextPingSequence++;
      if (!_transmit(remote, PingMessage(sequence))) continue;
      remote
        ..pingSequence = sequence
        ..pingSentAt = now;
    }
  }

  /// Answers the ping with [sequence] that [remote] sent.
  ///
  /// As with [_ping], a refusal is left to the transport, so a goodbye
  /// queued after the ping still gives the reason for closing.
  void _answer(_Remote remote, int sequence) =>
      _transmit(remote, PongMessage(sequence, time: _clock.now));

  /// Records the round trip of the ping that [remote] answered with
  /// [sequence], which must be the outstanding one, and on a client, the
  /// host's clock [time] that the answer reports.
  void _pong(_Remote remote, int sequence, Duration? time) {
    final sentAt = remote.pingSentAt;
    if (sentAt == null || sequence != remote.pingSequence) {
      _drop(remote, DisconnectReason.protocolViolation, notify: true);
      return;
    }
    final now = _clock.now;
    if (time != null) {
      _hostClock.add(sentAt: sentAt, receivedAt: now, host: time);
    }
    final roundTrip = now - sentAt;
    final smoothed = remote.smoothedRoundTripTime;
    remote
      ..pingSentAt = null
      ..pingSequence = null
      ..roundTripTime = roundTrip
      ..smoothedRoundTripTime = smoothed == null
          ? roundTrip
          : smoothed + (roundTrip - smoothed) ~/ 8
      ..nextPingAt = pingInterval == null ? null : sentAt + pingInterval!;
  }

  void _enforceDeadlines() {
    final now = _clock.now;
    if (!_isHost && _remotes.isEmpty) {
      // Still connecting.
      final deadline = _joinDeadline;
      if (deadline != null && now >= deadline) {
        _disconnect(DisconnectReason.timeout);
      }
      return;
    }
    for (final MapEntry(key: peer, value: suspension)
        in _suspended.entries.toList()) {
      if (now < suspension.deadline ||
          !identical(_suspended[peer], suspension)) {
        continue;
      }
      _suspended.remove(peer);
      _leave(peer, suspension.reason);
    }
    final idle = timeouts.idle;
    for (final remote in _remotes.values.toList()) {
      final deadline = remote.deadline;
      final lastReceivedAt = remote.lastReceivedAt;
      if ((deadline != null && now >= deadline) ||
          (idle != null &&
              lastReceivedAt != null &&
              now - lastReceivedAt >= idle)) {
        _drop(remote, DisconnectReason.timeout, notify: true);
        if (_peer == null) return;
      }
    }
  }

  /// Ends the connection to [remote] for [reason], first telling it why if
  /// [notify] is set and the reason can be stated in a goodbye.
  ///
  /// On a client, this disconnects the session. On a host, it then suspends
  /// a client that may resume, or else removes it with [_leave], unless
  /// [release] is false because the whole session is closing.
  void _drop(
    _Remote remote,
    DisconnectReason reason, {
    bool notify = false,
    bool release = true,
    String? detail,
  }) {
    if (_remotes[remote.connection] != remote) return;
    // State held for a peer that is leaving is never sent.
    remote.held.clear();
    _batches.forget(remote);
    final goodbye = notify ? _goodbyeFor(reason) : null;
    if (goodbye != null &&
        !_send(remote, GoodbyeMessage(goodbye, detail: detail))) {
      return;
    }
    remote.connection.close();
    if (!_isHost) {
      _disconnect(reason, detail: detail);
      return;
    }
    _remotes.remove(remote.connection);
    final peer = remote.peer;
    if (peer == null) return;
    _peers.remove(peer);
    final resume = timeouts.resume;
    final resuming = remote.resuming;
    if (release &&
        resume != null &&
        (reason == DisconnectReason.timeout ||
            reason == DisconnectReason.transportError) &&
        (remote.state == _RemoteState.ready || resuming != null)) {
      _suspend(
        peer,
        resuming ??
            _Suspension(
              tokens: {remote.token!},
              deadline: _clock.now + resume,
              reason: reason,
            ),
        announce: resuming == null,
      );
    } else {
      _leave(peer, reason, release: release);
    }
  }

  /// Keeps the client [peer], whose connection the host lost, for it to
  /// resume until [suspension] ends, reporting the suspension if
  /// [announce]. A client that loses its connection again while it resumes
  /// is still suspended for the other peers, and keeps its deadline.
  ///
  /// The client is no longer connected: it sees no entities, and the host
  /// no longer awaits its acknowledgements, as the baseline that it resumes
  /// with holds the current owners and authorities. Everything else that
  /// belongs to the client stays as it is.
  void _suspend(PeerId peer, _Suspension suspension, {required bool announce}) {
    _suspended[peer] = suspension;
    _authorities.forget(peer);
    _ownership.forget(peer);
    _visibility.suspended(peer);
    if (!announce) return;
    _emit(PeerSuspended(peer, suspension.reason));
    _membership.suspended(peer, suspension.reason);
  }

  /// Removes the client [peer], which left for [reason] and is neither
  /// connected nor suspended any longer.
  ///
  /// Unless [release] is false because the whole session is closing, it
  /// then tells the remaining clients that the client left, applies the
  /// departed client's [OwnerLeftPolicy] to its entities, and takes the
  /// authority of the remaining entities that the client was the authority
  /// of.
  void _leave(PeerId peer, DisconnectReason reason, {bool release = true}) {
    _emit(PeerLeft(peer, reason));
    _authorities.forget(peer);
    _ownership.forget(peer);
    _visibility.left(peer);
    if (release) {
      _membership.left(peer, reason);
      _spawns.peerLeft(peer);
      _authorities.reclaim(peer);
    }
  }

  void _disconnect(DisconnectReason reason, {String? detail}) {
    final peer = _peer;
    if (peer == null) return;
    _peer = null;
    _suspended.clear();
    // A client that lost its connection may still resume its peer.
    if (reason != DisconnectReason.timeout &&
        reason != DisconnectReason.transportError) {
      _ticket = null;
    }
    _batches.clear();
    peer.close();
    _remotes.clear();
    _peers.clear();
    _localPeer = null;
    _epoch = null;
    _joinDeadline = null;
    _joinRequest = null;
    _hostClock.clear();
    _rejectionReason = reason == DisconnectReason.rejected ? detail : null;
    _rpcDispatcher.clear();
    _membership.clear();
    _authorities.clear();
    _ownership.clear();
    _states.clear();
    _inputs.clear();
    final ended = _spawns.end();
    registry.clear();
    _staticEntities.clear();
    _setState(SessionState.disconnected, reason);
    // Handlers run last: they may start another session.
    _spawns.release(ended);
  }

  /// Sends a replicated [message] to [remote] alone, with a new revision,
  /// removing [remote] if the transport refuses.
  ///
  /// State held for [remote] is sent first, and the revision is taken
  /// afterward, so it exceeds the revisions of that state.
  bool _sendChange(_Remote remote, ProtocolMessage message) {
    final accepted = _offerChange(remote, message);
    if (!accepted) _refused(remote);
    return accepted;
  }

  /// Offers a replicated [message] to [remote] alone, as [_sendChange]
  /// does, and returns whether its transport accepted. A caller must remove
  /// a refusing [remote] with [_refused].
  bool _offerChange(_Remote remote, ProtocolMessage message) =>
      _flush(remote, all: true) &&
      _transmit(remote, message, revision: _nextRevision());

  /// Sends [message] to [remote], removing it if the transport refuses.
  ///
  /// State held for [remote] is sent first, so the message follows it.
  bool _send(_Remote remote, ProtocolMessage message, {int revision = 0}) {
    final accepted =
        _flush(remote, all: true) &&
        _transmit(remote, message, revision: revision);
    if (!accepted) _refused(remote);
    return accepted;
  }

  /// Offers [message] to [remote]'s transport, returning whether it was
  /// accepted. A caller must remove a refusing [remote] with [_refused].
  bool _transmit(_Remote remote, ProtocolMessage message, {int revision = 0}) {
    final delivery = _delivery.outgoing(message);
    if (message is RpcMessage ||
        message is RpcDeliveryMessage ||
        message is InputMessage) {
      if (delivery != _defaultDelivery) {
        revision = _isHost ? remote.sentRevision : _revision;
      }
    }
    final bytes = _codec.encode(
      MessageEnvelope(
        message,
        generation: remote.generation,
        revision: revision,
      ),
    );
    if (!_batches.send(remote, message, bytes, delivery)) return false;
    if (_isHost &&
        delivery == _defaultDelivery &&
        (message is! StateMessage || message.sequence == null)) {
      remote.sentRevision = max(remote.sentRevision, revision);
    }
    return true;
  }

  /// Counts a message of [kind] and [size] bytes for a peer and the session.
  static void _count(
    _Traffic peer,
    _Traffic session,
    MessageKind? kind,
    int size,
  ) {
    peer.add(kind, size);
    session.add(kind, size);
  }

  /// Removes [remote] after its transport refused a message.
  void _refused(_Remote remote) {
    final reason = remote.connection.closeReason;
    _drop(
      remote,
      reason == null ? DisconnectReason.transportError : _closeReason(reason),
    );
  }

  void _setState(SessionState state, [DisconnectReason? reason]) {
    _state = state;
    _disconnectReason = reason;
    _emit(SessionStateChanged(state, reason));
  }

  void _emit(SessionEvent event) => _events.add(event);

  static DisconnectReason _closeReason(CloseReason reason) => switch (reason) {
    CloseReason.local => DisconnectReason.closed,
    CloseReason.remote => DisconnectReason.remoteClosed,
    CloseReason.connectFailed ||
    CloseReason.lost ||
    CloseReason.overflow => DisconnectReason.transportError,
  };

  static DisconnectReason _goodbyeReason(GoodbyeReason reason) =>
      switch (reason) {
        GoodbyeReason.kicked => DisconnectReason.kicked,
        GoodbyeReason.rejected => DisconnectReason.rejected,
        GoodbyeReason.notAdmitting => DisconnectReason.notAdmitting,
        GoodbyeReason.versionMismatch => DisconnectReason.versionMismatch,
        GoodbyeReason.schemaMismatch => DisconnectReason.schemaMismatch,
        GoodbyeReason.timeout => DisconnectReason.timeout,
        GoodbyeReason.bootstrapFailed => DisconnectReason.bootstrapFailed,
        GoodbyeReason.protocolViolation => DisconnectReason.protocolViolation,
        GoodbyeReason.rateLimited => DisconnectReason.rateLimited,
      };

  static GoodbyeReason? _goodbyeFor(DisconnectReason reason) =>
      switch (reason) {
        DisconnectReason.kicked => GoodbyeReason.kicked,
        DisconnectReason.rejected => GoodbyeReason.rejected,
        DisconnectReason.notAdmitting => GoodbyeReason.notAdmitting,
        DisconnectReason.versionMismatch => GoodbyeReason.versionMismatch,
        DisconnectReason.schemaMismatch => GoodbyeReason.schemaMismatch,
        DisconnectReason.timeout => GoodbyeReason.timeout,
        DisconnectReason.bootstrapFailed => GoodbyeReason.bootstrapFailed,
        DisconnectReason.protocolViolation => GoodbyeReason.protocolViolation,
        DisconnectReason.rateLimited => GoodbyeReason.rateLimited,
        DisconnectReason.closed ||
        DisconnectReason.remoteClosed ||
        DisconnectReason.transportError => null,
      };
}

enum _RemoteState {
  handshaking,
  admitting,
  synchronizing,

  /// On a client, the host's state once the baseline has arrived, while the
  /// client installs its entities.
  installing,
  ready,
}

/// The other end of a connection: a client on a host, or the host on a
/// client.
final class _Remote {
  _Remote(this.connection, {required this.deadline});

  final PeerConnection connection;
  PeerId? peer;

  /// Reserved while admission is pending, without making this a member.
  PeerId? candidate;
  Admission? admission;
  AdmissionFailed? admissionFailure;

  /// On a host that resumes clients, the token that it gave this client.
  String? token;

  /// On a host, while this client resumes until it is ready again, the
  /// suspension that it resumes from.
  _Suspension? resuming;
  var generation = 0;

  /// The revision of the baseline that the host welcomed a client with.
  var baseline = 0;
  var sentRevision = 0;

  /// Reliable messages on other channels waiting for lifecycle changes, in
  /// arrival order, with their total size and their number per channel.
  final pendingDelivery = Queue<_PendingDelivery>();
  var pendingDeliveryBytes = 0;
  final pendingChannels = <int, int>{};
  var state = _RemoteState.handshaking;
  Duration? deadline;

  /// On a client, when it sent the host its hello.
  Duration? helloSentAt;

  /// When this side last handled a message from the remote, once accepted.
  Duration? lastReceivedAt;

  /// When the next ping is due, once accepted and if pings are enabled.
  Duration? nextPingAt;
  var nextPingSequence = 0;

  /// The sequence and send time of the ping awaiting its pong, if any.
  int? pingSequence;
  Duration? pingSentAt;
  Duration? roundTripTime;
  Duration? smoothedRoundTripTime;
  final sent = _Traffic();
  final received = _Traffic();

  /// The state waiting for this connection to drain, by entity and writer,
  /// in the order to send it.
  final held = <({EntityId entity, FieldWriter writer}), _HeldState>{};
  var coalescedStates = 0;

  /// The allowances of the RPCs and state that the client sends: on a
  /// host, as they arrive from this client, and on a client, as it sends
  /// them to this host.
  final limits = _RateLimits();

  /// The encoded size of the held field values.
  int get heldBytes => held.values.fold(
    0,
    (total, state) =>
        total +
        state.fields.values.fold(0, (fields, bytes) => fields + bytes.length),
  );
}

/// State waiting to be sent to a congested connection: the latest values of
/// some fields of [entity] that one writer, its authority or its owner,
/// sampled at [sampledAt].
final class _HeldState {
  const _HeldState(this.entity, this.fields, this.sampledAt, this.inputs);

  final NetworkEntity entity;

  /// The canonical encodings of the field values.
  final Map<FieldId, Uint8List> fields;
  final Duration sampledAt;

  /// The applied input reported with each field value that has one.
  final Map<FieldId, int> inputs;
}
