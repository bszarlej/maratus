---
title: Delivery and channels
description: Choose reliable or unreliable delivery, and use separate channels for independent messages.
---

By default, every RPC and field is delivered *reliably*: messages always arrive,
in the order they were sent. That is the right choice for most messages. For
values that change constantly, such as positions, *unreliable* delivery can be
faster: a lost message is not sent again, because a newer value follows soon.

This guide builds on [RPCs](/guides/rpcs/) and
[state synchronization](/guides/state-synchronization/).

## Delivery modes

| Mode | Within a channel |
| ---- | ---------------- |
| `DeliveryMode.reliable` (default) | Every message arrives, in order, while the peers are connected. |
| `DeliveryMode.unreliableOrdered` | Messages can be lost. A message older than one already received is dropped. |
| `DeliveryMode.unreliable` | Messages can be lost or arrive out of order. |

A *channel* is an independent lane for messages. Messages on one channel never
wait for messages on another, so a lost reliable message on channel 0 does not
hold up channel 1. Ordering applies only within a channel and a delivery mode.

The WebSocket transport supports only reliable delivery on channel 0.
Unreliable delivery and more channels need [ENet](/transports/enet/) or
[WebRTC](/transports/webrtc/).

## Use unreliable delivery for a field

Set `deliveryMode` and `channel` when you declare an RPC, a field, or an input
stream:

```dart
final position = builder.addField(
  const FieldId('arena.player.position'),
  const DoubleCodec(),
  deliveryMode: DeliveryMode.unreliableOrdered,
  channel: 1,
);
```

Bind an unreliable field with `mode: SyncMode.always`, so that the next value
replaces a lost one, even when the value has stopped changing.
`attachment.synchronize` throws an `ArgumentError` otherwise. maratus never
lets an older value overwrite a newer one.

Unreliable RPCs are never sent again when lost, so use them only for messages
that may go missing.

Both the host's and the clients' transports must provide every channel that
the schema uses. Channels are numbered from 0, so to use channel 1, create both
ends with `channelCount: 2`. `session.host` and `session.join` throw an
`UnsupportedError` if the transport cannot deliver what the schema needs.

## What always stays reliable

The messages that keep the game consistent always travel reliably on channel 0,
whatever your settings: joining and leaving, spawning and despawning, changes of
owner or authority, and the state that a joining client receives first.

An unreliable message that arrives before the change it depends on, such as a
position update for an entity that has not been spawned yet, is dropped. A
reliable message waits instead, within the session's `pendingDeliveryLimits` and
its [bootstrap timeout](/concepts/sessions/#timeouts).

## Size limits

ENet and WebRTC limit each unreliable message to 1,000 bytes, including
maratus's own header. Reliable messages can be larger.

- State is split into several messages when needed. A single field that does
  not fit on its own reports `PropertySyncFailed`.
- A client's `callRpc` throws an `ArgumentError` for an unreliable RPC that is
  too large. When the host cannot deliver one, it reports `RpcRejected`.

## Test without a real network

`InMemoryNetwork` with a `ManualClock` can simulate delivery modes, latency,
and lost or delayed unreliable messages, with `dropNextUnreliable` and
`delayNextUnreliable`. Tests then run quickly and give the same result every
time.
