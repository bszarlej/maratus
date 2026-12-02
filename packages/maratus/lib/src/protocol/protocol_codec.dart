import 'dart:typed_data';

import 'binary_wire_codec.dart';
import 'identifiers.dart';
import 'messages.dart';
import 'protocol_exception.dart';
import 'schema.dart';
import 'state_batch_codec.dart';
import 'value_codec.dart';
import 'wire_codec.dart';

/// Encodes and decodes [MessageEnvelope]s for a [ProtocolSchema].
///
/// [decode] is the boundary for untrusted input: it either returns a message
/// whose structure, identifiers, and values have all been validated, or
/// throws a [ProtocolException].
///
/// Sessions use a self-contained binary encoding with schema-derived numeric
/// identifiers. A custom [wire] codec can be supplied for diagnostics.
/// The logical envelope, before binary packing, has these keys:
///
/// - `v`: the protocol [version]. Every protocol version keeps this key, so
///   peers can always detect a version mismatch.
/// - `k`: the [MessageKind.code].
/// - `g`: the [MessageEnvelope.generation].
/// - `r`: the [MessageEnvelope.revision].
/// - `b`: the message body. Hello bodies hold the schema fingerprint `f`,
///   optionally a join request `j`, and, to resume a peer, both its peer ID
///   `p` and its resume token `r`; welcome bodies the client's peer ID `p`,
///   the epoch `e`, the host's clock time `t`, in microseconds, and
///   optionally a resume token `r`; and goodbye bodies the reason code `c`
///   and optionally a detail `m`; synced and ready bodies are empty. Ping
///   and pong bodies hold the ping's sequence `n`, and pong bodies add the
///   answering peer's clock time `t`, in microseconds. Membership bodies
///   hold the client's peer ID `p`, and departures and suspensions add the
///   reason code `c`. The other bodies hold the entity
///   ID `e`: spawn bodies add the spawn type `t`, construction data `d`,
///   owner `o`, authority `a`, optionally a
///   parent entity `p`, and `s`, which is `true` in a record that shows an
///   existing entity; authority bodies add the new authority `a`, and
///   ownership bodies the new owner `o` and, optionally, the new authority
///   `a`; authority and ownership acknowledgements hold only the entity. RPC
///   request bodies add the RPC `m`, its payload `p`, and optionally a target
///   peer `t`. RPC deliveries require both sender `s` and target `t`; state
///   bodies add an object `f` of field values and, optionally, the
///   authority's sample time `t`, in microseconds, a live-state sequence `n`,
///   and the sequence `i` of the latest input that the authority applied.
///   Input bodies add the input stream `m`, the sequence `n` of their first
///   input, and a list `d` of at least one input. The session validates the
///   origin of RPC deliveries, the consistency of membership, spawn,
///   authority, and ownership metadata, and the presence of sample times,
///   and decodes join requests once the schema fingerprints match.
final class ProtocolCodec {
  /// Creates a codec for the messages of [schema].
  ProtocolCodec(
    this.schema, {
    WireCodec? wire,
    this.limits = const WireLimits(),
  }) : wire = wire ?? BinaryWireCodec(schema, limits: limits);

  /// The protocol version that this codec writes and accepts.
  ///
  /// RPC routing, spawn metadata, pings, state sample times, authority and
  /// ownership transfers, membership, inputs, and shown spawn records extend
  /// version 1; the schema fingerprint includes RPC routing metadata so earlier
  /// schemas fail the session handshake.
  static const int version = 1;

  /// The registrations that message bodies are validated against.
  final ProtocolSchema schema;

  /// The byte representation of wire values.
  final WireCodec wire;

  /// The size limits applied when encoding and decoding.
  final WireLimits limits;

  static const _versionCodec = IntCodec();
  static const _counterCodec = IntCodec(min: 0);
  static const _sequenceCodec = IntCodec(min: 1);
  static const _entityCodec = IntCodec(min: 1);
  static const _peerCodec = IntCodec(min: 1);
  static const _clientCodec = IntCodec(min: 2);
  static const _epochCodec = IntCodec(min: 1);
  static const _fingerprintCodec = StringCodec(maxLength: 64);
  static const _tokenCodec = StringCodec(maxLength: 64);
  static const _detailCodec = StringCodec(
    maxLength: GoodbyeMessage.maxDetailLength,
  );
  static const _identifierCodec = StringCodec(maxLength: maxIdentifierLength);
  static const _flagCodec = BoolCodec();
  static final _kinds = {
    for (final kind in MessageKind.values) kind.code: kind,
  };
  static final _goodbyeReasons = {
    for (final reason in GoodbyeReason.values) reason.code: reason,
  };
  static final _departureReasons = {
    for (final reason in DepartureReason.values) reason.code: reason,
  };

  /// Encodes [envelope] as bytes.
  ///
  /// Throws an [ArgumentError] if the envelope refers to unregistered
  /// identifiers, contains values that its codecs reject, or exceeds
  /// [limits].
  Uint8List encode(MessageEnvelope envelope) {
    final value = <String, Object?>{
      'v': version,
      'k': envelope.message.kind.code,
      'g': _checkCounter(envelope.generation, 'generation'),
      'r': _checkCounter(envelope.revision, 'revision'),
      'b': _encodeBody(envelope.message),
    };
    try {
      checkWireValue(value, limits);
    } on ProtocolException catch (error) {
      throw ArgumentError('Envelope cannot be encoded: ${error.message}');
    }
    final bytes = switch (wire) {
      BinaryWireCodec binary => binary.encodeEnvelope(value),
      _ => wire.encode(value),
    };
    if (bytes.length > limits.maxMessageBytes) {
      throw ArgumentError(
        'Envelope encodes to ${bytes.length} bytes, more than the limit of '
        '${limits.maxMessageBytes}',
      );
    }
    return bytes;
  }

  /// Decodes a transport packet containing one envelope or a state batch.
  ///
  /// All envelopes are validated before any are returned to the caller.
  List<MessageEnvelope> decodePacket(Uint8List bytes) => [
    for (final message
        in wire is BinaryWireCodec
            ? StateBatchCodec(limits: limits).decode(bytes)
            : [bytes])
      decode(message),
  ];

  /// Decodes and validates received [bytes].
  ///
  /// Throws a [ProtocolException] if [bytes] are malformed or too large, use
  /// an unsupported protocol version or an unknown message kind, refer to
  /// identifiers missing from [schema], or contain invalid values.
  MessageEnvelope decode(Uint8List bytes) {
    if (bytes.length > limits.maxMessageBytes) {
      throw ProtocolException(
        ProtocolErrorCode.limitExceeded,
        'message has ${bytes.length} bytes, more than the limit of '
        '${limits.maxMessageBytes}',
      );
    }
    final Object? decoded;
    try {
      decoded = switch (wire) {
        BinaryWireCodec binary => binary.decodeEnvelope(bytes),
        _ => wire.decode(bytes),
      };
    } on FormatException catch (error) {
      throw ProtocolException(ProtocolErrorCode.malformed, error.message);
    }
    checkWireValue(decoded, limits);
    if (decoded is! Map<String, Object?>) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'expected an envelope object',
      );
    }
    final value = decoded;

    // Other protocol versions may use a different envelope shape, so check
    // the version before the shape.
    if (!value.containsKey('v')) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'missing key "v"',
      );
    }
    final received = _within('v', () => _versionCodec.decode(value['v']));
    if (received != version) {
      throw ProtocolException(
        ProtocolErrorCode.unsupportedVersion,
        'protocol version $received is not supported; expected $version',
      );
    }

    final envelope = WireObject(value, const {'v', 'k', 'g', 'r', 'b'});
    final code = envelope.read('k', _identifierCodec);
    final kind = _kinds[code];
    if (kind == null) {
      throw ProtocolException(
        ProtocolErrorCode.unknownKind,
        'unknown message kind "$code"',
        path: const ['k'],
      );
    }
    final generation = envelope.read('g', _counterCodec);
    final revision = envelope.read('r', _counterCodec);
    final message = _within('b', () => _decodeBody(kind, envelope['b']));
    return MessageEnvelope(message, generation: generation, revision: revision);
  }

  Map<String, Object?> _encodeBody(
    ProtocolMessage message,
  ) => switch (message) {
    HelloMessage(:final fingerprint, :final request, :final resume) => {
      'f': _fingerprintCodec.encode(fingerprint),
      'j': ?request,
      if (resume != null) ...{
        'p': _clientCodec.encode(resume.peer.value),
        'r': _tokenCodec.encode(resume.token),
      },
    },
    WelcomeMessage(
      :final peer,
      :final epoch,
      :final time,
      :final resumeToken,
    ) =>
      {
        'p': _clientCodec.encode(peer.value),
        'e': _epochCodec.encode(epoch),
        't': _checkCounter(time.inMicroseconds, 'time'),
        if (resumeToken != null) 'r': _tokenCodec.encode(resumeToken),
      },
    SyncedMessage() || ReadyMessage() => const {},
    GoodbyeMessage(:final reason, :final detail) => {
      'c': reason.code,
      if (detail != null) 'm': _detailCodec.encode(detail),
    },
    PingMessage(:final sequence) || PongMessage(:final sequence) => {
      'n': _checkCounter(sequence, 'sequence'),
      if (message case PongMessage(:final time))
        't': _checkCounter(time.inMicroseconds, 'time'),
    },
    PeerJoinedMessage(:final peer) ||
    PeerReadyMessage(:final peer) ||
    PeerResumedMessage(:final peer) => {'p': _clientCodec.encode(peer.value)},
    PeerLeftMessage(:final peer, :final reason) ||
    PeerSuspendedMessage(
      :final peer,
      :final reason,
    ) => {'p': _clientCodec.encode(peer.value), 'c': reason.code},
    SpawnMessage(
      :final entity,
      :final type,
      :final data,
      :final owner,
      :final authority,
      :final parent,
      :final shown,
    ) =>
      {
        'e': _checkEntity(entity),
        't': type.value,
        'd': _registered(
          schema.spawnType(type),
          'spawn type',
          type.value,
        ).encode(data),
        'o': _peerCodec.encode(owner.value),
        'a': _peerCodec.encode(authority.value),
        if (parent != null) 'p': _checkEntity(parent),
        if (shown) 's': true,
      },
    DespawnMessage(:final entity) ||
    AuthorityAckMessage(:final entity) ||
    OwnershipAckMessage(:final entity) => {'e': _checkEntity(entity)},
    OwnershipMessage(:final entity, :final owner, :final authority) => {
      'e': _checkEntity(entity),
      'o': _peerCodec.encode(owner.value),
      if (authority != null) 'a': _peerCodec.encode(authority.value),
    },
    AuthorityMessage(:final entity, :final authority) => {
      'e': _checkEntity(entity),
      'a': _peerCodec.encode(authority.value),
    },
    RpcMessage(:final entity, :final rpc, :final payload, :final target) => {
      'e': _checkEntity(entity),
      'm': rpc.value,
      'p': _registered(schema.rpc(rpc), 'RPC', rpc.value).encode(payload),
      if (target != null) 't': _peerCodec.encode(target.value),
    },
    RpcDeliveryMessage(
      :final entity,
      :final rpc,
      :final payload,
      :final sender,
      :final target,
    ) =>
      {
        'e': _checkEntity(entity),
        'm': rpc.value,
        'p': _registered(schema.rpc(rpc), 'RPC', rpc.value).encode(payload),
        's': _peerCodec.encode(sender.value),
        't': _peerCodec.encode(target.value),
      },
    StateMessage(
      :final entity,
      :final values,
      :final sampledAt,
      :final sequence,
      :final inputSequence,
    ) =>
      {
        'e': _checkEntity(entity),
        if (sequence != null) 'n': _sequenceCodec.encode(sequence),
        if (sampledAt != null)
          't': _checkCounter(sampledAt.inMicroseconds, 'sampledAt'),
        if (inputSequence != null)
          'i': _checkCounter(inputSequence, 'inputSequence'),
        'f': _encodeFields(values),
      },
    InputMessage message => _encodeInput(message),
  };

  Map<String, Object?> _encodeInput(InputMessage message) {
    final InputMessage(:entity, :input, :sequence, :values) = message;
    if (values.isEmpty) {
      throw ArgumentError.value(values, 'values', 'must not be empty');
    }
    final entry = _registered(schema.input(input), 'input stream', input.value);
    return {
      'e': _checkEntity(entity),
      'm': input.value,
      'n': _checkInputSequence(sequence, values.length),
      'd': [for (final value in values) entry.encode(value)],
    };
  }

  Map<String, Object?> _encodeFields(Map<FieldId, Object?> values) {
    if (values.isEmpty) {
      throw ArgumentError.value(values, 'values', 'must not be empty');
    }
    return {
      for (final MapEntry(:key, :value) in values.entries)
        key.value: _registered(
          schema.field(key),
          'field',
          key.value,
        ).encode(value),
    };
  }

  ProtocolMessage _decodeBody(MessageKind kind, Object? value) {
    switch (kind) {
      case MessageKind.hello:
        final hasRequest =
            value is Map<String, Object?> && value.containsKey('j');
        // A resume needs both the peer and its token, so a body with only
        // one of them is rejected for missing the other.
        final resumes =
            value is Map<String, Object?> &&
            (value.containsKey('p') || value.containsKey('r'));
        final body = WireObject(value, {
          'f',
          if (hasRequest) 'j',
          if (resumes) ...{'p', 'r'},
        });
        return HelloMessage(
          fingerprint: body.read('f', _fingerprintCodec),
          request: hasRequest ? body['j'] : null,
          resume: resumes
              ? (
                  peer: PeerId(body.read('p', _clientCodec)),
                  token: body.read('r', _tokenCodec),
                )
              : null,
        );
      case MessageKind.welcome:
        final hasToken =
            value is Map<String, Object?> && value.containsKey('r');
        final body = WireObject(value, {'p', 'e', 't', if (hasToken) 'r'});
        return WelcomeMessage(
          peer: PeerId(body.read('p', _clientCodec)),
          epoch: body.read('e', _epochCodec),
          time: Duration(microseconds: body.read('t', _counterCodec)),
          resumeToken: hasToken ? body.read('r', _tokenCodec) : null,
        );
      case MessageKind.synced:
        WireObject(value, const {});
        return const SyncedMessage();
      case MessageKind.ready:
        WireObject(value, const {});
        return const ReadyMessage();
      case MessageKind.goodbye:
        final hasDetail =
            value is Map<String, Object?> && value.containsKey('m');
        final body = WireObject(
          value,
          hasDetail ? const {'c', 'm'} : const {'c'},
        );
        final code = body.read('c', _identifierCodec);
        final reason = _goodbyeReasons[code];
        if (reason == null) {
          throw ProtocolException(
            ProtocolErrorCode.invalidValue,
            'unknown goodbye reason "$code"',
            path: const ['c'],
          );
        }
        return GoodbyeMessage(
          reason,
          detail: hasDetail ? body.read('m', _detailCodec) : null,
        );
      case MessageKind.ping:
        final body = WireObject(value, const {'n'});
        return PingMessage(body.read('n', _counterCodec));
      case MessageKind.pong:
        final body = WireObject(value, const {'n', 't'});
        return PongMessage(
          body.read('n', _counterCodec),
          time: Duration(microseconds: body.read('t', _counterCodec)),
        );
      case MessageKind.peerJoined:
        final body = WireObject(value, const {'p'});
        return PeerJoinedMessage(peer: PeerId(body.read('p', _clientCodec)));
      case MessageKind.peerReady:
        final body = WireObject(value, const {'p'});
        return PeerReadyMessage(peer: PeerId(body.read('p', _clientCodec)));
      case MessageKind.peerLeft || MessageKind.peerSuspended:
        final body = WireObject(value, const {'p', 'c'});
        final peer = PeerId(body.read('p', _clientCodec));
        final code = body.read('c', _identifierCodec);
        final reason = _departureReasons[code];
        if (reason == null) {
          throw ProtocolException(
            ProtocolErrorCode.invalidValue,
            'unknown departure reason "$code"',
            path: const ['c'],
          );
        }
        return kind == MessageKind.peerLeft
            ? PeerLeftMessage(peer: peer, reason: reason)
            : PeerSuspendedMessage(peer: peer, reason: reason);
      case MessageKind.peerResumed:
        final body = WireObject(value, const {'p'});
        return PeerResumedMessage(peer: PeerId(body.read('p', _clientCodec)));
      case MessageKind.spawn:
        final hasParent =
            value is Map<String, Object?> && value.containsKey('p');
        final shown = value is Map<String, Object?> && value.containsKey('s');
        final body = WireObject(value, {
          'e',
          't',
          'd',
          'o',
          'a',
          if (hasParent) 'p',
          if (shown) 's',
        });
        // A record that spawns a new entity leaves the flag out, so each
        // record has one encoding.
        if (shown && !body.read('s', _flagCodec)) {
          throw const ProtocolException(
            ProtocolErrorCode.invalidValue,
            'expected true',
            path: ['s'],
          );
        }
        final type = SpawnTypeId(body.read('t', _identifierCodec));
        final entry = _known(
          schema.spawnType(type),
          'spawn type',
          't',
          type.value,
        );
        return SpawnMessage(
          entity: _readEntity(body),
          type: type,
          data: _within('d', () => entry.decode(body['d'])),
          owner: PeerId(body.read('o', _peerCodec)),
          authority: PeerId(body.read('a', _peerCodec)),
          parent: hasParent ? EntityId(body.read('p', _entityCodec)) : null,
          shown: shown,
        );
      case MessageKind.despawn:
        final body = WireObject(value, const {'e'});
        return DespawnMessage(entity: _readEntity(body));
      case MessageKind.authority:
        final body = WireObject(value, const {'e', 'a'});
        return AuthorityMessage(
          entity: _readEntity(body),
          authority: PeerId(body.read('a', _peerCodec)),
        );
      case MessageKind.authorityAck:
        final body = WireObject(value, const {'e'});
        return AuthorityAckMessage(entity: _readEntity(body));
      case MessageKind.ownership:
        final hasAuthority =
            value is Map<String, Object?> && value.containsKey('a');
        final body = WireObject(value, {'e', 'o', if (hasAuthority) 'a'});
        return OwnershipMessage(
          entity: _readEntity(body),
          owner: PeerId(body.read('o', _peerCodec)),
          authority: hasAuthority ? PeerId(body.read('a', _peerCodec)) : null,
        );
      case MessageKind.ownershipAck:
        final body = WireObject(value, const {'e'});
        return OwnershipAckMessage(entity: _readEntity(body));
      case MessageKind.rpc:
        final hasTarget =
            value is Map<String, Object?> && value.containsKey('t');
        final body = WireObject(
          value,
          hasTarget ? const {'e', 'm', 'p', 't'} : const {'e', 'm', 'p'},
        );
        final rpc = RpcId(body.read('m', _identifierCodec));
        final entry = _known(schema.rpc(rpc), 'RPC', 'm', rpc.value);
        return RpcMessage(
          entity: _readEntity(body),
          rpc: rpc,
          payload: _within('p', () => entry.decode(body['p'])),
          target: hasTarget ? PeerId(body.read('t', _peerCodec)) : null,
        );
      case MessageKind.rpcDelivery:
        final body = WireObject(value, const {'e', 'm', 'p', 's', 't'});
        final rpc = RpcId(body.read('m', _identifierCodec));
        final entry = _known(schema.rpc(rpc), 'RPC', 'm', rpc.value);
        return RpcDeliveryMessage(
          entity: _readEntity(body),
          rpc: rpc,
          payload: _within('p', () => entry.decode(body['p'])),
          sender: PeerId(body.read('s', _peerCodec)),
          target: PeerId(body.read('t', _peerCodec)),
        );
      case MessageKind.state:
        final hasTime = value is Map<String, Object?> && value.containsKey('t');
        final hasSequence =
            value is Map<String, Object?> && value.containsKey('n');
        final hasInput =
            value is Map<String, Object?> && value.containsKey('i');
        final body = WireObject(value, {
          'e',
          'f',
          if (hasTime) 't',
          if (hasSequence) 'n',
          if (hasInput) 'i',
        });
        return StateMessage(
          entity: _readEntity(body),
          sequence: hasSequence ? body.read('n', _sequenceCodec) : null,
          sampledAt: hasTime
              ? Duration(microseconds: body.read('t', _counterCodec))
              : null,
          inputSequence: hasInput ? body.read('i', _counterCodec) : null,
          values: _within('f', () => _decodeFields(body['f'])),
        );
      case MessageKind.input:
        final body = WireObject(value, const {'e', 'm', 'n', 'd'});
        final input = InputId(body.read('m', _identifierCodec));
        final entry = _known(
          schema.input(input),
          'input stream',
          'm',
          input.value,
        );
        final sequence = body.read('n', _sequenceCodec);
        final values = _within('d', () => _decodeInputs(entry, body['d']));
        if (values.length - 1 > IntCodec.maxSafe - sequence) {
          throw const ProtocolException(
            ProtocolErrorCode.invalidValue,
            'the inputs are numbered beyond the largest safe integer',
            path: ['n'],
          );
        }
        return InputMessage(
          entity: _readEntity(body),
          input: input,
          sequence: sequence,
          values: values,
        );
    }
  }

  static List<Object?> _decodeInputs(
    SchemaEntry<Object?> entry,
    Object? value,
  ) {
    if (value is! List<Object?>) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'expected a list of inputs',
      );
    }
    if (value.isEmpty) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'expected at least one input',
      );
    }
    return [
      for (var i = 0; i < value.length; i++)
        _within('$i', () => entry.decode(value[i])),
    ];
  }

  Map<FieldId, Object?> _decodeFields(Object? value) {
    if (value is! Map<String, Object?>) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'expected an object of field values',
      );
    }
    if (value.isEmpty) {
      throw const ProtocolException(
        ProtocolErrorCode.invalidValue,
        'expected at least one field value',
      );
    }
    return {
      for (final MapEntry(:key, value: fieldValue) in value.entries)
        FieldId(key): _decodeField(key, fieldValue),
    };
  }

  Object? _decodeField(String id, Object? value) {
    if (id.length > maxIdentifierLength) {
      throw const ProtocolException(
        ProtocolErrorCode.limitExceeded,
        'field identifier is longer than $maxIdentifierLength characters',
      );
    }
    final entry = _known(schema.field(FieldId(id)), 'field', id, id);
    return _within(id, () => entry.decode(value));
  }

  static EntityId _readEntity(WireObject body) =>
      EntityId(body.read('e', _entityCodec));

  static int _checkEntity(EntityId entity) {
    if (entity.value < 1 || entity.value > IntCodec.maxSafe) {
      throw ArgumentError.value(
        entity.value,
        'entity',
        'must be from 1 to ${IntCodec.maxSafe}',
      );
    }
    return entity.value;
  }

  static int _checkCounter(int value, String name) {
    if (value < 0 || value > IntCodec.maxSafe) {
      throw ArgumentError.value(
        value,
        name,
        'must be from 0 to ${IntCodec.maxSafe}',
      );
    }
    return value;
  }

  /// Checks the [sequence] of the first of [count] inputs, so that every
  /// input's number is from 1 to [IntCodec.maxSafe].
  static int _checkInputSequence(int sequence, int count) {
    if (sequence < 1 || count - 1 > IntCodec.maxSafe - sequence) {
      throw ArgumentError.value(
        sequence,
        'sequence',
        'must number $count inputs from 1 to ${IntCodec.maxSafe}',
      );
    }
    return sequence;
  }

  static SchemaEntry<Object?> _registered(
    SchemaEntry<Object?>? entry,
    String kind,
    String id,
  ) {
    if (entry != null) return entry;
    throw ArgumentError.value(id, 'id', 'is not a registered $kind');
  }

  static SchemaEntry<Object?> _known(
    SchemaEntry<Object?>? entry,
    String kind,
    String key,
    String id,
  ) {
    if (entry != null) return entry;
    throw ProtocolException(
      ProtocolErrorCode.unknownIdentifier,
      'unknown $kind "$id"',
      path: [key],
    );
  }
}

T _within<T>(String segment, T Function() decode) {
  try {
    return decode();
  } on ProtocolException catch (error) {
    throw error.within(segment);
  }
}
