---
title: Sessions and lifecycle
description: Start, run, and close a session, react to its events, and configure timeouts.
---

A session connects your game to the other peers. It takes over a transport and
manages everything on top of it: which peers are in the game, the entities,
where RPCs go, and the synchronized state.

This page assumes you have run [your first session](/first-session/).

## Start a session

Create a `MultiplayerSession` with your game's schema, then start it with a
transport:

- The host calls `session.host(peer)` with a host transport.
- A client calls `session.join(peer)` with a client transport.

A host can play as soon as it starts. Its `session.state` is
`SessionState.hosting`. A client goes through several states before it can
play:

| Client state | What is happening |
| --- | --- |
| `SessionState.connecting` | The transport is opening the connection. |
| `SessionState.handshaking` | The host checks the client's protocol and decides whether to admit it. |
| `SessionState.synchronizing` | The client receives the current entities and state, and creates its local objects. |
| `SessionState.ready` | The client takes part in gameplay. |

An open connection alone does not mean that the game can start. Send gameplay
RPCs from a client only once it is `ready`.

On the host, `PeerJoined` reports that a client was admitted, and `PeerReady`
that it has finished synchronizing. Spawn a player's entity when the client
joins, so that the client receives it with the rest of the world. Wait for
`PeerReady` before you send that client one-time events such as RPCs.

## Run the session every frame

Call two methods from your game loop, in this order:

```dart
void tick() {
  session.update(); // Receive messages and apply changes from other peers.
  // Run your gameplay here.
  session.captureState(); // Send the state that this peer writes.
}
```

In Flame, `MultiplayerScope` makes these calls for you. Do not also call them
yourself.

## Handle events

The session reports what happens as events. Take them with `session.poll()`
after each update:

```dart
for (var event = session.poll(); event != null; event = session.poll()) {
  if (event case PeerJoined(:final peer)) {
    // A client joined: spawn its player here.
  }
}
```

| Event | Reported when |
| --- | --- |
| `SessionStateChanged` | This session changed state. When it disconnects, `reason` tells why. |
| `PeerJoined`, `PeerReady`, `PeerLeft` | A client was admitted, finished synchronizing, or left. |
| `PeerSuspended`, `PeerResumed` | The host lost a client's connection and is waiting for it to [resume](/guides/reconnecting/), or the client resumed. |
| `AuthorityChanged`, `OwnerChanged` | The host moved an entity's [authority or ownership](/concepts/ownership/) to another peer. |
| `RpcRejected` | An RPC was refused, for example because its sender is not allowed to send it. |
| `StateRejected` | Synchronized state was ignored, for example because its sender does not write that field or exceeded a [rate limit](/guides/rate-limits/). |
| `InputRejected` | The host ignored [prediction](/guides/prediction/) inputs from a client that does not own the entity. |
| `RpcHandlerFailed`, `SpawnHandlerFailed`, `PropertySyncFailed`, `AdmissionFailed`, `VisibilityFilterFailed` | Your code threw an error: an RPC handler, a spawn handler, a property getter, setter, or prediction step, an admission handler, or a visibility filter. |

`session.peers` lists the other peers in the session, never the local one. On a
client, it includes the host and the other clients. The `PeerJoined`,
`PeerReady`, and `PeerLeft` events, however, are only reported for clients.
Use `session.isReady(peer)` to check whether a peer is ready.

When updates stop arriving, `session.diagnostics` helps you find out why. It
reports traffic, queue sizes, latency, the host's time, and replication
activity.

## Timeouts

`SessionTimeouts` limits how long a session waits:

| Timeout | Default | What it limits |
| --- | --- | --- |
| `handshake` | 10 seconds | How long a client may take to be admitted, including the host's [admission decision](/guides/admission/). |
| `bootstrap` | 30 seconds | How long an admitted client may take to receive the world and become ready. |
| `idle` | 10 seconds | How long a session waits for any message from a connected peer. |
| `resume` | Off | How long a host keeps a disconnected client so it can [resume](/guides/reconnecting/). |

Each session pings the other side every second, so a peer that keeps calling
`update()` is never idle. When a connection breaks without closing, such as
when a phone loses its signal, the idle timeout drops that peer with
`DisconnectReason.timeout`. This works the same on every transport.

The idle timeout also drops a peer that stops calling `update()`. A client
whose game loop pauses for longer than the timeout is dropped, and a host that
pauses loses all its clients. To pause a game for everyone, keep updating the
session and pause only the gameplay.

If your app pauses a session on purpose, make the idle timeout longer or turn
it off:

```dart
final session = MultiplayerSession(
  schema: schema,
  timeouts: const SessionTimeouts(idle: Duration(seconds: 30)),
  // Or SessionTimeouts(idle: null) to wait as long as the transport is open.
);
```

The ping interval is a separate `MultiplayerSession` parameter, `pingInterval`,
and must be shorter than the idle timeout. To send no pings at all, pass
`pingInterval: null` and also turn off the idle timeout.

## Close a session

Call `session.close()` when the player leaves the game. This also closes the
transport. The WebSocket, ENet, and WebRTC transports finish closing in the
background; await their `done` future before your program exits:

```dart
session.close();
await peer.done;
```

When you start a new session with `host` or `join`, attach your local objects
again: attachments and static entities end with the session. Spawn handlers
registered with `session.bindSpawn` stay in place and create the new session's
objects.

A client that joins again gets a new peer ID and receives the whole world from
the start. To keep its identity through a short connection loss, use
[session resume](/guides/reconnecting/). In Flame, follow the
[component lifecycle](/integrations/flame/#component-lifecycle), so that the
engine and the session have one clear owner.
