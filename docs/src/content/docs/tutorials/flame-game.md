---
title: Build a Flame game
description: Build a small multiplayer Flame game step by step, with code generation.
---

In this tutorial, you build a small Flame game. Each client that joins gets a
colored square. The client steers its square with the arrow keys, the host moves
it, and every peer sees it move. Pressing Space makes the square flash on every
peer.

Instead of declaring the protocol by hand, as in the earlier tutorials, you
annotate the player component, and `maratus_generator` writes the networking
code for you.

To keep things simple, the host and the client run side by side in one window,
connected by a simulated network with 100 milliseconds of latency. You need no
server and only one device.

**Before you start:** you need Flutter `>=3.41.0`. It helps to have done
[your first session](/first-session/) and
[replicate a player](/tutorials/replicated-player/), which explain the ideas
used here, such as owners, authorities, and spawning.

The complete files are at the [end of the page](#run-the-game).

## 1. Create the project

Create an empty Flutter app and add the packages:

```sh
flutter create --empty flame_arena
cd flame_arena
flutter pub add flame maratus_flame maratus_annotations dev:maratus_generator dev:build_runner
```

`maratus_flame` connects Flame components to a session, `maratus_annotations`
provides the annotations, and `maratus_generator` with `build_runner` turns them
into code.

## 2. Create the player component

Create `lib/player.dart`:

```dart
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:maratus_annotations/maratus_annotations.dart';
import 'package:maratus_flame/maratus_flame.dart';

part 'player.g.dart';

/// The width and height of each peer's arena.
const arenaSize = 240.0;

@Networked(spawnType: 'arena.player')
class Player extends RectangleComponent
    with KeyboardHandler, NetworkedComponent, _$Player {
  Player(@Range(min: 0, max: 3) SpawnContext<int> context)
    : networkEntity = context.entity,
      super(
        position: Vector2.all(arenaSize / 2),
        size: Vector2.all(side),
        anchor: Anchor.center,
        paint: Paint()..color = colors[context.data],
      );

  static const side = 24.0;
  static const colors = [
    Color(0xffe0a458),
    Color(0xff65c7ad),
    Color(0xff8fa8ff),
    Color(0xffe57fb0),
  ];

  @override
  final NetworkEntity networkEntity;
}
```

This is an ordinary Flame `RectangleComponent`, which draws a colored square in
the middle of the arena, plus a few pieces for the network:

- `@Networked(spawnType: 'arena.player')` makes `Player` a type that the host
  can spawn on every peer.
- The constructor's `SpawnContext<int>` carries the *spawn data*, which the
  host chooses when it spawns a player. Here it is a color number from 0 to 3,
  and `@Range` makes sure that it stays in that range. `context.entity` is the
  player's entity, which the component stores as `networkEntity`.
- `NetworkedComponent` connects the component to its entity.
- `part 'player.g.dart'` and the `_$Player` mixin connect the class to the code
  that the generator writes in the next step. Until then, your editor shows
  errors for them.
- `KeyboardHandler` lets the component read the keyboard, which step 4 uses.

## 3. Generate the code

In a second terminal, in the project directory, start the generator:

```sh
dart run build_runner watch
```

It writes `lib/player.g.dart`, and keeps it up to date while you edit
`player.dart`, so leave it running. The generated file contains:

- `PlayerNet`: the protocol declarations, such as `PlayerNet.spawnType`, and a
  `register` method that adds them to a schema.
- `_$Player`: the mixin that connects the annotated members to the network.
- `rpc`: typed methods for sending the component's RPCs, which step 6 uses.

## 4. Read the owner's input

The client that owns a player steers it. Add this import at the top of
`player.dart`:

```dart
import 'package:flutter/services.dart';
```

Below `arenaSize`, add a codec for steering directions:

```dart
/// Steering directions, from -1 to 1 on each axis.
const steering = Vector2Codec(
  x: DoubleCodec(min: -1, max: 1),
  y: DoubleCodec(min: -1, max: 1),
);
```

Then add these members to the `Player` class:

```dart
/// The direction the owner steers in, which the owner writes.
@SyncedField('arena.player.direction', writer: FieldWriter.owner)
@UseCodec(steering)
Vector2 direction = Vector2.zero();

@override
bool onKeyEvent(KeyEvent event, Set<LogicalKeyboardKey> keysPressed) {
  if (!isNetworkOwner) return true;
  double axis(LogicalKeyboardKey minus, LogicalKeyboardKey plus) =>
      (keysPressed.contains(plus) ? 1.0 : 0.0) -
      (keysPressed.contains(minus) ? 1.0 : 0.0);
  direction.setValues(
    axis(LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight),
    axis(LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown),
  );
  return true;
}
```

`@SyncedField` synchronizes `direction`. With `writer: FieldWriter.owner`, the
player's owner sends it, and the other peers receive it. `@UseCodec(steering)`
limits each axis to the range from -1 to 1.

`onKeyEvent` turns the arrow keys into a direction. Only the owner reacts, which
`isNetworkOwner` checks. Here that matters because both arenas are in one
window, so the host's copy of the player sees the same keys.

## 5. Move the player on the host

The host is the player's authority: it moves the player and sends the position
to the clients. Below `steering`, add a codec for positions in the arena:

```dart
/// Positions inside the arena.
const arenaPoint = Vector2Codec(
  x: DoubleCodec(min: 0, max: arenaSize),
  y: DoubleCodec(min: 0, max: arenaSize),
);
```

Then add these members to the `Player` class:

```dart
static const speed = 120.0; // Pixels per second.

/// The player's position, which the host writes.
@SyncedField(
  'arena.player.position',
  interpolator: Vector2Interpolator(teleportDistance: 100),
)
@UseCodec(arenaPoint)
Vector2 get syncedPosition => position;
set syncedPosition(Vector2 value) => position.setFrom(value);

@override
void update(double dt) {
  super.update(dt);
  if (isNetworkAuthority) {
    position
      ..add(direction * speed * dt)
      ..clamp(Vector2.all(side / 2), Vector2.all(arenaSize - side / 2));
  }
}
```

- `update` moves the player only where `isNetworkAuthority` is `true`, which is
  the host. The host received `direction` from the owner in step 4.
- `@SyncedField` on the getter and setter synchronizes the component's
  `position`. The host reads it with the getter and sends it; the client writes
  each value it receives with the setter. `clamp` keeps the player inside the
  arena, which is also the range that `arenaPoint` allows.
- Positions arrive only 20 times a second. The `Vector2Interpolator` makes the
  square glide between them on the client instead of jumping. A jump of 100
  pixels or more would show at once.

## 6. Flash with an RPC

Last, let the owner make its square flash on every peer. The flash itself is a
Flame effect. Add this import at the top of `player.dart`:

```dart
import 'package:flame/effects.dart';
```

Then add this method to the `Player` class:

```dart
/// Makes the player flash on every peer. Only its owner may call it.
@RpcMethod(
  'arena.player.flash',
  caller: RpcCaller.owner,
  target: RpcTarget.all,
  local: RpcLocal.include,
)
void flash() {
  add(
    ColorEffect(
      const Color(0xffffffff),
      EffectController(duration: 0.15, reverseDuration: 0.15),
    ),
  );
}
```

`flash` adds a `ColorEffect`, which tints the square white over 0.15 seconds,
fades back over another 0.15 seconds, and then removes itself.
`@RpcMethod` turns `flash` into an RPC: only the owner may send it, and every
peer, including the owner, runs it.

To send it, add this to `onKeyEvent`, before `return true;`:

```dart
if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.space) {
  rpc.flash();
}
```

`rpc.flash()` is the typed sender that the generator wrote. It sends the RPC to
every peer. Calling `flash()` directly would only flash the square on this peer.

## 7. Create the game

Replace the contents of `lib/main.dart`. First, the game: it creates the
protocol, a simulated network, and a session for the host and the client, and
shows each peer's arena:

```dart
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/game.dart';
import 'package:flame/input.dart';
import 'package:flutter/widgets.dart' show runApp;
import 'package:maratus_flame/maratus_flame.dart';

import 'player.dart';

void main() => runApp(GameWidget(game: ArenaGame()));

/// A host's arena and a client's arena, side by side in one window.
class ArenaGame extends FlameGame with HasKeyboardHandlerComponents {
  @override
  Future<void> onLoad() async {
    final builder = ProtocolSchemaBuilder();
    PlayerNet.register(builder);
    final schema = builder.build();

    final network = InMemoryNetwork(
      clock: const SystemClock(),
      latency: const Duration(milliseconds: 100),
    );
    final host = MultiplayerSession(schema: schema)..host(network.host());
    final client = MultiplayerSession(schema: schema)..join(network.connect());

    await addAll([
      PeerView('Host', host)..position = Vector2(20, 40),
      PeerView('Client', client)..position = Vector2(arenaSize + 40, 40),
    ]);
  }
}
```

`PlayerNet.register` adds the generated declarations to the schema.
`HasKeyboardHandlerComponents` passes key presses to components such as
`Player`.

Then, at the end of the same file, add the arena of one peer:

```dart
/// One peer's arena: a frame, a title, and the peer's session.
class PeerView extends PositionComponent {
  PeerView(this.title, this.session) : super(size: Vector2.all(arenaSize));

  final String title;
  final MultiplayerSession session;

  static final _border = Paint()
    ..style = PaintingStyle.stroke
    ..color = const Color(0xff8899aa);

  @override
  Future<void> onLoad() async {
    await addAll([
      TextComponent(text: title, position: Vector2(0, -30)),
      MultiplayerScope(
        session: session,
        onEvent: onEvent,
        children: [
          MultiplayerSpawner()..register(PlayerNet.spawnType, Player.new),
        ],
      ),
    ]);
  }

  void onEvent(SessionEvent event) {
    // The host spawns a player for each client that joins.
    if (session.isHost && event is PeerJoined) {
      session.spawn(
        PlayerNet.spawnType,
        event.peer.value % Player.colors.length, // The player's color.
        owner: event.peer,
        onOwnerLeft: OwnerLeftPolicy.despawn,
      );
    }
  }

  @override
  void render(Canvas canvas) => canvas.drawRect(size.toRect(), _border);
}
```

Each arena contains a `MultiplayerScope` and a `MultiplayerSpawner`:

- The scope runs the peer's session every frame: it calls `update()` before
  the components update, and `captureState()` after. You never call them
  yourself.
- The spawner creates a `Player` component whenever a player entity spawns, and
  removes it when the entity is removed. `Player.new` is the constructor from
  step 2, which receives the `SpawnContext`.
- `onEvent` receives the session's events. When a client joins, the host spawns
  a player owned by that client. The second argument of `spawn` is the spawn
  data: the color number that the constructor reads as `context.data`.

## Run the game

<details>
<summary>The complete <code>lib/player.dart</code></summary>

```dart
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/effects.dart';
import 'package:flutter/services.dart';
import 'package:maratus_annotations/maratus_annotations.dart';
import 'package:maratus_flame/maratus_flame.dart';

part 'player.g.dart';

/// The width and height of each peer's arena.
const arenaSize = 240.0;

/// Positions inside the arena.
const arenaPoint = Vector2Codec(
  x: DoubleCodec(min: 0, max: arenaSize),
  y: DoubleCodec(min: 0, max: arenaSize),
);

/// Steering directions, from -1 to 1 on each axis.
const steering = Vector2Codec(
  x: DoubleCodec(min: -1, max: 1),
  y: DoubleCodec(min: -1, max: 1),
);

@Networked(spawnType: 'arena.player')
class Player extends RectangleComponent
    with KeyboardHandler, NetworkedComponent, _$Player {
  Player(@Range(min: 0, max: 3) SpawnContext<int> context)
    : networkEntity = context.entity,
      super(
        position: Vector2.all(arenaSize / 2),
        size: Vector2.all(side),
        anchor: Anchor.center,
        paint: Paint()..color = colors[context.data],
      );

  static const side = 24.0;
  static const speed = 120.0; // Pixels per second.
  static const colors = [
    Color(0xffe0a458),
    Color(0xff65c7ad),
    Color(0xff8fa8ff),
    Color(0xffe57fb0),
  ];

  @override
  final NetworkEntity networkEntity;

  /// The player's position, which the host writes.
  @SyncedField(
    'arena.player.position',
    interpolator: Vector2Interpolator(teleportDistance: 100),
  )
  @UseCodec(arenaPoint)
  Vector2 get syncedPosition => position;
  set syncedPosition(Vector2 value) => position.setFrom(value);

  /// The direction the owner steers in, which the owner writes.
  @SyncedField('arena.player.direction', writer: FieldWriter.owner)
  @UseCodec(steering)
  Vector2 direction = Vector2.zero();

  /// Makes the player flash on every peer. Only its owner may call it.
  @RpcMethod(
    'arena.player.flash',
    caller: RpcCaller.owner,
    target: RpcTarget.all,
    local: RpcLocal.include,
  )
  void flash() {
    add(
      ColorEffect(
        const Color(0xffffffff),
        EffectController(duration: 0.15, reverseDuration: 0.15),
      ),
    );
  }

  @override
  bool onKeyEvent(KeyEvent event, Set<LogicalKeyboardKey> keysPressed) {
    if (!isNetworkOwner) return true;
    double axis(LogicalKeyboardKey minus, LogicalKeyboardKey plus) =>
        (keysPressed.contains(plus) ? 1.0 : 0.0) -
        (keysPressed.contains(minus) ? 1.0 : 0.0);
    direction.setValues(
      axis(LogicalKeyboardKey.arrowLeft, LogicalKeyboardKey.arrowRight),
      axis(LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown),
    );
    if (event is KeyDownEvent && event.logicalKey == LogicalKeyboardKey.space) {
      rpc.flash();
    }
    return true;
  }

  @override
  void update(double dt) {
    super.update(dt);
    if (isNetworkAuthority) {
      position
        ..add(direction * speed * dt)
        ..clamp(Vector2.all(side / 2), Vector2.all(arenaSize - side / 2));
    }
  }
}
```

</details>

<details>
<summary>The complete <code>lib/main.dart</code></summary>

```dart
import 'dart:ui';

import 'package:flame/components.dart';
import 'package:flame/game.dart';
import 'package:flame/input.dart';
import 'package:flutter/widgets.dart' show runApp;
import 'package:maratus_flame/maratus_flame.dart';

import 'player.dart';

void main() => runApp(GameWidget(game: ArenaGame()));

/// A host's arena and a client's arena, side by side in one window.
class ArenaGame extends FlameGame with HasKeyboardHandlerComponents {
  @override
  Future<void> onLoad() async {
    final builder = ProtocolSchemaBuilder();
    PlayerNet.register(builder);
    final schema = builder.build();

    final network = InMemoryNetwork(
      clock: const SystemClock(),
      latency: const Duration(milliseconds: 100),
    );
    final host = MultiplayerSession(schema: schema)..host(network.host());
    final client = MultiplayerSession(schema: schema)..join(network.connect());

    await addAll([
      PeerView('Host', host)..position = Vector2(20, 40),
      PeerView('Client', client)..position = Vector2(arenaSize + 40, 40),
    ]);
  }
}

/// One peer's arena: a frame, a title, and the peer's session.
class PeerView extends PositionComponent {
  PeerView(this.title, this.session) : super(size: Vector2.all(arenaSize));

  final String title;
  final MultiplayerSession session;

  static final _border = Paint()
    ..style = PaintingStyle.stroke
    ..color = const Color(0xff8899aa);

  @override
  Future<void> onLoad() async {
    await addAll([
      TextComponent(text: title, position: Vector2(0, -30)),
      MultiplayerScope(
        session: session,
        onEvent: onEvent,
        children: [
          MultiplayerSpawner()..register(PlayerNet.spawnType, Player.new),
        ],
      ),
    ]);
  }

  void onEvent(SessionEvent event) {
    // The host spawns a player for each client that joins.
    if (session.isHost && event is PeerJoined) {
      session.spawn(
        PlayerNet.spawnType,
        event.peer.value % Player.colors.length, // The player's color.
        owner: event.peer,
        onOwnerLeft: OwnerLeftPolicy.despawn,
      );
    }
  }

  @override
  void render(Canvas canvas) => canvas.drawRect(size.toRect(), _border);
}
```

</details>

Make sure the generator from step 3 has finished, or run
`dart run build_runner build` once. Then run the game, for example in Chrome:

```sh
flutter run -d chrome
```

You can also run it on your desktop, such as with `-d windows`, `-d macos`, or
`-d linux`.

The window shows the host's arena on the left and the client's on the right.
Each contains the client's square. Click the game so that it has keyboard
focus, then:

- **Press the arrow keys.** The square moves in the host's arena first, and
  then in the client's. The client's input travels to the host, the host moves
  the square, and the new position travels back. With 100 milliseconds of
  latency each way, plus the smoothing, the client sees its own movement about
  a third of a second late.
- **Press Space.** The square flashes in both arenas.

## What happened

1. The host spawned a player when the client joined, with a color as spawn
   data. Each peer's spawner created its own `Player` component.
2. On the client, the owner, the arrow keys changed `direction`, which the
   client sent to the host.
3. On the host, the authority, `update` moved the player, and the host sent its
   position back. The client smoothed the received positions.
4. Space sent the `flash` RPC, which every peer ran.

The generator wrote all the protocol declarations and bindings from your
annotations. You never called `session.update()`, `captureState()`, or
`attachEntity` yourself: the scope and the spawner did.

## Next steps

- The client's own movement lags because the host decides it. Remove that delay
  with [client-side prediction](/guides/prediction/); the
  [code generation guide](/integrations/code-generation/#predict-the-owners-state)
  shows how to declare it with `@Prediction`.
- Run the host and the client as two separate apps, by replacing the in-memory
  network with a real [transport](/transports/), such as
  [WebSocket](/transports/websocket/).
- Read the [Flame integration](/integrations/flame/) for the component
  lifecycle, smoothing, and visibility by distance.
