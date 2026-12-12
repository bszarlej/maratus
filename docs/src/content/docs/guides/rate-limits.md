---
title: Rate limits
description: Limit how many RPCs and state messages the host accepts from each client.
---

A client can send as many messages as its connection carries, and the host has
to decode, check, and handle every one of them. A buggy or malicious client can
use this to slow the host down. Rate limits cap how many RPCs and state
messages the host accepts from each client.

Rate limits protect the host's processing time. To limit network bandwidth
instead, see the [ENet transport](/transports/enet/#bandwidth-limits).

## Declare limits

Rate limits are part of the schema. Set limits for all RPCs and all state
together with `setClientRateLimits`, and limits for single RPCs with
`rateLimit:`:

```dart
final builder = ProtocolSchemaBuilder()
  ..setClientRateLimits(
    const ClientRateLimits(
      // All RPCs from a client, of every kind together.
      rpcs: RateLimit(60, Duration(seconds: 1), burst: 120),
      // State messages from a client, counted separately for each entity.
      statePerEntity: RateLimit(30, Duration(seconds: 1), burst: 60),
    ),
  );
final chat = builder.addRpc(
  const RpcId('chat.message'),
  const StringCodec(maxLength: 240),
  target: RpcTarget.all,
  // At most five messages at once, then two per second.
  rateLimit: const RateLimit(2, Duration(seconds: 1), burst: 5),
);
```

Every peer must declare the same limits, because they are part of the
[protocol](/concepts/protocol/).

## How a limit counts

`RateLimit(count, period, burst: burst)` works like a bucket of tokens:

- Each client starts with `burst` tokens. If you leave out `burst`, it equals
  `count`.
- Each message uses one token.
- The bucket refills at `count` tokens per `period`, up to `burst`.
- A message that arrives when the bucket is empty is over the limit.

Each client has its own buckets, so one client going over a limit never affects
another. A chat message from a client in the example above uses a token from
both its own `chat` limit and the `rpcs` limit, even if the host then refuses
it for another reason.

Only messages from clients count. The host's own RPCs, the RPCs it passes on
for clients, and the state it sends are never limited. Prediction inputs are not
limited either.

## Choose what happens to extra messages

Each limit has an `action`:

- `RateLimitAction.drop`, the default, ignores the extra message. The host
  reports `RpcRejected` or `StateRejected` with the reason `rateLimited`, and
  the client stays connected.
- `RateLimitAction.disconnect` disconnects the client. The client reports
  `DisconnectReason.rateLimited`, and the host and other clients report
  `PeerLeft` with that reason.

```dart
rateLimit: const RateLimit(
  2,
  Duration(seconds: 1),
  burst: 5,
  action: RateLimitAction.disconnect,
),
```

A well-behaved client checks the RPC limits itself before sending. A call over
a limit is not sent: `callRpc` returns `false`, and the client reports
`RpcRejected` with `RpcRejection.rateLimited`. Clients do not hold back state,
though, so set `statePerEntity` high enough for what they send.

## Choose the numbers

Start from the most that your game sends legitimately:

- **A single RPC:** the fastest a player can trigger it, such as a weapon's fire
  rate. Leave `burst` room for bursts, such as a key held down.
- **`rpcs`:** the total of the RPCs that a client can send at the same time.
- **`statePerEntity`:** a client sends one state message per entity at each
  [interval](/guides/state-synchronization/#choose-how-often-values-are-sent),
  for each combination of delivery mode and channel that its fields use. At the
  default 50-millisecond interval, with reliable fields only, that is 20 per
  second. Large unreliable updates can be split into more messages, and a
  client whose connection was congested sends its waiting state at once, so
  leave room for bursts.

Leave a generous margin. The client counts a message when it sends it, but the
host counts it when it arrives, and network delays can bunch up messages that
were sent evenly. A client that sends at exactly the limit can then exceed it on
the host. This matters most with `RateLimitAction.disconnect`.
