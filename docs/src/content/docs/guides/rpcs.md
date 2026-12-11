---
title: Typed RPCs
description: Declare RPCs, control who may send them and who runs them, and handle failures.
---

An RPC is a one-time message sent to an entity, such as "jump" or a chat line.
Every peer declares the same RPC in its schema and binds a handler to it; any
peer that is allowed to can then send it. [Your first session](/first-session/)
walks through a complete example.

## Declare an RPC

```dart
final steer = builder.addRpc(
  const RpcId('arena.player.steer'),
  const IntCodec(min: -1, max: 1),
  caller: RpcCaller.owner,
  target: RpcTarget.host,
);
```

This RPC carries a steering direction from -1 to 1. Only the entity's owner may
send it, and only the host runs it. The host checks who sent each message by
the connection it arrived on, so a client cannot pretend to be another peer.

Three settings control an RPC. Each has a default.

**`caller`: who may send it**

| Value | Who may send it |
| --- | --- |
| `RpcCaller.anyPeer` (default) | Any ready peer. |
| `RpcCaller.owner` | Only the entity's owner. |
| `RpcCaller.authority` | Only the entity's authority. |
| `RpcCaller.host` | Only the host. |

**`target`: who runs it**

| Value | Who runs it |
| --- | --- |
| `RpcTarget.host` (default) | The host. |
| `RpcTarget.owner` | The entity's owner. |
| `RpcTarget.authority` | The entity's authority. |
| `RpcTarget.all` | Every ready peer, including the host. |
| `RpcTarget.peer` | One peer, which the sender chooses with `peer:`. |

**`local`: whether the sender runs its own message**

| Value | Meaning |
| --- | --- |
| `RpcLocal.exclude` (default) | The sender does not run its own message, even if it is one of the targets. |
| `RpcLocal.include` | The sender runs its own message too, if it is one of the targets. |

For example, a host that sends an RPC targeted at the host needs
`local: RpcLocal.include`; otherwise the message has nowhere to go.

## Handle it

Bind a handler on each peer's attachment for the entity:

```dart
attachment.bindRpc(steer, (context, direction) {
  player.direction = direction;
});
```

Handlers run during `session.update()`, once the attachment is ready.
`context.sender` tells you which peer sent the message. In Flame, bind handlers
in `onNetworkAttach`, or let [code generation](/integrations/code-generation/)
bind them from `@RpcMethod` annotations.

## Send it

Once the session is hosting or ready, send the RPC to an entity:

```dart
session.callRpc(playerEntity, steer, 1);
```

For an RPC with `target: RpcTarget.peer`, choose the receiving peer with
`peer:`:

```dart
session.callRpc(roomEntity, whisper, 'Hello', peer: recipient);
```

Typed senders generated for Flame components take this peer as `to:` instead.

## When an RPC does not arrive

`callRpc` returns `true` when the local session accepts the message. That is
not a confirmation that it arrived or that the handler ran, and an RPC never
returns a result. When the host sends to several peers, some may receive the
message even though `callRpc` returns `false`. To find out about problems, watch
for these events from `session.poll()`:

- `RpcRejected`: a peer refused the message, for example because the sender was
  not allowed to send it.
- `RpcHandlerFailed`: a handler threw an error.

`callRpc` throws a `StateError` if the session is not hosting or ready yet, and
an `ArgumentError` for a handle from another schema or a value that the codec
rejects. Always use the handle that registration returned.

RPCs also follow these rules:

- **[Visibility](/guides/visibility/):** a client cannot send an RPC to an
  entity that it cannot see, and the host never delivers an RPC to a client
  that cannot see the entity.
- **[Rate limits](/guides/rate-limits/):** the host can limit how often each
  client sends RPCs.
- **[Delivery](/guides/delivery/):** each RPC has a delivery mode and a channel,
  reliable on channel 0 by default.

## RPC or synchronized field?

Use an RPC for a one-time event, such as an emote or an action request. RPCs
are not replayed: a client that joins later, or that starts seeing the entity
later, never receives earlier RPCs. For values that last, such as health or
position, use a [synchronized field](/guides/state-synchronization/), which
every client receives with its current value.

The [RPC example](https://github.com/bszarlej/maratus/tree/master/examples/rpc)
shows who may send each RPC and which peers run it, with a host and two clients
side by side.
