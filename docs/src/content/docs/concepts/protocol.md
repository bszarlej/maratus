---
title: Protocol compatibility
description: Keep the protocol identical on every peer, and upgrade all peers together.
---

The protocol lists everything that peers can exchange: spawn types, static
entities, synchronized fields, RPCs, prediction input streams, the data that
clients send when they join, and client rate limits. Every peer builds the same
protocol, its *schema*, with `ProtocolSchemaBuilder` before it starts a
session. The protocol contains no game objects or handlers; you attach those
later.

## Give each declaration a stable ID

Name each declaration with an explicit ID, such as `arena.player.energy`. IDs
are separate from your Dart names, so renaming a class or a variable does not
change the protocol.

Registering a declaration returns a *handle*, such as a `SyncField<int>`. Keep
it, and use it whenever you bind or send that declaration.

## Use codecs to define valid values

Each declaration has a codec. The codec turns values into bytes and back, and
rejects values that are out of range. Give numbers, strings, and lists the
limits your game accepts, such as `IntCodec(min: 0, max: 100)`.

The codec is part of the protocol. If one peer changes `arena.player.energy`
from an integer to a double, or changes its range, it no longer matches the
other peers, even if the Dart type stays the same. Update every peer together.

## How peers check that they match

When a client connects, the host compares the client's schema *fingerprint*
with its own. The fingerprint covers:

- every ID and its codec,
- who may send each RPC, who receives it, and its rate limit,
- the delivery mode and channel of each RPC, field, and input stream,
- the writer of each field, and the tick of each input stream,
- the static entities, the join-request codec, and the client rate limits.

The order in which you register declarations does not matter, and you can mix
handwritten declarations with [generated ones](/integrations/code-generation/).
Generated code goes through the same check.

If the fingerprints differ, the host turns the client away with
`DisconnectReason.schemaMismatch`. Peers whose maratus releases speak
incompatible protocol versions disconnect with `DisconnectReason.versionMismatch`.

If you write your own codec, change its descriptor whenever its encoding or
meaning changes. Old and new peers then stop matching, instead of
misunderstanding each other's data.

## Upgrade all peers together

maratus has no compatibility mode for older releases. Upgrade the host and all
clients to the same release at the same time. For example, the current binary
format, version 2, cannot communicate with releases that used JSON or binary
format version 1.
