import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../transport/multiplayer_peer.dart';
import 'identifiers.dart';
import 'input_stream.dart';
import 'protocol_exception.dart';
import 'rate_limit.dart';
import 'rpc.dart';
import 'spawn_type.dart';
import 'static_entity.dart';
import 'sync_field.dart';
import 'value_codec.dart';

/// A registered identifier and the codec for its values.
final class SchemaEntry<T> {
  SchemaEntry._(this.id, this.codec);

  /// The registered identifier.
  final String id;

  /// The codec for values of this entry.
  final ValueCodec<T> codec;

  /// Encodes [value] with [codec].
  ///
  /// Throws an [ArgumentError] if [value] is not a [T] or [codec] cannot
  /// encode it.
  Object? encode(Object? value) {
    if (value is! T) {
      throw ArgumentError.value(
        value,
        'value',
        'is not valid for "$id" (${codec.descriptor})',
      );
    }
    try {
      return codec.encode(value);
    } on ArgumentError {
      rethrow;
    } on Object catch (error) {
      throw ArgumentError(
        '${codec.descriptor} could not encode the value: $error',
      );
    }
  }

  /// Decodes a received [wire] value with [codec].
  ///
  /// Every failure is reported as a [ProtocolException], including
  /// unexpected errors thrown by [codec].
  Object? decode(Object? wire) {
    try {
      return codec.decode(wire);
    } on ProtocolException {
      rethrow;
    } on Object catch (error) {
      throw ProtocolException(
        ProtocolErrorCode.invalidValue,
        '${codec.descriptor} rejected the value: $error',
      );
    }
  }
}

/// The registrations that host and clients must agree on.
///
/// A schema maps stable identifiers for spawn types, RPCs, synchronized
/// fields, and input streams to the codecs of their values, declares the
/// static entities that every session contains, sets the codec of the
/// data clients send when they join, and limits how often clients send
/// messages. Peers compare [fingerprint]s when connecting.
final class ProtocolSchema {
  ProtocolSchema._(
    this._spawnTypes,
    this._rpcs,
    this._fields,
    this._inputs,
    this._spawnTypeDefinitions,
    this._rpcDefinitions,
    this._fieldDefinitions,
    this._inputDefinitions,
    this._staticEntityDefinitions,
    this.joinRequest,
    this.clientRateLimits,
  ) : staticEntities = List.unmodifiable([
        for (final id in _staticEntityDefinitions.keys.toList()..sort())
          _staticEntityDefinitions[id]!,
      ]),
      fingerprint = _fingerprint(
        _spawnTypes,
        _rpcDefinitions,
        _fieldDefinitions,
        _inputDefinitions,
        _staticEntityDefinitions.keys,
        joinRequest,
        clientRateLimits,
      );

  final Map<String, SchemaEntry<Object?>> _spawnTypes;
  final Map<String, SchemaEntry<Object?>> _rpcs;
  final Map<String, SchemaEntry<Object?>> _fields;
  final Map<String, SchemaEntry<Object?>> _inputs;
  final Map<String, SpawnType<Object?>> _spawnTypeDefinitions;
  final Map<String, Rpc<Object?>> _rpcDefinitions;
  final Map<String, SyncField<Object?>> _fieldDefinitions;
  final Map<String, InputStream<Object?>> _inputDefinitions;
  final Map<String, StaticEntity> _staticEntityDefinitions;

  /// The declared static entities, in the order of their entity IDs: sorted
  /// by identifier, so that the first has ID 1, the next ID 2, and so on.
  ///
  /// Every session registers these entities when it starts hosting or
  /// joining, and the entities it spawns take the IDs that follow.
  final List<StaticEntity> staticEntities;

  /// The registration of the data that clients send with their request to
  /// join, or `null` if they send none.
  ///
  /// A joining client encodes its request with this codec, and the host
  /// decodes and validates it before deciding whether to admit the client.
  final SchemaEntry<Object?>? joinRequest;

  /// The limits that a host applies to the messages of each client across
  /// the schema. Each RPC can also have its own [Rpc.rateLimit].
  final ClientRateLimits clientRateLimits;

  /// A SHA-256 digest, in lowercase hexadecimal, of every identifier and
  /// codec descriptor in this schema, including each RPC's caller, target,
  /// and local-invocation policies and rate limit, every RPC's, field's, and
  /// input stream's delivery mode and channel, each field's writer, each
  /// input stream's tick, the static entities, the join request codec, and
  /// the client rate limits.
  ///
  /// Equal registrations produce equal fingerprints on every platform,
  /// regardless of the order in which they were registered.
  final String fingerprint;

  /// The registration for spawn type [id], or `null` if there is none.
  SchemaEntry<Object?>? spawnType(SpawnTypeId id) => _spawnTypes[id.value];

  /// The registered spawn type handle for [id], or `null` if there is none.
  ///
  /// This is the same handle returned when the type was registered,
  /// retaining its construction data type and codec.
  SpawnType<Object?>? spawnTypeDefinition(SpawnTypeId id) =>
      _spawnTypeDefinitions[id.value];

  /// The registration for RPC [id], or `null` if there is none.
  SchemaEntry<Object?>? rpc(RpcId id) => _rpcs[id.value];

  /// The registered RPC handle for [id], or `null` if there is none.
  ///
  /// This is the same handle returned when the RPC was registered, retaining
  /// its payload type, codec, and routing policies.
  Rpc<Object?>? rpcDefinition(RpcId id) => _rpcDefinitions[id.value];

  /// All registered RPC handles, including their delivery settings.
  Iterable<Rpc<Object?>> get rpcDefinitions => _rpcDefinitions.values;

  /// All registered spawn type handles.
  Iterable<SpawnType<Object?>> get spawnTypeDefinitions =>
      _spawnTypeDefinitions.values;

  /// The registration for synchronized field [id], or `null` if there is
  /// none.
  SchemaEntry<Object?>? field(FieldId id) => _fields[id.value];

  /// The registered field handle for [id], or `null` if there is none.
  ///
  /// This is the same handle returned when the field was registered,
  /// retaining its value type and codec.
  SyncField<Object?>? fieldDefinition(FieldId id) =>
      _fieldDefinitions[id.value];

  /// All registered synchronized field handles and their delivery settings.
  Iterable<SyncField<Object?>> get fieldDefinitions => _fieldDefinitions.values;

  /// The registration for input stream [id], or `null` if there is none.
  SchemaEntry<Object?>? input(InputId id) => _inputs[id.value];

  /// The registered input stream handle for [id], or `null` if there is
  /// none.
  ///
  /// This is the same handle returned when the stream was registered,
  /// retaining its input type, codec, tick, and delivery settings.
  InputStream<Object?>? inputDefinition(InputId id) =>
      _inputDefinitions[id.value];

  /// All registered input stream handles.
  Iterable<InputStream<Object?>> get inputDefinitions =>
      _inputDefinitions.values;

  /// The declared static entity handle for [id], or `null` if there is
  /// none.
  ///
  /// This is the same handle returned when the entity was declared.
  StaticEntity? staticEntityDefinition(StaticEntityId id) =>
      _staticEntityDefinitions[id.value];

  /// The version of the canonical description that [fingerprint] digests.
  static const _canonicalFormat = 5;

  static String _fingerprint(
    Map<String, SchemaEntry<Object?>> spawnTypes,
    Map<String, Rpc<Object?>> rpcs,
    Map<String, SyncField<Object?>> fields,
    Map<String, InputStream<Object?>> inputs,
    Iterable<String> staticEntities,
    SchemaEntry<Object?>? joinRequest,
    ClientRateLimits clientRateLimits,
  ) {
    List<Object> limit(RateLimit limit) => [
      limit.count,
      limit.period.inMicroseconds,
      limit.burst,
      limit.action.code,
    ];
    List<List<String>> describe(Map<String, SchemaEntry<Object?>> entries) => [
      for (final id in entries.keys.toList()..sort())
        [id, entries[id]!.codec.descriptor],
    ];
    // JSON escaping keeps descriptors from being mistaken for structure.
    final canonical = jsonEncode({
      'format': _canonicalFormat,
      'spawnTypes': describe(spawnTypes),
      'rpcs': [
        for (final id in rpcs.keys.toList()..sort())
          [
            id,
            rpcs[id]!.codec.descriptor,
            rpcs[id]!.caller.code,
            rpcs[id]!.target.code,
            rpcs[id]!.local.code,
            rpcs[id]!.deliveryMode.name,
            rpcs[id]!.channel,
            // Unlimited RPCs keep the description they had before RPCs
            // could be limited.
            if (rpcs[id]!.rateLimit case final rateLimit?) limit(rateLimit),
          ],
      ],
      'fields': [
        for (final id in fields.keys.toList()..sort())
          [
            id,
            fields[id]!.codec.descriptor,
            fields[id]!.deliveryMode.name,
            fields[id]!.channel,
            // Authority-written fields keep the description they had before
            // fields could have another writer.
            if (fields[id]!.writer != FieldWriter.authority)
              fields[id]!.writer.code,
          ],
      ],
      // Schemas without input streams keep the description they had before
      // input streams existed.
      if (inputs.isNotEmpty)
        'inputs': [
          for (final id in inputs.keys.toList()..sort())
            [
              id,
              inputs[id]!.codec.descriptor,
              inputs[id]!.tick.inMicroseconds,
              inputs[id]!.deliveryMode.name,
              inputs[id]!.channel,
            ],
        ],
      'staticEntities': staticEntities.toList()..sort(),
      'joinRequest': joinRequest?.codec.descriptor,
      if (clientRateLimits.rpcs case final rpcs?) 'rpcLimit': limit(rpcs),
      if (clientRateLimits.statePerEntity case final state?)
        'stateLimit': limit(state),
    });
    return sha256.convert(utf8.encode(canonical)).toString();
  }
}

/// Collects registrations for a [ProtocolSchema].
final class ProtocolSchemaBuilder {
  final _spawnTypes = <String, SchemaEntry<Object?>>{};
  final _rpcs = <String, SchemaEntry<Object?>>{};
  final _fields = <String, SchemaEntry<Object?>>{};
  final _inputs = <String, SchemaEntry<Object?>>{};
  final _spawnTypeDefinitions = <String, SpawnType<Object?>>{};
  final _rpcDefinitions = <String, Rpc<Object?>>{};
  final _fieldDefinitions = <String, SyncField<Object?>>{};
  final _inputDefinitions = <String, InputStream<Object?>>{};
  final _staticEntities = <String, StaticEntity>{};
  SchemaEntry<Object?>? _joinRequest;
  ClientRateLimits? _clientRateLimits;

  /// Registers spawn type [id] with the [codec] for its construction data
  /// and returns its handle.
  ///
  /// Throws an [ArgumentError] if [id] is not a valid identifier or is
  /// already registered as a spawn type.
  SpawnType<T> addSpawnType<T>(SpawnTypeId id, ValueCodec<T> codec) =>
      addSpawnTypeDefinition(SpawnType<T>(id: id, codec: codec));

  /// Registers an existing spawn type handle, such as a `const` one, and
  /// returns it.
  ///
  /// The schema retains [type] itself, so sessions accept exactly this
  /// handle. Registering a handle has the same effect on the fingerprint as
  /// passing its identifier and codec to [addSpawnType].
  ///
  /// Throws an [ArgumentError] if the identifier of [type] is not valid or
  /// is already registered as a spawn type.
  SpawnType<T> addSpawnTypeDefinition<T>(SpawnType<T> type) {
    _add(_spawnTypes, 'spawn type', type.id.value, type.codec);
    _spawnTypeDefinitions[type.id.value] = type;
    return type;
  }

  /// Registers RPC [id] with the [codec] for its payload and returns its handle.
  ///
  /// [caller] controls permission independently of the destinations selected by
  /// [target]. [local] controls execution when the caller is a selected target.
  /// [rateLimit] bounds how often the host accepts calls from each client.
  /// All three policies, [deliveryMode], [channel], and [rateLimit] are
  /// included in the schema fingerprint.
  ///
  /// Throws an [ArgumentError] if [id] is not a valid identifier or is
  /// already registered as an RPC, [channel] is negative, or [rateLimit] is
  /// not valid.
  Rpc<T> addRpc<T>(
    RpcId id,
    ValueCodec<T> codec, {
    RpcCaller caller = RpcCaller.anyPeer,
    RpcTarget target = RpcTarget.host,
    RpcLocal local = RpcLocal.exclude,
    DeliveryMode deliveryMode = DeliveryMode.reliable,
    int channel = 0,
    RateLimit? rateLimit,
  }) => addRpcDefinition(
    Rpc<T>(
      id: id,
      codec: codec,
      caller: caller,
      target: target,
      local: local,
      deliveryMode: deliveryMode,
      channel: channel,
      rateLimit: rateLimit,
    ),
  );

  /// Registers an existing RPC handle, such as a `const` one, and returns it.
  ///
  /// The schema retains [rpc] itself, with its payload codec and routing
  /// policies, so sessions accept exactly this handle. Registering a handle
  /// has the same effect on the fingerprint as passing its identifier, codec,
  /// and policies to [addRpc].
  ///
  /// Throws an [ArgumentError] if the identifier of [rpc] is not valid or is
  /// already registered as an RPC, its channel is negative, or its rate
  /// limit is not valid.
  Rpc<T> addRpcDefinition<T>(Rpc<T> rpc) {
    _checkChannel(rpc.channel);
    if (rpc.rateLimit case final limit?) _checkRateLimit(limit, 'rateLimit');
    _add(_rpcs, 'RPC', rpc.id.value, rpc.codec);
    _rpcDefinitions[rpc.id.value] = rpc;
    return rpc;
  }

  /// Registers synchronized field [id] with the [codec] for its values and
  /// returns its handle. Incremental updates use [deliveryMode] on [channel].
  ///
  /// [writer] selects the peer that writes the field of each entity: its
  /// authority, or its owner. The writer, [deliveryMode], and [channel] are
  /// included in the schema fingerprint.
  ///
  /// Throws an [ArgumentError] if [id] is not a valid identifier or is
  /// already registered as a field, or [channel] is negative.
  SyncField<T> addField<T>(
    FieldId id,
    ValueCodec<T> codec, {
    DeliveryMode deliveryMode = DeliveryMode.reliable,
    int channel = 0,
    FieldWriter writer = FieldWriter.authority,
  }) => addFieldDefinition(
    SyncField<T>(
      id: id,
      codec: codec,
      deliveryMode: deliveryMode,
      channel: channel,
      writer: writer,
    ),
  );

  /// Registers an existing synchronized field handle, such as a `const` one,
  /// and returns it.
  ///
  /// The schema retains [field] itself, so sessions accept exactly this
  /// handle. Registering a handle has the same effect on the fingerprint as
  /// passing its identifier, codec, and settings to [addField].
  ///
  /// Throws an [ArgumentError] if the identifier of [field] is not valid or
  /// is already registered as a field, or its channel is negative.
  SyncField<T> addFieldDefinition<T>(SyncField<T> field) {
    _checkChannel(field.channel);
    _add(_fields, 'field', field.id.value, field.codec);
    _fieldDefinitions[field.id.value] = field;
    return field;
  }

  /// Registers input stream [id] with the [codec] for its inputs and returns
  /// its handle.
  ///
  /// Each input covers one [tick]. Inputs use [deliveryMode] on [channel].
  /// The tick, [deliveryMode], and [channel] are included in the schema
  /// fingerprint.
  ///
  /// Throws an [ArgumentError] if [id] is not a valid identifier or is
  /// already registered as an input stream, [tick] is not positive, or
  /// [channel] is negative.
  InputStream<T> addInput<T>(
    InputId id,
    ValueCodec<T> codec, {
    required Duration tick,
    DeliveryMode deliveryMode = DeliveryMode.reliable,
    int channel = 0,
  }) => addInputDefinition(
    InputStream<T>(
      id: id,
      codec: codec,
      tick: tick,
      deliveryMode: deliveryMode,
      channel: channel,
    ),
  );

  /// Registers an existing input stream handle, such as a `const` one, and
  /// returns it.
  ///
  /// The schema retains [input] itself, so sessions accept exactly this
  /// handle. Registering a handle has the same effect on the fingerprint as
  /// passing its identifier, codec, and settings to [addInput].
  ///
  /// Throws an [ArgumentError] if the identifier of [input] is not valid or
  /// is already registered as an input stream, its tick is not positive, or
  /// its channel is negative.
  InputStream<T> addInputDefinition<T>(InputStream<T> input) {
    if (input.tick <= Duration.zero) {
      throw ArgumentError.value(input.tick, 'tick', 'must be positive');
    }
    _checkChannel(input.channel);
    _add(_inputs, 'input stream', input.id.value, input.codec);
    _inputDefinitions[input.id.value] = input;
    return input;
  }

  /// Declares static entity [id], an entity that exists in every session
  /// without being spawned, and returns its handle.
  ///
  /// Each session registers the declared entities when it starts hosting or
  /// joining, before it handles any message. Every peer gives them the same
  /// entity IDs: sorted by identifier, they take the IDs from 1 up, as
  /// [ProtocolSchema.staticEntities] lists them. The host owns them and is
  /// their authority. Peers that declare different static entities have
  /// different fingerprints, so they cannot connect.
  ///
  /// Throws an [ArgumentError] if [id] is not a valid identifier or is
  /// already declared as a static entity.
  StaticEntity addStaticEntity(StaticEntityId id) {
    if (!isValidIdentifier(id.value)) {
      throw ArgumentError.value(
        id.value,
        'id',
        'is not a valid static entity identifier',
      );
    }
    if (_staticEntities.containsKey(id.value)) {
      throw ArgumentError.value(
        id.value,
        'id',
        'is already declared as a static entity',
      );
    }
    return _staticEntities[id.value] = StaticEntity(id: id);
  }

  /// Sets the [codec] of the data that clients send with their request to
  /// join, such as a player name or an access token.
  ///
  /// A client passes that data to `MultiplayerSession.join`, which sends it
  /// with the handshake. The host decodes and validates it, then passes it to
  /// its admission handler, which decides whether to admit the client. The
  /// codec's descriptor is part of the schema fingerprint. Without a join
  /// request codec, clients send no data.
  ///
  /// Throws a [StateError] if a join request codec is already set.
  void setJoinRequest<T>(ValueCodec<T> codec) {
    if (_joinRequest != null) {
      throw StateError('The join request codec is already set.');
    }
    _joinRequest = SchemaEntry<T>._('join request', codec);
  }

  /// Sets the [limits] that a host applies to the messages of each client
  /// across the schema: to all of its RPCs together, and to its state
  /// messages for each entity. Both are included in the schema fingerprint.
  ///
  /// Without client rate limits, only the [Rpc.rateLimit] of each RPC
  /// applies.
  ///
  /// Throws a [StateError] if client rate limits are already set, and an
  /// [ArgumentError] if a limit is not valid.
  void setClientRateLimits(ClientRateLimits limits) {
    if (_clientRateLimits != null) {
      throw StateError('The client rate limits are already set.');
    }
    if (limits.rpcs case final rpcs?) _checkRateLimit(rpcs, 'rpcs');
    if (limits.statePerEntity case final state?) {
      _checkRateLimit(state, 'statePerEntity');
    }
    _clientRateLimits = limits;
  }

  /// Creates a schema from the registrations made so far.
  ProtocolSchema build() => ProtocolSchema._(
    Map.of(_spawnTypes),
    Map.of(_rpcs),
    Map.of(_fields),
    Map.of(_inputs),
    Map.of(_spawnTypeDefinitions),
    Map.of(_rpcDefinitions),
    Map.of(_fieldDefinitions),
    Map.of(_inputDefinitions),
    Map.of(_staticEntities),
    _joinRequest,
    _clientRateLimits ?? const ClientRateLimits(),
  );

  static void _add<T>(
    Map<String, SchemaEntry<Object?>> entries,
    String kind,
    String id,
    ValueCodec<T> codec,
  ) {
    if (!isValidIdentifier(id)) {
      throw ArgumentError.value(id, 'id', 'is not a valid $kind identifier');
    }
    if (entries.containsKey(id)) {
      throw ArgumentError.value(id, 'id', 'is already registered as a $kind');
    }
    entries[id] = SchemaEntry<T>._(id, codec);
  }

  /// Half the largest integer that stays exact where integers are doubles,
  /// as on the web, so that refilling an allowance, measured in
  /// microsecond-messages, stays exact too.
  static const _maxAllowance = 0xFFFFFFFFFFFFF;

  static void _checkRateLimit(RateLimit limit, String name) {
    final period = limit.period.inMicroseconds;
    if (limit.count <= 0 || period <= 0 || limit.burst <= 0) {
      throw ArgumentError.value(
        limit,
        name,
        'count, period, and burst must be positive',
      );
    }
    if (period > _maxAllowance ~/ limit.burst || limit.count > _maxAllowance) {
      throw ArgumentError.value(limit, name, 'is too large');
    }
  }

  static void _checkChannel(int channel) {
    if (channel < 0) {
      throw ArgumentError.value(channel, 'channel', 'must be nonnegative');
    }
  }
}
