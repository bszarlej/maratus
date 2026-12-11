---
title: Flame
description: Connect Flame components to a session, spawn them on every peer, and smooth or predict their movement.
---

`maratus_flame` connects Flame components to a multiplayer session. You add a
*scope*, which runs the session every frame, and a *spawner*, which creates a
component on every peer when an entity spawns. Each component then binds its
synchronized values and RPC handlers. The package includes everything in
`maratus`, so a game needs only this import.

This page assumes you know the basics from
[your first session](/first-session/) and
[replicate a player](/tutorials/replicated-player/). The networking concepts
are the same as in plain Dart. For a step-by-step introduction, follow
[build a Flame game](/tutorials/flame-game/) first.

## Installation

Requires Dart `>=3.11.0 <4.0.0`, Flutter `>=3.41.0`, and Flame `^1.38.2`.

```sh
flutter pub add maratus_flame
```

## Add multiplayer to a game

These steps add a networked player with synchronized health to an existing
`FlameGame`. Every peer runs the same code; only the host spawns players.

### 1. Create a networked component

```dart
class Player extends PositionComponent with NetworkedComponent {
  Player(this.networkEntity, this.healthField, this.health);

  @override
  final NetworkEntity networkEntity;
  final SyncField<int> healthField;
  int health;

  @override
  void onNetworkAttach(EntityAttachment attachment) {
    attachment.synchronize([
      healthField.property(
        get: () => health,
        set: (value) => health = value,
      ),
    ]);
  }
}
```

The `NetworkedComponent` mixin connects the component to its entity,
`networkEntity`. `onNetworkAttach` runs when the component is added under a
scope; bind the component's synchronized values and RPC handlers there.

### 2. Declare the protocol and start the session

```dart
final builder = ProtocolSchemaBuilder();
final playerType = builder.addSpawnType(
  const SpawnTypeId('game.player'),
  const IntCodec(min: 0, max: 100), // The player's starting health.
);
final healthField = builder.addField(
  const FieldId('game.player.health'),
  const IntCodec(min: 0, max: 100),
);
final session = MultiplayerSession(schema: builder.build());
if (isHost) {
  session.host(transport);
} else {
  session.join(transport);
}
```

`transport` is a host or client [transport](/transports/), such as a
`WebSocketHost` on the host and a `WebSocketClient` on each client. Every peer
must declare the same protocol.

### 3. Add a scope and a spawner

```dart
final spawner = MultiplayerSpawner()
  ..register(
    playerType,
    (context) => Player(context.entity, healthField, context.data),
  );
await game.add(MultiplayerScope(session: session, children: [spawner]));
if (isHost) session.spawn(playerType, 100);
```

- `MultiplayerScope` runs the session every frame. It calls `update()` before
  its components' gameplay, and `captureState()` after it.
- `MultiplayerSpawner` creates a `Player` component on each peer whenever a
  player entity spawns, and removes it when the entity is removed.
- The host spawns a player with 100 health. Every peer's spawner then creates
  a `Player`, which binds its health as it attaches.

Drawing the player and the gameplay are up to your game.

<details>
<summary>All three steps as one function</summary>

```dart
import 'package:flame/components.dart';
import 'package:flame/game.dart';
import 'package:maratus_flame/maratus_flame.dart';

Future<MultiplayerScope> addMultiplayer(
  FlameGame game,
  MultiplayerPeer transport, {
  required bool isHost,
}) async {
  final builder = ProtocolSchemaBuilder();
  final playerType = builder.addSpawnType(
    const SpawnTypeId('game.player'),
    const IntCodec(min: 0, max: 100), // The player's starting health.
  );
  final healthField = builder.addField(
    const FieldId('game.player.health'),
    const IntCodec(min: 0, max: 100),
  );
  final session = MultiplayerSession(schema: builder.build());
  if (isHost) {
    session.host(transport);
  } else {
    session.join(transport);
  }

  final spawner = MultiplayerSpawner()
    ..register(
      playerType,
      (context) => Player(context.entity, healthField, context.data),
    );
  final scope = MultiplayerScope(session: session, children: [spawner]);
  await game.add(scope);
  if (isHost) session.spawn(playerType, 100);
  return scope;
}

class Player extends PositionComponent with NetworkedComponent {
  Player(this.networkEntity, this.healthField, this.health);

  @override
  final NetworkEntity networkEntity;
  final SyncField<int> healthField;
  int health;

  @override
  void onNetworkAttach(EntityAttachment attachment) {
    attachment.synchronize([
      healthField.property(
        get: () => health,
        set: (value) => health = value,
      ),
    ]);
  }
}
```

</details>

## Spawn a player for each client

On the host, `session.spawn` creates an entity on every peer, and
`session.despawn` removes it. Each peer's spawner creates and removes the
matching components, including for entities that already existed when the peer
joined. Removing a component yourself does not remove its entity.

To react to session events, such as a client joining, pass `onEvent` to the
scope. The scope calls it with each event after it updates the session, and
before your components update:

```dart
MultiplayerScope(
  session: session,
  onEvent: (event) {
    if (event case PeerJoined(:final peer)) {
      session.spawn(playerType, 100, owner: peer);
    }
  },
  children: [spawner],
);
```

To find a component later, use `spawner.spawnedComponents[entity]`.
`spawner.componentsOwnedBy(peer)` lists the components of the entities that a
peer owns, such as its player.

## Decide who runs the gameplay

By default, the host is every entity's *authority*: it runs the entity's
gameplay and sends its synchronized values. In a component, run authoritative
gameplay, such as damage or scoring, only where `isNetworkAuthority` is `true`.

Making a client an entity's *owner*, with `owner:` in `session.spawn`, lets the
client control the entity's input. It can send RPCs that only the owner may
send, and write fields registered with `writer: FieldWriter.owner`.
`isNetworkOwner` tells whether this peer is the owner. Being the owner does not
make a client the authority, so it still cannot change the entity's other
values.

The host can hand over an entity's authority or ownership while the game runs,
so check `isNetworkAuthority` and `isNetworkOwner` each frame where it matters.
`ProximityVisibility` and `componentsOwnedBy` always follow the current owner.
See [ownership and authority](/concepts/ownership/).

## Smooth movement

Positions usually arrive only a few times a second, which makes other players'
movement look jerky. To smooth it, give the position property a
`Vector2Interpolator`. Peers that receive the position then see it glide
between the received values:

```dart
positionField.property(
  get: () => position,
  set: (value) => position.setFrom(value),
  interpolator: const Vector2Interpolator(teleportDistance: 200),
),
```

Here `positionField` is a `SyncField<Vector2>` registered with a
`Vector2Codec`; add the property to the component's `attachment.synchronize`
call. A jump of 200 units or more, such as a respawn, shows at once instead of
sliding across the screen. The scope applies the smoothed position before each
frame's gameplay.

## Limit visibility by distance

By default, every client receives every entity. To send each client only the
entities near its own player, add a `ProximityVisibility` inside the scope:

```dart
MultiplayerScope(
  session: session,
  children: [
    spawner,
    // Show within 80, hide beyond 95, and update five times a second.
    ProximityVisibility(showRange: 80, hideRange: 95, interval: 0.2),
  ],
);
```

On the host, it compares the positions of the `PositionComponent`s that each
client owns, such as its player, with the positions of all other entities:

- An entity enters a client's view within `showRange`, and leaves it only
  beyond `hideRange`. The gap stops entities at the edge from flickering in and
  out of view.
- The host checks distances every `interval` seconds, and at once when a new
  entity's component is added, so an entity that spawns far away never reaches
  the client.
- Entities without a position are left to the other visibility rules, and
  filters added with `session.addVisibilityFilter` still apply: a client sees
  an entity only if every filter allows it.
- To measure from something else, such as a spectator's camera, pass
  `viewersOf`.

When an entity leaves a client's view, the client's spawner removes its
component. If the entity comes back, the spawner creates a new component, which
starts from the entity's latest state. The [visibility guide](/guides/visibility/)
describes all the rules.

## Predict local movement

When the host is the authority, a player's own movement normally shows only
after a round trip to the host. Prediction moves the player at once on its
owner, and corrects it when the host's state arrives. The
[prediction guide](/guides/prediction/) explains how it works.

In a component, create the prediction in `onNetworkAttach`, before you
synchronize, and run it in `update` on every peer:

```dart
@override
void onNetworkAttach(EntityAttachment attachment) {
  _prediction = attachment.predict(
    state: positionField, // A Vector2Codec field.
    input: moveInput, // An input stream of steering directions.
    initial: position.clone(),
    step: (position, direction) => position + Vector2(direction * 4.0, 0),
    interpolator: const Vector2Interpolator(teleportDistance: 200),
  );
  attachment.synchronize([_prediction.property()]);
}

@override
void update(double dt) {
  super.update(dt);
  if (!isNetworkReady) return;
  position.setFrom(
    _prediction.update(
      readDirection(),
      Duration(microseconds: (dt * 1e6).round()),
    ),
  );
}
```

On the owner, `_prediction.update` applies the player's input and returns the
predicted position. On every other peer, it ignores the input and returns the
position to show.

With [code generation](/integrations/code-generation/#predict-the-owners-state),
you declare the prediction with annotations instead, and the generated code
runs it every frame, so the component needs no `onNetworkAttach` or `update`
code for it. Do not mix the two approaches: a component with `@SyncedField`
members cannot create a prediction by hand, because the generated code
synchronizes them before `onNetworkAttach` runs, and a prediction must be
created first. The
[prediction example](https://github.com/bszarlej/maratus/tree/master/examples/prediction)
uses annotations.

## Component lifecycle

- **Use one scope per session.** The scope updates the session before its
  components' gameplay, then calls their `captureNetworkState` hooks, and then
  sends the state. Do not also call `session.update()` or
  `session.captureState()` yourself.
- **The session runs only while the game loop runs.** When the engine pauses,
  for example because the app went to the background with Flame's default
  `pauseWhenBackgrounded`, the session stops too. After the
  [idle timeout](/concepts/sessions/#timeouts), the other peers drop it, and if
  it is the host, every client leaves. To pause a game for everyone, keep the
  engine running, stop the gameplay, and synchronize a paused state.
- **Bind in `onNetworkAttach`.** Bind RPC handlers and synchronized values
  there. They are disposed when the component is removed, and bound again if
  it is added back. Check `isNetworkReady` before you use the component's
  session in gameplay code.
- **Call `super`.** If you override `onLoad`, call `super.onLoad()` before any
  asynchronous work, so that RPCs wait while your assets load. Also call
  `super` in `onMount` and `onRemove` overrides.
- **Removing the scope ends the session.** Removing the scope, or its game,
  disposes the scope and closes its session. Pass `ownsSession: false` if other
  code manages the session. If you create a scope but never add it to the
  game, call `scope.dispose()` yourself. Create a new scope for every new game.

For a component that is not spawned, such as a scoreboard, declare a static
entity in the schema. After `host` or `join`, get it with
`session.staticEntity(...)`, use it as the component's `networkEntity`, and add
the component under the scope.

## Transports and delivery

The scope works with any transport: the WebSocket transport in `maratus`,
[`maratus_enet`](/transports/enet/), or [`maratus_webrtc`](/transports/webrtc/).
Choose one by platform and delivery needs; see
[choosing a transport](/transports/) and
[delivery and channels](/guides/delivery/).

## Examples

- [Host and client in one game](https://github.com/bszarlej/maratus/blob/master/packages/maratus_flame/example/main.dart):
  players steered with owner-only RPCs, with smoothed positions. It connects
  two sessions over an in-memory network in one window.
- [Prediction](https://github.com/bszarlej/maratus/tree/master/examples/prediction):
  a host and a client side by side, where the client's square moves at once
  despite the latency, then matches the host's state.
- [Code generation](/integrations/code-generation/): generate the protocol,
  component bindings, and typed RPC senders from annotations.

Report bugs in the [issue tracker](https://github.com/bszarlej/maratus/issues).
