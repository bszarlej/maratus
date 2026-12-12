---
title: Visibility
description: Choose which entities each client receives.
---

By default, every client receives every spawned entity. With visibility, the
host can send each client only part of the world, for example to leave out
distant objects, or another team's units. A client does not even know about an
entity that it cannot see.

This guide assumes you know how [spawned entities](/concepts/entities-and-state/)
work.

## Hide or show entities

The host has three tools. Each one works on spawned entities; static entities
are always visible to every client.

**Public visibility** decides whether clients see an entity by default. Spawn an
entity with `publicVisibility: false` to hide it from everyone except its owner,
or change it later with `session.setPublicVisibility`:

```dart
final loot = session.spawn(
  lootType,
  data,
  owner: player,
  publicVisibility: false, // Only the owner sees it.
);
```

**Per-client visibility** overrides that for one client. Pass `null` to remove
the override again:

```dart
session.setVisibilityFor(loot, teammate, true); // The teammate sees it too.
session.setVisibilityFor(loot, teammate, null); // Back to the default.
```

**Filters** are functions that decide, for each entity and client, whether the
client sees it. They apply to entities with public visibility:

```dart
session.addVisibilityFilter((entity, peer) => isNear(entity, peer));
```

Here `isNear` stands for your own game logic. The host runs the filters when it
spawns an entity, when a client joins, and when you call
`session.updateVisibility()`. Call that whenever the answers may have changed,
for example a few times per second for distance-based filters. Pass `peer:` to
update a single client.

Filters must not change the session, such as by spawning entities. A filter
that throws an error hides the entity, and the session reports
`VisibilityFilterFailed`. Filters stay added when the session restarts; remove
one with `session.removeVisibilityFilter`.

## How the host decides

For each client and entity, the host applies these rules in order:

1. A client always sees the entities it owns or is the authority of, and their
   parents.
2. A client never sees an entity whose parent it does not see.
3. If you set a per-client visibility with `setVisibilityFor`, it decides.
4. Otherwise, the client sees the entity if its public visibility is `true`,
   and every filter allows it.

To check the result, call `session.isVisibleTo(entity, peer)` on the host.
Changes to public or per-client visibility take effect at once. When the host
hands an entity's authority or ownership to a client, that client sees the
entity from then on.

## What the client experiences

When an entity becomes visible to a client, the client receives it just like a
client that joins late: first the entity, then its current state. The client's
spawn handler runs and creates a game object for it.

When an entity stops being visible, it is removed on that client, together with
its children, and the client's despawn handler runs. Meanwhile, the client
receives none of the entity's state or RPCs. If the entity becomes visible
again, the client creates a new game object for it, with the same ID. RPCs sent
while it was hidden are never delivered later.

RPCs follow visibility too. The host refuses an RPC from a client to an entity
the client cannot see, and never delivers an RPC to a client that cannot see the
entity.

## In Flame

`ProximityVisibility` from `maratus_flame` adds a filter for you that shows each
client only the entities near its own player. See
[limit visibility by distance](/integrations/flame/#limit-visibility-by-distance).

The [visibility example](https://github.com/bszarlej/maratus/tree/master/examples/visibility)
shows a client that receives only the entities near its player.
