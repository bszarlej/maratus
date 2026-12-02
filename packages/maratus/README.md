<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus.svg"></a>
</p>

# maratus

Multiplayer sessions, typed RPCs, replicated entities, and property synchronization
for Dart. The core has no Flutter dependency and runs in native applications,
browsers, and dedicated hosts. Flame games can use
[`maratus_flame`](https://pub.dev/packages/maratus_flame), which re-exports this API.

## Installation

Requires Dart `>=3.11.0 <4.0.0`.

```sh
dart pub add maratus
```

## Send a typed RPC

Register the same protocol on the host and every client. This example declares
a static chat room and a message that any ready peer can send to everyone,
including itself:

```dart
import 'package:maratus/maratus.dart';

({ProtocolSchema schema, StaticEntity room, Rpc<String> chat}) createProtocol() {
  final builder = ProtocolSchemaBuilder();
  final room = builder.addStaticEntity(const StaticEntityId('chat.room'));
  final chat = builder.addRpc(
    const RpcId('chat.message'),
    const StringCodec(maxLength: 240),
    caller: RpcCaller.anyPeer,
    target: RpcTarget.all,
    local: RpcLocal.include,
  );
  return (schema: builder.build(), room: room, chat: chat);
}
```

Start a native host:

```dart
final protocol = createProtocol();
final session = MultiplayerSession(schema: protocol.schema);
session.host(await WebSocketHost.bind(port: 8080));
```

Or start a client, using the same schema:

```dart
final protocol = createProtocol();
final session = MultiplayerSession(schema: protocol.schema);
session.join(
  WebSocketClient.connect(Uri.parse('ws://localhost:8080/netcode')),
);
```

After `host` or `join`, bind the local room on each peer. This attachment stays
valid for the session's lifetime and is ready on its first update:

```dart
final entity = session.staticEntity(protocol.room);
final messages = <String>[];
session.attachEntity(entity, isReady: () => true, isValid: () => true)
  ..bindRpc(protocol.chat, (context, text) {
    messages.add('${context.sender.value}: $text');
  });
```

Keep updating the session as described below. Once the client reaches
`SessionState.ready`, or while hosting, send a message:

```dart
final accepted = session.callRpc(entity, protocol.chat, 'Hello');
```

The return value reports local acceptance, not remote execution or a gameplay
result. `caller` controls permission; `target` selects recipients; `local`
controls whether a caller that is also a recipient executes the RPC.
The host validates callers using their connections, not an identity in the payload.

## Session lifecycle

Drive a Dart session from the game loop in this order:

```dart
void tick() {
  session.update(); // Apply incoming messages and ready attachments.
  // Run gameplay here.
  session.captureState(); // Sample and send authoritative properties.
}
```

Flame's `MultiplayerScope` handles this ordering. Do not also drive its session
manually. Call `session.close()` when the game ends; the session owns and closes
its transport. Bind local entities again after starting a new session.

A transport connection is not gameplay readiness. Joining clients receive the
current entities and state, apply subsequent changes, and finish loading their
attachments before becoming ready. Transient RPCs are not replayed to late
joiners. Rejoining starts a fresh synchronization with a new peer identity,
unless the client [resumes](#resuming-after-a-connection-loss) its previous one.

Drain `session.poll()` during updates to handle lifecycle events and errors:

| Event | Meaning |
| ----- | ------- |
| `SessionStateChanged` | The local session changed state; includes a disconnect reason when applicable. |
| `PeerJoined`, `PeerReady`, `PeerLeft` | A client was admitted, finished synchronizing, or left. |
| `PeerSuspended`, `PeerResumed` | The host lost a client's connection and waits for it, or the client resumed. |
| `RpcRejected`, `RpcHandlerFailed` | An RPC was rejected or its handler failed. |
| `InputRejected` | The host ignored inputs from a client that does not own the entity, or that it does not predict. |
| `SpawnHandlerFailed`, `PropertySyncFailed`, `AdmissionFailed`, `VisibilityFilterFailed` | A local spawn, property, prediction step, admission, or visibility callback failed. |

`session.peers` excludes the local peer. On clients it includes the host and
other clients, but membership events describe only other clients. Use
`session.isReady(peer)` to check a remote peer's readiness.

`session.diagnostics` reports traffic, queue depths, latency, the host's time,
and replication activity.

### Timeouts

`SessionTimeouts` bounds how long a client may take to be accepted
(`handshake`, 10 seconds) and to load the host's entities (`bootstrap`, 30
seconds), and how long a session waits for any message from an accepted peer
(`idle`, 10 seconds). Each side pings the other every `pingInterval`, one second
by default, so a peer that keeps calling `update()` is never idle. A peer whose
connection broke without closing, such as a phone that lost its signal, is
dropped with `DisconnectReason.timeout` once the idle timeout passes, whichever
transport carries it.

The idle timeout also drops a peer that stops calling `update()`: a client whose
game loop pauses for longer is dropped, and a host that pauses loses its
clients. To pause a game for everyone, keep updating the session and pause the
gameplay instead. Applications that suspend a session on purpose can lengthen
the timeout or disable it:

```dart
final session = MultiplayerSession(
  schema: schema,
  timeouts: const SessionTimeouts(idle: Duration(seconds: 30)),
  // Or `SessionTimeouts(idle: null)` to wait as long as the transport stays
  // open.
);
```

The ping interval must be shorter than the idle timeout. To send no pings, with
`pingInterval: null`, also disable the idle timeout.

### Resuming after a connection loss

By default, a client whose connection breaks leaves at once, and its entities
follow their `OwnerLeftPolicy`. A Wi-Fi handover or a switch to mobile data then
removes the player from the game. Set `SessionTimeouts.resume` on the host to
keep such a client for a while instead:

```dart
final host = MultiplayerSession(
  schema: schema,
  timeouts: const SessionTimeouts(resume: Duration(seconds: 15)),
)..host(peer);
```

When a ready client's connection times out or fails, the host suspends it and
reports `PeerSuspended` on every peer. The client keeps its peer ID, the
entities it owns or is the authority of, and its visibility settings. Its
entities stay where they are, and nothing is despawned. While suspended, the
client is not ready, so RPCs addressed to it are rejected, and no state is
queued for it. A client that closes its session or is kicked leaves at once.

The host gives each client a `ResumeTicket` when it welcomes it. After losing
its connection, the client keeps the ticket in `session.resumeTicket` and joins
again with it over a new transport:

```dart
for (var event = session.poll(); event != null; event = session.poll()) {
  if (event case SessionStateChanged(state: SessionState.disconnected)
      when session.resumeTicket != null) {
    // Show "Reconnecting…", then join again, for example after a short delay.
    session.join(
      connectToHost(),
      request: joinRequest,
      resume: session.resumeTicket,
    );
  }
}
```

A failed attempt that times out or cannot connect keeps the ticket, so the
client can try again until the host's resume timeout passes.

If the host still holds the peer, it admits the client without
`onJoinRequest`, even while `admitting` is `false`, and sends it the current
entities and state, as for a late joiner. The client continues as the same peer,
and every peer reports `PeerResumed` once it is ready. The client starts from an
empty registry and spawns its entities again, as on any join, with their state
as the host has it.

A client that comes back after the resume timeout, or whose ticket the host
does not accept, joins as a new peer. The suspended client then leaves when its
time is up: every peer reports `PeerLeft`, and its entities follow their
`OwnerLeftPolicy`. Each ticket resumes a client once; a resumed client receives
a new one. A client that reconnects before the host notices that its old
connection broke takes over its peer from that connection.

### Host time

Each peer runs on its own monotonic clock. `session.hostTime` gives every peer
the time on the host's clock, so peers can agree on when something happens:

```dart
// On the host, which sends it to the clients, for example in an RPC: the
// round starts in three seconds on every peer.
final startsAt = session.hostTime! + const Duration(seconds: 3);

// Every frame on every peer, once it knows startsAt:
if (session.hostTime! >= startsAt) startRound();
```

On the host, it is its own clock's time. A client estimates it from the time in
the host's welcome, and then from the host's answers to its pings, every
`pingInterval`. Each answer places the host's time within half its round trip;
the estimate follows the answers with the shortest recent round trips, and
advances at the rate of the host's clock relative to the client's, so it keeps
up with a client clock that runs fast or slow. `session.hostTimeError` bounds
how far the estimate may be off: half the round trip of the answer it follows,
plus a millisecond per second since then and any correction still in progress.
The bound assumes that the estimated rate is off by at most a millisecond per
second; until two answers give the rate, the clocks are taken to run at the
same rate.

A new estimate never makes the time jump: the estimate runs up to half again as
fast, or half as fast, until it catches up, over at least a second. It never
runs backwards. `hostTime` is `null` while disconnected and until the host
welcomes the client. `session.diagnostics` reports the estimate, its error, and
`hostClockRate`, the rate of the host's clock relative to the session's.

## Replicated entities and state

The host creates entities with `session.spawn` and removes them with
`session.despawn`. Register a `SpawnType<T>` in the shared schema and install a
`session.bindSpawn` handler on each peer to construct its local representation.
Attach that representation with `session.attachEntity`; its `isReady` and
`isValid` callbacks control when it can receive updates and RPCs.

Each entity has two separate roles:

- **Owner:** the peer that controls the entity's input. It may call RPCs
  declared with `RpcCaller.owner`, writes owner-written fields, and sends the
  inputs of a prediction. The host can transfer the ownership at runtime.
- **Authority:** the peer that writes the entity's other synchronized
  properties. The host is the default authority, including for client-owned
  entities.

Bind registered `SyncField<T>` handles through `attachment.synchronize`, with
getters for sampling and setters for received values. Fields support initial-only,
changed-value, and periodic updates. Sampling defaults to a 50 ms interval,
independent of render frequency.

Give a property an interpolator to smooth values that arrive a few times a
second. Its setter then receives values blended between the received samples,
a short delay behind the newest, in each `update` in which they change:

```dart
attachment.synchronize([
  xField.property(
    get: () => x,
    set: (value) => x = value,
    interpolator: const DoubleInterpolator(teleportDistance: 200),
  ),
]);
```

Snapshots keep the authoritative values as they arrive. Pass
`applyInterpolated: false` when code on the peers that receive the field needs
the latest values, such as gameplay on the host that reads an owner-written
field, and read the blended values from `synchronizer.interpolated(xField)`
where they are shown.

Register a field with `writer: FieldWriter.owner` to let the entity's owner
write it, such as a player's movement input:

```dart
final input = builder.addField(
  const FieldId('arena.player.input'),
  const IntCodec(min: -1, max: 1),
  writer: FieldWriter.owner,
);
```

The host accepts owner-written values only from the owner and relays them to the
other clients, while the authority keeps writing the fields that result from
them, such as the player's position. One synchronizer can bind both kinds of
fields: each peer samples the fields it writes and applies the others. Unlike
RPCs, state is replaceable, so newer input replaces input that a congested
connection has not sent yet. Late joiners receive owner-written values in their
initial state.

Use `QuantizedDoubleCodec(min: -1000, max: 1000, step: 0.01)` when a field can
trade precision for smaller encoded values. `DoubleCodec` preserves values exactly.

The [Dart example](example/main.dart) demonstrates the complete flow: the host
spawns an avatar, its owner sends steering RPCs, and the host synchronizes its
position. The [generator guide](https://pub.dev/packages/maratus_generator) shows
the same bindings declared with annotations.

The host can transfer an entity's authority to a ready client or back to itself
with `session.transferAuthority(entity, peer)`. Transfers report
`AuthorityChanged`; state from the previous authority is rejected after the
transfer. Owner-written fields keep their writer. When an authority
disconnects, the host takes over surviving entities.
Set `onOwnerLeft: OwnerLeftPolicy.despawn` when spawning entities that should be
removed with their owner.

### Transfer ownership

The host can also hand an entity to another player during its lifetime, for
example when a player enters a vehicle, passes an item, or reconnects and
reclaims their avatar:

```dart
// A reconnecting player gets a new peer ID, so give them back the avatar that
// was kept with OwnerLeftPolicy.keep when they left.
session.transferOwnership(avatar, returningPeer);

// Hand over an entity that its owner also simulates, such as a
// client-authoritative vehicle, in one change.
session.transferOwnership(vehicle, driver, withAuthority: true);
```

A transfer keeps the entity's ID, children, and state, and reaches every peer in
revision order as an `OwnerChanged` event, preceded by `AuthorityChanged` when
the authority moves with it. Late joiners receive the current owner. The
guarantees match those of authority transfers:

- The entity has exactly one owner. The previous owner stops sending inputs and
  owner-written fields as soon as it applies the transfer. The host silently
  drops what it sent before that, and rejects its owner-only RPCs, inputs, and
  owner-written state afterwards, like those of any peer that is not the owner.
- The new owner continues from the latest owner-written values it received
  before it samples its own, and the previous owner falls back to the values
  the host accepted from it.
- With prediction, the input stream starts over: the previous owner drops its
  pending inputs and follows the authority's state, the host forgets the inputs
  it had not applied, and the new owner predicts from the latest authoritative
  state.
- A client that becomes the owner is shown the entity if it does not see it;
  the previous owner keeps seeing it only as its visibility decides.
- `OwnerLeftPolicy` applies to whoever owns the entity when they leave,
  including a new owner that leaves before the transfer reaches it.
- Children keep their owners; transfer each one that should move too. Transfer
  to `PeerId.host` to leave an entity without a client owner.

Ownership and authority stay separate roles. Without `withAuthority`, the
authority stays where it is. The owner predicts and sends inputs only while
the host or the owner itself is the authority, so when an entity's owner is
also its authority, move both together.

## Visibility

By default, every client sees every replicated entity. The host can limit what
each client receives, for example to leave out distant entities or another
team's units:

```dart
// Only the owner sees an entity spawned without public visibility.
final loot = session.spawn(
  lootType,
  data,
  owner: player,
  publicVisibility: false,
);
session.setVisibilityFor(loot, teammate, true); // Show it to one more client.

// Filters decide for the entities with public visibility.
session.addVisibilityFilter((entity, peer) => arena.isNear(peer, entity));

// Run the filters again whenever their answers may change.
session.updateVisibility();
```

The host decides what each client sees:

- A client always sees the entities that it owns or is the authority of, and
  their ancestors. It never sees an entity whose parent it does not see.
- Otherwise, the client's own visibility of the entity decides. Pass `null` to
  `setVisibilityFor` to remove it.
- Without one, a client sees an entity whose public visibility is `true` if
  every filter accepts it.

An entity that comes into a client's view arrives as it does for a late joiner:
its spawn record, then its latest state, so the client's spawn handler runs. One
that leaves the view is despawned for that client, with its descendants, and the
client receives none of its state and RPCs meanwhile. If it returns, the client
registers it again under the same ID, as a new `NetworkEntity`. RPCs are
moments, so a client never receives those it missed. Static entities are visible
to every client.

The host runs the filters when it spawns an entity, before its own spawn
handler, when a client joins, and in `updateVisibility`, for every client or one
`peer`. Filters must not change the session, and one that throws rejects the
entity and reports `VisibilityFilterFailed`. Changes to an entity's public or
per-client visibility take effect at once. `session.isVisibleTo(entity, peer)`
reports what a client sees.

In Flame games, the `ProximityVisibility` component of
[`maratus_flame`](https://pub.dev/packages/maratus_flame#add-multiplayer-to-a-game)
adds and updates a filter that shows each client the entities near its own.

RPCs follow visibility: the host rejects a client's calls on entities that it
does not show the client, and never delivers a call to a client that does not
see the entity. Transferring an entity's authority or ownership to a client
shows the entity to it first.

## Client-side prediction

With the host as authority, a player's input otherwise shows its effect only
after a round trip. To let the owner see its movement at once, register an input
stream with a fixed tick next to the field that the inputs advance:

```dart
final move = builder.addInput(
  const InputId('arena.player.move'),
  const IntCodec(min: -1, max: 1),
  tick: const Duration(milliseconds: 20),
);
final x = builder.addField(
  const FieldId('arena.player.x'),
  const DoubleCodec(min: 0, max: 2048),
);
```

On every peer, predict the field before synchronizing the entity, with a step
function that applies one input for one tick, and bind the prediction's
property:

```dart
double step(double x, int move) => (x + move * 4).clamp(0, 2048);

final prediction = attachment.predict(
  state: x,
  input: move,
  initial: spawnX,
  step: step,
  interpolator: const DoubleInterpolator(teleportDistance: 200),
);
attachment.synchronize([prediction.property()]);

// Every frame on every peer, after session.update():
final shown = prediction.update(readMove(), elapsed);
```

- On the owner, `prediction.update` advances the prediction every frame, also
  without input, as `advance` does. Each whole tick numbers the input, applies
  `step`, and keeps the input until the host acknowledges it. `captureState`
  sends the inputs. Elsewhere, it ignores the input and returns `presented`.
- The host applies each input once and in order during `update`, and reports
  the latest input it applied with the state it sends. It applies at most one
  tick of inputs per tick of its own clock after a short burst. The owner ticks
  at the pace of the [host's time](#host-time) rather than its own clock's, so
  an owner whose clock runs fast or slow sends inputs as fast as the host
  applies them.
- When the host's state arrives, the owner resets to it and applies the inputs
  that the host has not applied yet again. A difference blends out over
  `smoothing` with the interpolator, or shows at once without one.
- Every other peer presents the host's state, interpolated by the prediction's
  interpolator.

`step` must return the same state on the host and the owner for the same state
and input. States and inputs pass through their codecs before each step, so a
quantized codec does not make them drift apart. With unreliable delivery, each
input message repeats the inputs that the host has not acknowledged, so the next
message repairs a lost one.

To change the state outside the step, such as to respawn a player, set it on
the entity's authority:

```dart
prediction.state = spawnX; // On the host.
```

The new state replicates as usual. The owner resets to it when it arrives and
applies its newer inputs again, so a jump that the interpolator treats as a
teleport shows at once.

The [prediction example](https://github.com/bszarlej/maratus/tree/master/examples/prediction)
runs a host and a client side by side over a simulated network with latency.
The [generator guide](https://pub.dev/packages/maratus_generator#predict-the-owners-state)
shows the same prediction declared with annotations, which generated code runs
every frame.

### Late inputs

By default, the host waits for late inputs: the entity stands still on the host
until they arrive, and the host then applies up to a quarter of a second of them
at once. To keep the entity moving instead, so that gravity or momentum still
act while the owner's connection stalls, pass the input that means no control:

```dart
final prediction = attachment.predict(
  // ...
  idleInput: 0, // As if the player let go of the controls.
);
```

Once the owner's inputs are more than a quarter of a second late, the host
applies `idleInput` for each further tick. When the late inputs then arrive
together, as they do over an unreliable channel, the host applies the newest
quarter of a second of them at once and skips the older ones, which the idle
ticks replaced. Either way, the owner's prediction corrects to the host's state.

### Limitations

- The step sees only the entity's state and one input. Anything else that it
  reads, such as a level captured in its closure, must be the same on the host
  and the owner. The owner does not predict interactions with other entities,
  such as collisions with moving objects: the host's state corrects them when
  it arrives.
- Inputs that arrive in a burst of more than a quarter of a second after a
  delay wait on the host and delay the entity for the other peers for as long
  as the owner keeps sending. Beyond half a second, the host drops the oldest, and the
  owner's prediction corrects. An idle input avoids this after late inputs
  that arrive together.
- Prediction applies while the host is the entity's authority. An owner that
  becomes the authority continues from its prediction and applies its inputs
  directly; while another client is the authority, the owner's prediction
  pauses and follows that client's state. When the host transfers the
  ownership, the new owner starts a new input stream and predicts from the
  latest authoritative state.
- Prediction covers the entities a player controls; other entities are not
  rolled back.

## Delivery

RPCs and fields default to reliable delivery on channel zero. Optional
[`maratus_enet`](https://pub.dev/packages/maratus_enet) and
[`maratus_webrtc`](https://pub.dev/packages/maratus_webrtc)
transports also support unreliable delivery and independent channels:

| Mode | Behavior within a channel |
| ---- | ------------------------- |
| `DeliveryMode.reliable` | Ordered delivery while connected. |
| `DeliveryMode.unreliableOrdered` | Messages may be lost; messages older than the newest received one are discarded. |
| `DeliveryMode.unreliable` | Messages may be lost or reordered. |

Set `deliveryMode` and `channel` when registering an RPC, field, or input
stream. Configure both transport peers with enough channels, such as
`channelCount: 2` to use channel one. `host` and `join` reject transports that
cannot support the schema. WebSockets support only reliable channel zero.

Unreliable fields require `SyncMode.always`, so later samples can recover a lost
value even after it stops changing. Older state samples never overwrite newer
ones. Unreliable RPCs are not retried. Use separate channels for independent
streams: there is no global ordering across modes or channels.

Session control, spawning, authority and ownership transfers, initial state,
and late-join catch-up remain reliable on channel zero. Unreliable messages that arrive before
their required lifecycle changes are discarded; reliable messages wait within
`pendingDeliveryLimits` and the initialization timeout.

ENet and WebRTC limit unreliable messages to 1,000 encoded bytes, including the
session envelope. State groups are split when necessary; an individual field
that still cannot fit reports `PropertySyncFailed`. An oversized client RPC
throws `ArgumentError`; an oversized host delivery reports `RpcRejected`.

For deterministic tests, use `InMemoryNetwork` and `ManualClock`. Its optional
delivery modes, delays, and `dropNextUnreliable`/`delayNextUnreliable` controls
exercise connection behavior without real sockets.

## Admission and deployment

Hosts admit compatible clients by default. Set `session.onJoinRequest` to accept
or reject clients, optionally after checking credentials with your backend.
Register request data with `builder.setJoinRequest(codec)` and pass it to
`session.join(peer, request: data)`. Pending admission receives no replicated
world state. Set `session.admitting = false` to reject new join requests.

WebSocket hosting defaults to `127.0.0.1`. Bind to `0.0.0.0` for IPv4 LAN access,
allow the port through the firewall, and connect clients to the host's reachable
address. For HTTPS browser applications, provide a `wss:` endpoint, for example
through a TLS reverse proxy.

Desktop, Android, and iOS applications can host or join with all three transports.
Browsers can join over WebSockets and host or join over WebRTC. WebSocket and
ENet connections require a reachable host. See the WebRTC package guide for
signaling and STUN/TURN configuration.

## Rate limits

A client can send as many RPCs and state messages as its connection carries,
and the host decodes, validates, and handles each one. To bound that work, limit
how often the host accepts them from each client:

```dart
final builder = ProtocolSchemaBuilder()
  ..setClientRateLimits(
    const ClientRateLimits(
      // Every RPC a client calls, whichever its method.
      rpcs: RateLimit(60, Duration(seconds: 1), burst: 120),
      // The state messages a client sends for each entity it writes.
      statePerEntity: RateLimit(30, Duration(seconds: 1), burst: 60),
    ),
  );
final chat = builder.addRpc(
  const RpcId('chat.message'),
  const StringCodec(maxLength: 240),
  target: RpcTarget.all,
  // Two messages per second, after a burst of five.
  rateLimit: const RateLimit(2, Duration(seconds: 1), burst: 5),
);
```

`RateLimit(count, period, burst: burst)` gives each client an allowance of
`burst` messages, which refills at `count` per `period`. Each limit counts per
client, so one client exceeding it never affects another. A call counts toward
both its RPC's own limit and the `rpcs` limit, including calls that the host
then rejects for another reason. Only messages from clients count: the host's own calls,
the calls it delivers on a client's behalf, and the state it sends are never
limited. Input streams are not limited.

Each limit's `action` decides what happens to a message over it:

- `RateLimitAction.drop`, the default, ignores the message. The host reports
  `RpcRejected` or `StateRejected` with `rateLimited`; the client stays
  connected.
- `RateLimitAction.disconnect` disconnects the client. It reports
  `DisconnectReason.rateLimited`, and the host and other clients report
  `PeerLeft` with the same reason.

An honest client applies the RPC limits to its own calls: a call over a limit
is not sent, `callRpc` returns `false`, and the client reports `RpcRejected`
with `RpcRejection.rateLimited`. Clients do not hold back state, so choose
`statePerEntity` to fit what they capture.

To choose limits, start from the most that your game legitimately sends:

- For an RPC, the fastest a player can trigger it, such as a fire rate. Give
  `burst` room for input bursts, such as a key held down.
- For `rpcs`, the sum over the RPCs that a client calls at the same time.
- For `statePerEntity`, one message per capture interval for each delivery mode
  and channel among the fields a client writes: 20 per second for one reliable
  group at the default 50 ms interval. Large unreliable groups may split into
  more messages. A congested client sends held state when its queue drains, so
  leave burst room.

The client spends its allowance when it sends a call, and the host when the call
arrives. Network jitter can bunch calls that were sent evenly, so a client
sending at the full rate can exceed the limit at the host. Keep each limit well
above what your game sends, especially with `RateLimitAction.disconnect`.

Rate limits are part of the schema fingerprint, so every peer must use the same
limits.

## Protocol compatibility

Peers must use compatible protocol versions and identical schema fingerprints.
Explicit identifiers, codec descriptors, and delivery settings define the schema;
registration order does not matter. Generated and manual registrations can be
combined. Version custom codec descriptors when their wire meaning changes.

Sessions use binary encoding and batch state updates. Current binary format
version 2 cannot communicate with the earlier JSON or binary version 1 formats;
all peers must upgrade together. There is no wire-format fallback.

## License

[MIT](LICENSE).
