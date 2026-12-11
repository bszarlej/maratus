---
title: Your first session
description: Run a host and a client, declare a shared protocol, and send your first messages.
---

In this tutorial, a client and a host greet each other with chat messages. A
multiplayer game has one *host*, which runs the game, and *clients*, which join
it. Each of them is a *peer*.

To keep things simple, both peers run in one Dart program and talk over a
simulated network. The same code works over a real network later.

**Before you start:** create a Dart console project, for example with
`dart create first_session`, and [add maratus](/getting-started/#install) to
it. You don't need Flutter, a server, or a network connection.

Replace the contents of `bin/first_session.dart` with this, then add the code
from each step inside `main()`, in order:

```dart
import 'package:maratus/maratus.dart';

void main() {
  // The code from each step goes here.
}
```

The [complete program](#run-the-program) is at the end of the page.

## 1. Declare the protocol

The protocol lists everything that peers can exchange. Every peer declares the
same protocol.

```dart
final builder = ProtocolSchemaBuilder();
final chatRoom = builder.addStaticEntity(const StaticEntityId('chat.room'));
final chatMessage = builder.addRpc(
  const RpcId('chat.message'),
  const StringCodec(maxLength: 240),
  caller: RpcCaller.anyPeer, // Any peer may send it.
  target: RpcTarget.peer, // The sender picks the peer that receives it.
);
final schema = builder.build();
```

This declares two things:

- **A chat room.** Messages are always sent *to* something: an *entity*, which
  is a networked object that every peer knows by the same ID. This room is a
  *static* entity, so it exists on every peer as soon as the game starts.
- **A chat message.** It is an *RPC*, a one-time message. Its content is a
  string of at most 240 characters. `caller` decides who may send it, here any
  peer, and `target` decides who receives it, here one peer that the sender
  picks for each message.

`builder.build()` turns these declarations into a *schema*, the finished
protocol that every session is created with.

Peers recognize each declaration by its ID, such as `'chat.room'`. Keep the IDs
the same in every version of your game that should play together.

## 2. Create a host and a client

```dart
final clock = ManualClock();
final network = InMemoryNetwork(clock: clock);
final host = MultiplayerSession(schema: schema, clock: clock);
final client = MultiplayerSession(schema: schema, clock: clock);
host.host(network.host());
client.join(network.connect());
```

A `MultiplayerSession` is one peer's part of the game. Here the host session
starts hosting, and the client session joins it.

`InMemoryNetwork` simulates the network inside your program, and `ManualClock`
lets the program decide when time passes. A real game uses a transport such as
WebSocket instead, and the real clock.

## 3. Listen for chat messages

```dart
void listenToChat(MultiplayerSession session, String name) {
  final attachment = session.attachEntity(
    session.staticEntity(chatRoom),
    isReady: () => true, // The room has nothing to load.
    isValid: () => true, // The room exists for the whole session.
  );
  attachment.bindRpc(chatMessage, (context, text) {
    print('$name received: $text');
  });
}

listenToChat(host, 'Host');
listenToChat(client, 'Client');
```

Each peer has its own copy of the chat room. `attachEntity` connects that copy
to your code, and `bindRpc` sets what happens when a chat message arrives: here,
the peer prints it.

`isReady` and `isValid` tell the session whether your object can handle
messages yet, and whether it still exists. The room is always ready, but a game
object that loads a sprite, for example, would not be ready until the sprite has
loaded.

## 4. Run the game loop

```dart
for (var frame = 0; frame < 120; frame++) {
  clock.advance(const Duration(milliseconds: 16));

  // Receive what the other peer sent.
  host.update();
  client.update();

  // Gameplay: steps 5 and 6 add code here.

  // Send synchronized state. This example has none yet.
  host.captureState();
  client.captureState();
}
```

A game runs in frames. In every frame, each session does three things, in this
order:

1. `update()` receives what the other peers sent, and applies it.
2. Your gameplay runs. Here, the peers greet each other.
3. `captureState()` sends the values that keep the game in sync. You will use
   it in the next tutorial.

## 5. The client greets the host

Before the loop, add a flag:

```dart
var clientGreeted = false;
```

Then, inside the loop, after `update()`:

```dart
if (client.state == SessionState.ready && !clientGreeted) {
  client.callRpc(
    client.staticEntity(chatRoom),
    chatMessage,
    'Hello from Client',
    peer: PeerId.host,
  );
  clientGreeted = true;
}
```

Joining takes a few frames. The client waits until its session is `ready`,
which means it has fully joined, and then sends its greeting through the chat
room. `peer` picks who receives it: `PeerId.host` is the host's ID, the same in
every session. The flag makes sure the client greets only once.

## 6. The host greets the client back

Also inside the loop, after `update()`:

```dart
for (var event = host.poll(); event != null; event = host.poll()) {
  if (event is PeerReady) {
    host.callRpc(
      host.staticEntity(chatRoom),
      chatMessage,
      'Hello from Host',
      peer: event.peer,
    );
  }
}
```

The session reports what happens in the game as *events*, which you read with
`poll()`. When a client has fully joined, the host receives a `PeerReady`
event, and greets it. The host cannot check the client's `state` itself: in a
real game, the client runs on another device. It needs no flag either, because
each client becomes ready only once.

The event's `peer` is the ID of the client that joined, so the greeting goes
to that client alone. Clients that joined earlier don't receive it again.

## 7. Close the sessions

After the loop:

```dart
client.close();
host.close();
```

Closing a session disconnects the peer and closes its transport. In a game, do
this when the player leaves.

## Run the program

<details>
<summary>The complete <code>bin/first_session.dart</code></summary>

```dart
import 'package:maratus/maratus.dart';

void main() {
  // 1. Declare the protocol: what the peers can exchange.
  final builder = ProtocolSchemaBuilder();
  final chatRoom = builder.addStaticEntity(const StaticEntityId('chat.room'));
  final chatMessage = builder.addRpc(
    const RpcId('chat.message'),
    const StringCodec(maxLength: 240),
    caller: RpcCaller.anyPeer, // Any peer may send it.
    target: RpcTarget.peer, // The sender picks the peer that receives it.
  );
  final schema = builder.build();

  // 2. Create a host and a client, connected by a simulated network.
  final clock = ManualClock();
  final network = InMemoryNetwork(clock: clock);
  final host = MultiplayerSession(schema: schema, clock: clock);
  final client = MultiplayerSession(schema: schema, clock: clock);
  host.host(network.host());
  client.join(network.connect());

  // 3. On each peer, print the messages that its chat room receives.
  void listenToChat(MultiplayerSession session, String name) {
    final attachment = session.attachEntity(
      session.staticEntity(chatRoom),
      isReady: () => true, // The room has nothing to load.
      isValid: () => true, // The room exists for the whole session.
    );
    attachment.bindRpc(chatMessage, (context, text) {
      print('$name received: $text');
    });
  }

  listenToChat(host, 'Host');
  listenToChat(client, 'Client');

  // 4. Run 120 frames of 16 milliseconds, about two seconds of game time.
  var clientGreeted = false;
  for (var frame = 0; frame < 120; frame++) {
    clock.advance(const Duration(milliseconds: 16));

    // Receive what the other peer sent.
    host.update();
    client.update();

    // 5. Once the client has joined, it greets the host.
    if (client.state == SessionState.ready && !clientGreeted) {
      client.callRpc(
        client.staticEntity(chatRoom),
        chatMessage,
        'Hello from Client',
        peer: PeerId.host,
      );
      clientGreeted = true;
    }

    // 6. When a client finishes joining, the host greets it back.
    for (var event = host.poll(); event != null; event = host.poll()) {
      if (event is PeerReady) {
        host.callRpc(
          host.staticEntity(chatRoom),
          chatMessage,
          'Hello from Host',
          peer: event.peer,
        );
      }
    }

    // Send synchronized state. This example has none yet.
    host.captureState();
    client.captureState();
  }

  // 7. Leave the game.
  client.close();
  host.close();
}
```

</details>

From your project directory, run:

```sh
dart run bin/first_session.dart
```

You should see:

```text
Host received: Hello from Client
Client received: Hello from Host
```

The manual clock simulates two seconds of frames, so the program finishes at
once.

## Try it yourself

Change the RPC's settings in step 1, and run the program again after each
change.

**Send messages to every peer.** Change `target` to `RpcTarget.all`, and remove
the `peer` argument from both `callRpc` calls. The output stays the same: with
one client, every peer other than the sender is the same peer as before. With
more clients, each would receive both greetings.

Keep the `peer` arguments and nothing is printed. A call names a peer exactly
when the RPC's target is `RpcTarget.peer`, so the host rejects both greetings.

**Let senders receive their own messages.** Starting from `RpcTarget.all`, add
`local: RpcLocal.include`:

```dart
final chatMessage = builder.addRpc(
  const RpcId('chat.message'),
  const StringCodec(maxLength: 240),
  caller: RpcCaller.anyPeer,
  target: RpcTarget.all,
  local: RpcLocal.include, // The sender receives its own message too.
);
```

Each peer now also prints its own greeting:

```text
Host received: Hello from Client
Host received: Hello from Host
Client received: Hello from Client
Client received: Hello from Host
```

**Send messages only to the host.** Change `target` to `RpcTarget.host`, without
the `peer` arguments. Only
`Host received: Hello from Client` is printed: the host's own greeting has
nowhere to go, so `callRpc` returns `false`.

[Typed RPCs](/guides/rpcs/) explains every option for who may send an RPC and
who receives it.

## Next steps

- [Replicate a player](/tutorials/replicated-player/) to create a game object
  for each client and keep its state in sync.
- Read [how maratus fits together](/concepts/overview/) for an overview of the
  design.
- When you are ready to run peers as separate programs,
  [choose a transport](/transports/). Real transports work while your game waits
  for the next frame, so call `update()` and `captureState()` from your game's
  regular frame loop instead of a `for` loop.
