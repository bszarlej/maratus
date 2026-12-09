---
title: Code generation
description: Annotate your classes, and let maratus_generator write the protocol and binding code.
---

Declaring every RPC and field in the schema, and binding each one to your
objects, gets repetitive. With `maratus_generator`, you annotate your classes
instead, and the generator writes that code for you. The result is the same
protocol you would write by hand, so generated and handwritten declarations can
be mixed in one schema.

This page assumes you know how [entities and bindings](/concepts/entities-and-state/)
work. It uses a Flame component; the [Dart-only setup](#without-flame) works
the same way with a few manual calls. For a step-by-step introduction, follow
[build a Flame game](/tutorials/flame-game/).

## Installation

For a Flame game:

```sh
flutter pub add maratus_flame maratus_annotations dev:maratus_generator dev:build_runner
```

For a Dart program without Flame:

```sh
dart pub add maratus maratus_annotations dev:maratus_generator dev:build_runner
```

## Annotate a component

Create `player.dart`:

```dart
import 'package:flame/components.dart';
import 'package:maratus_annotations/maratus_annotations.dart';
import 'package:maratus_flame/maratus_flame.dart';

part 'player.g.dart';

@Networked(spawnType: 'arena.player')
final class Player extends Component with NetworkedComponent, _$Player {
  Player(@MaxLength(32) SpawnContext<String> context)
    : networkEntity = context.entity,
      name = context.data;

  @override
  final NetworkEntity networkEntity;

  final String name;
  String? lastEmote;

  @SyncedField('arena.player.score')
  @Range(min: 0, max: 10000)
  int score = 0;

  @RpcMethod(
    'arena.player.emote',
    caller: RpcCaller.owner,
    target: RpcTarget.all,
    local: RpcLocal.include,
  )
  void emote(@MaxLength(80) String text) => lastEmote = text;
}
```

What each annotation does:

- `@Networked(spawnType: 'arena.player')` makes `Player` a spawnable type. The
  constructor's `SpawnContext<String>` is its spawn data, here the player's
  name of at most 32 characters.
- `@SyncedField` synchronizes `score`, from 0 to 10,000. The entity's authority,
  the host by default, writes it.
- `@RpcMethod` turns `emote` into an RPC. Only the player's owner may send it,
  and every peer, including the sender, runs it.
- `part 'player.g.dart'` and the `_$Player` mixin connect the class to the
  generated code.

## Generate the code

Run the generator:

```sh
dart run build_runner build
```

It writes `player.g.dart`, which contains:

- `PlayerNet`: the protocol declarations, such as `PlayerNet.spawnType`, and a
  `register` method that adds them to a schema.
- `_$Player`: the mixin that binds the annotated members when the component
  attaches.
- `player.rpc`: typed methods for sending the component's RPCs.

Run the command again whenever you change the annotations.

## Use the generated code

Register the declarations on every peer before creating its session:

```dart
final builder = ProtocolSchemaBuilder();
PlayerNet.register(builder);
final session = MultiplayerSession(schema: builder.build());
```

After hosting or joining, add a scope and a spawner in your game's `onLoad`, on
every peer:

```dart
await add(
  MultiplayerScope(
    session: session,
    children: [
      MultiplayerSpawner()..register(PlayerNet.spawnType, Player.new),
    ],
  ),
);
```

The scope runs the session and closes it when the scope is removed. The spawner
creates a `Player` for each player entity, and the generated mixin binds its
annotated members before your own `onNetworkAttach` runs.

On the host, spawn a player for each client that joins:

```dart
session.spawn(
  PlayerNet.spawnType,
  'Alex',
  owner: peer,
  onOwnerLeft: OwnerLeftPolicy.despawn,
);
```

On the owner, send an emote with `player.rpc.emote('Hello')` once the component
is attached and the session is ready. It returns whether the local session
accepted the message, not whether it arrived. Calling `player.emote('Hello')`
directly only runs the method locally, without sending anything.

See the [Flame integration](/integrations/flame/) for the scope and the
component lifecycle.

## Configure delivery

RPCs and fields are delivered reliably on channel 0 by default. To send a field
unreliably on channel 1:

```dart
@SyncedField(
  'arena.player.x',
  mode: SyncMode.always,
  deliveryMode: DeliveryMode.unreliableOrdered,
  channel: 1,
)
double x = 0;
```

Unreliable fields need `mode: SyncMode.always`, so that the next value repairs a
lost one. `@RpcMethod` takes the same `deliveryMode` and `channel` arguments.
Unreliable delivery needs ENet or WebRTC; see [delivery and channels](/guides/delivery/).

## Let the owner write a field

Fields are written by the entity's authority by default. For input that the
owning player controls, make the owner the writer:

```dart
@SyncedField('arena.player.input', writer: FieldWriter.owner)
@Range(min: -1, max: 1)
int input = 0;
```

The owner then sends the member's value, and the host and the other clients
receive it. See [state synchronization](/guides/state-synchronization/#let-the-owner-write-a-field).

## Smooth received values

The examples from here on extend `PositionComponent` instead of `Component`, to
synchronize the inherited `position`. Declare a codec for positions as a
constant at the top level of the library:

```dart
const arenaPoint = Vector2Codec();
```

Positions arrive only a few times a second. Give the field an interpolator, and
the peers that receive it see the position glide between the received values:

```dart
@SyncedField(
  'arena.player.position',
  interpolator: Vector2Interpolator(teleportDistance: 50),
)
@UseCodec(arenaPoint)
Vector2 get syncedPosition => position;
set syncedPosition(Vector2 value) => position.setFrom(value);
```

The getter and setter connect the field to the component's `position`. The
session passes the smoothed values to the setter in each `update`, which the
scope runs before each frame's gameplay.

If gameplay code on those peers needs each value as it arrives, such as the host
reading an owner-written field, add `applyInterpolated: false`. Then read the
smoothed value where you draw, with
`networkSynchronizer?.interpolated(PlayerNet.syncedPosition)?.value`. Read it
the same way for a field without a setter.

## Predict the owner's state

[Prediction](/guides/prediction/) moves the player on its owner's screen at
once, instead of after a round trip to the host. This variant replaces the
position field from the previous section. Next to `arenaPoint`, declare a codec
for steering input:

```dart
const steering = Vector2Codec(
  x: DoubleCodec(min: -1, max: 1),
  y: DoubleCodec(min: -1, max: 1),
);
```

Then annotate a static *step* method with `@Prediction`. The step applies one
input for one tick:

```dart
/// Set from the arrow keys on the owner.
final direction = Vector2.zero();

@SyncedField(
  'arena.player.position',
  interpolator: Vector2Interpolator(teleportDistance: 50),
)
@UseCodec(arenaPoint)
Vector2 get syncedPosition => position;
set syncedPosition(Vector2 value) => position.setFrom(value);

@Prediction(
  'arena.player.move',
  of: 'syncedPosition',
  input: 'direction',
  tick: Duration(milliseconds: 20),
)
static Vector2 move(Vector2 position, @UseCodec(steering) Vector2 direction) =>
    position + direction * 4;
```

- `of` names the synchronized member that the step advances.
- `input` names the member that holds the owner's current input.
- The generator declares the input stream as `PlayerNet.move`, with the codec of
  the step's input parameter.

The generated code also runs the prediction every frame, before gameplay: on
the owner, it applies the current value of `direction`, and on every peer, it
passes the position to show to the `syncedPosition` setter. So the component
needs no code of its own for this. Without a setter, read the position to show
from `networkPredictor?.presented`.

The prediction holds the state, so assigning the member does not change it. To
move the player outside the step, such as to respawn it, set the state on the
entity's authority: `networkPredictor?.state = spawnPoint`. `@Prediction` also
takes the input's `deliveryMode` and `channel`, and the prediction's
`smoothing` and `idleInput`. The
[prediction example](https://github.com/bszarlej/maratus/tree/master/examples/prediction)
is a complete game.

## Data codecs

To send your own classes as RPC payloads or field values, annotate them with
`@NetworkCodec`, in a library with a generated part:

```dart
@NetworkCodec('arena.move_input@1')
final class MoveInput {
  const MoveInput(this.x, this.y);

  @WireKey('x')
  @Range(min: -1, max: 1)
  final double x;

  @WireKey('y')
  @Range(min: -1, max: 1)
  final double y;
}
```

This generates `MoveInputCodec`, and fields and parameters of type `MoveInput`
use it automatically.

- Each field that is sent needs a `@WireKey`. The keys, not the Dart names,
  identify the fields on the network, so you can rename or reorder the Dart
  fields freely.
- Decoding calls the class's unnamed constructor, with parameters named like
  the annotated fields. Every required parameter needs a matching `@WireKey`
  field.
- The descriptor, `'arena.move_input@1'`, is part of the protocol. Change it,
  for example to `@2`, whenever the keys, their codecs, or their meaning change.

## Without Flame

Annotate a plain Dart class with the same annotations, mix in `_$ClassName`,
and register the generated declarations in the same way. Then, in your
`session.bindSpawn` handler:

1. Create the object.
2. Attach its entity with `session.attachEntity`, with `isReady` and `isValid`
   callbacks that fit the object.
3. Pass the attachment to the object's generated `bindNetworkMembers` method,
   once per attachment.

The typed `player.rpc` senders are generated only for Flame components. Send
RPCs with `session.callRpc(entity, PlayerNet.emote, 'Hello')` instead. If the
class has a `@Prediction`, call its generated `updateNetworkMembers(elapsed)`
once per frame, between the session's `update()` and `captureState()`.

The [Dart example](https://github.com/bszarlej/maratus/blob/master/packages/maratus_generator/example/main.dart)
is a complete program with a host and a client.

## Rules and limits

**IDs and classes**

- Give every declaration a stable ID, such as `'arena.player.emote'`. Renaming a
  Dart member does not change its ID.
- `@Networked` and `@NetworkCodec` classes cannot be generic. A spawnable class
  needs exactly one constructor parameter of type `SpawnContext<T>`; that
  parameter's annotations choose the spawn data's codec.
- A class with annotated members must mix in `_$ClassName`. Its library must
  import `maratus` or `maratus_flame` without `show` or `hide`; an import prefix
  is fine.

**Codecs**

- The generator picks a codec for `bool`, `int`, `double`, `String`, enums,
  lists, nullable types, and classes annotated with `@NetworkCodec`. Strings and
  lists hold at most 256 items unless you set `@MaxLength`.
- Use `@Range` and `@MaxLength` to limit values. For any other type, add
  `@UseCodec` with a constant codec. A custom codec cannot be combined with
  `@Range` or `@MaxLength`.

**RPCs**

- RPC methods return `void`, `Future<void>`, or `FutureOr<void>`; an RPC never
  sends a result back. One parameter of type `RpcContext` may receive details
  such as the sender. All other parameters must be required.
- An RPC with one other parameter sends it with that parameter's codec. With
  none or several, they are sent together as a list. If you change their
  meaning or order without changing their codecs, raise
  `@RpcMethod(version: ...)`, which starts at 1.
- For `RpcTarget.peer`, the Flame sender has a required `to:` argument.

**Synchronized fields**

- All annotated fields of a class share one synchronizer, so do not also call
  `synchronize` or `predict` in `onNetworkAttach`.
- Received values, and smoothed values with an interpolator, go to the field's
  setter if it has one. To synchronize an inherited property, annotate a getter,
  and add a matching setter to receive values.
- `applyInterpolated: false` requires an interpolator, and has no effect on a
  predicted field. Read smoothed values that no setter receives from
  `networkSynchronizer`.

**Prediction**

- A class can have at most one `@Prediction` method. It must be static, take
  the state and one input as two required positional parameters, and return the
  next state.
- `of` names a `@SyncedField` member of the same class that the authority
  writes. The step takes and returns that member's type, and the member's
  annotations choose the state's codec.
- `input` names an instance field or getter of the same class, of the step's
  input type. The step's input parameter chooses the input's codec.
- The tick must be positive.
