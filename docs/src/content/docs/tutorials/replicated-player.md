---
title: Replicate a player
description: Spawn a player for each client, check its actions on the host, and keep its energy in sync.
---

In [your first session](/first-session/), a client sent a message to a chat
room. Now each client that joins gets a player. The client asks its player to
jump. The host decides whether the jump is allowed and spends the player's
energy, and the new energy value reaches the client automatically.

Both peers still run in one program over a simulated network. Create
`bin/replicated_player.dart` in the same project and add the code from each
step. The [complete program](#run-the-program) is at the end of the page.

## Who controls the player

Two roles decide who controls a networked object:

- The client is the player's **owner**. It sends the player's input, such as a
  jump request.
- The host is the player's **authority**. It runs the gameplay rules and
  decides the player's state, such as its energy.

This is the usual setup for players. Clients say what they want their players
to do, and the host decides what actually happens, so a client cannot simply
give itself more energy.

## 1. Create a player class

```dart
final class Player {
  Player(this.name);

  final String name;
  int energy = 100;
}
```

This is an ordinary Dart class, outside `main()`. Each peer creates its own
`Player` objects; the next steps connect them to the network.

## 2. Declare the protocol

Inside `main()`, declare what the peers exchange about players:

```dart
final builder = ProtocolSchemaBuilder();
final playerType = builder.addSpawnType(
  const SpawnTypeId('player'),
  const StringCodec(maxLength: 32), // Spawn data: the player's name.
);
final energy = builder.addField(
  const FieldId('player.energy'),
  const IntCodec(min: 0, max: 100),
);
final jump = builder.addRpc(
  const RpcId('player.jump'),
  const BoolCodec(),
  caller: RpcCaller.owner,
  target: RpcTarget.host,
);
final schema = builder.build();
```

Each declaration uses the feature that fits its data:

| Declaration | What it carries | Why |
| --- | --- | --- |
| `playerType`, a spawn type | The player's name | Every peer needs the name once, when it creates its `Player`. |
| `energy`, a synchronized field | The player's energy, from 0 to 100 | The value changes, and every peer needs the current one. |
| `jump`, an RPC | A jump request | A one-time request. `caller: RpcCaller.owner` lets only the player's owner send it, and `target: RpcTarget.host` runs it only on the host. |

The codec of a spawn type describes its *spawn data*: the data that a player
spawns with. Here it is the player's name, a string of at most 32 characters.
The host passes it to `spawn` (step 7), it travels to every peer with the new
entity, and each peer's spawn handler reads it as `context.data` (step 3).

## 3. Create players when they spawn

When the host *spawns* a player, maratus creates the player's entity on every
peer. Each peer then creates its own `Player` object for it. `bindSpawn` sets
the code that does this:

```dart
Map<NetworkEntity, Player> bindPlayers(MultiplayerSession session) {
  final players = <NetworkEntity, Player>{};
  session.bindSpawn(
    playerType,
    onSpawn: (context) {
      final player = Player(context.data);
      players[context.entity] = player;
      final attachment = session.attachEntity(
        context.entity,
        isReady: () => true,
        isValid: () => players[context.entity] == player,
      );
      // Steps 4 and 5 add code here.
    },
    onDespawn: players.remove,
  );
  return players;
}
```

`context.data` is the name that the host gave the player, and `context.entity`
is the player's entity. The function keeps each peer's players in a map, so
that the program can print their energy at the end. `onDespawn` removes a
player from the map when its entity is removed.

## 4. Handle the jump on the host

Inside `onSpawn`, bind the jump RPC to the player:

```dart
attachment.bindRpc(jump, (_, pressed) {
  if (pressed && player.energy >= 10) player.energy -= 10;
});
```

Both peers bind this handler, but only the host runs it, because the RPC's
target is the host. The handler also checks that the player has enough energy:
being allowed to send a request does not mean that the request succeeds. A real
game would check more, such as a cooldown or whether the player is on the
ground.

## 5. Keep the energy in sync

Also inside `onSpawn`, synchronize the energy:

```dart
attachment.synchronize([
  energy.property(
    get: () => player.energy,
    set: (value) => player.energy = value,
  ),
]);
```

The host, as the player's authority, reads the energy with `get` and sends it
when it changes. The client applies each value it receives with `set`. The
client never sends its own energy.

## 6. Create and connect the peers

```dart
final clock = ManualClock();
final network = InMemoryNetwork(clock: clock);
final host = MultiplayerSession(schema: schema, clock: clock);
final client = MultiplayerSession(schema: schema, clock: clock);
final hostPlayers = bindPlayers(host);
final clientPlayers = bindPlayers(client);
host.host(network.host());
client.join(network.connect());
```

This is the setup from the first tutorial, plus a call to `bindPlayers` for
each peer. Make that call before connecting, so that both peers can create
players as soon as the first one spawns.

## 7. Spawn a player for each client

The game loop is the same as in the first tutorial, and again the host reads
its events after `update()`. This time it reacts to `PeerJoined`, which the
session reports as soon as it admits a client, before the client has fully
joined. Spawning the player then makes it part of the world that the client
receives while joining:

```dart
for (var event = host.poll(); event != null; event = host.poll()) {
  if (event case PeerJoined(:final peer)) {
    host.spawn(
      playerType,
      'Alex',
      owner: peer,
      onOwnerLeft: OwnerLeftPolicy.despawn,
    );
  }
}
```

`'Alex'` is the player's name, the spawn data. `owner: peer` makes the client
that joined the player's owner, while the host stays its authority by default.
`OwnerLeftPolicy.despawn` removes the player when that client leaves.

## 8. Request a jump

Also in the game loop, the client asks its player to jump once it has joined:

```dart
if (client.state == SessionState.ready && !jumpRequested) {
  client.callRpc(clientPlayers.keys.single, jump, true);
  jumpRequested = true;
}
```

`clientPlayers.keys.single` is the entity of the client's only player.

## Run the program

<details>
<summary>The complete <code>bin/replicated_player.dart</code></summary>

```dart
import 'package:maratus/maratus.dart';

// 1. A player's game object. Each peer has its own.
final class Player {
  Player(this.name);

  final String name;
  int energy = 100;
}

void main() {
  // 2. Declare the protocol.
  final builder = ProtocolSchemaBuilder();
  final playerType = builder.addSpawnType(
    const SpawnTypeId('player'),
    const StringCodec(maxLength: 32), // Spawn data: the player's name.
  );
  final energy = builder.addField(
    const FieldId('player.energy'),
    const IntCodec(min: 0, max: 100),
  );
  final jump = builder.addRpc(
    const RpcId('player.jump'),
    const BoolCodec(),
    caller: RpcCaller.owner,
    target: RpcTarget.host,
  );
  final schema = builder.build();

  // 3. Create a Player object whenever a player entity spawns.
  Map<NetworkEntity, Player> bindPlayers(MultiplayerSession session) {
    final players = <NetworkEntity, Player>{};
    session.bindSpawn(
      playerType,
      onSpawn: (context) {
        final player = Player(context.data);
        players[context.entity] = player;
        final attachment = session.attachEntity(
          context.entity,
          isReady: () => true,
          isValid: () => players[context.entity] == player,
        );

        // 4. Handle the jump on the host.
        attachment.bindRpc(jump, (_, pressed) {
          if (pressed && player.energy >= 10) player.energy -= 10;
        });

        // 5. Keep the energy in sync.
        attachment.synchronize([
          energy.property(
            get: () => player.energy,
            set: (value) => player.energy = value,
          ),
        ]);
      },
      onDespawn: players.remove,
    );
    return players;
  }

  // 6. Create and connect the peers.
  final clock = ManualClock();
  final network = InMemoryNetwork(clock: clock);
  final host = MultiplayerSession(schema: schema, clock: clock);
  final client = MultiplayerSession(schema: schema, clock: clock);
  final hostPlayers = bindPlayers(host);
  final clientPlayers = bindPlayers(client);
  host.host(network.host());
  client.join(network.connect());

  var jumpRequested = false;
  for (var frame = 0; frame < 120; frame++) {
    clock.advance(const Duration(milliseconds: 16));
    host.update();
    client.update();

    // 7. Spawn a player for each client that joins.
    for (var event = host.poll(); event != null; event = host.poll()) {
      if (event case PeerJoined(:final peer)) {
        host.spawn(
          playerType,
          'Alex',
          owner: peer,
          onOwnerLeft: OwnerLeftPolicy.despawn,
        );
      }
    }

    // 8. Once the client has joined, it asks its player to jump.
    if (client.state == SessionState.ready && !jumpRequested) {
      client.callRpc(clientPlayers.keys.single, jump, true);
      jumpRequested = true;
    }

    host.captureState();
    client.captureState();
  }

  print('Host energy: ${hostPlayers.values.single.energy}');
  print('Client energy: ${clientPlayers.values.single.energy}');

  client.close();
  host.close();
}
```

</details>

Run it:

```sh
dart run bin/replicated_player.dart
```

You should see:

```text
Host energy: 90
Client energy: 90
```

Both peers show 90. The host spent 10 energy when it handled the jump, and then
sent the new value to the client.

A client that joins later receives the players that already exist, together
with their current state, so it would see this player's energy as 90 right
away, not 100. Its own player is a new entity that the host spawns when it
joins, so that one starts with 100.

## Next steps

- [Build a Flame game](/tutorials/flame-game/) that draws and moves players,
  with code generation writing the networking code.
- Learn [state synchronization](/guides/state-synchronization/) to control how
  often values are sent, and to smooth moving objects.
- Run the peers as separate programs with [WebSocket](/transports/websocket/),
  [ENet](/transports/enet/), or [WebRTC](/transports/webrtc/).
- Write less code by hand with [code generation](/integrations/code-generation/).
