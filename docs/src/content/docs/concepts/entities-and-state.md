---
title: Entities and state
description: How networked entities relate to your game objects, and how they are created, kept in sync, and removed.
---

A `NetworkEntity` is the network identity of something in your game, such as a
player or a door. It is not the object that draws a sprite or runs physics.
Every peer knows the entity by the same ID, and each peer attaches its own game
object to it.

The [replicate a player](/tutorials/replicated-player/) tutorial shows all of
this in a runnable program.

## Static and spawned entities

| Kind | Created by | Good for |
| --- | --- | --- |
| Static | A declaration in the schema | Things that exist for the whole game, such as a chat room or a scoreboard. |
| Spawned | The host, with `session.spawn` | Things that come and go, such as players, vehicles, and projectiles. |

A static entity exists on every peer as soon as its session starts. After
`host` or `join`, get it with `session.staticEntity(handle)` and attach your
object to it. Static entities end with their session, so attach them again
after starting a new one.

For spawned entities, the schema declares a `SpawnType<T>`. Its codec
describes the *spawn data*: what every peer needs to create the object, such as
a player's name. Values that change later, such as the player's energy, belong
in [synchronized fields](/guides/state-synchronization/) instead.

## The life of a spawned entity

1. Every peer registers a spawn handler for the type with `session.bindSpawn`.
2. The host calls `session.spawn`. This gives the entity its ID, and sets its
   owner, its authority, and who can see it.
3. On each peer, the spawn handler creates a game object and attaches it to
   the entity with `session.attachEntity`.
4. Once the attachment is ready, it receives RPCs and synchronized values.
5. When the host removes the entity with `session.despawn`, each peer's despawn
   handler releases its game object.

A client that joins later receives the existing entities and their current
state, and creates its objects with the same spawn handlers. A spawn handler
registered while entities already exist runs for them at once.

## Ready and valid

`session.attachEntity` takes two callbacks:

- `isReady` tells whether your object has finished loading and can handle
  RPCs and received values.
- `isValid` tells whether your object still exists. Once it returns `false`,
  the attachment ends.

A joining client becomes ready only when all the entities it received are
ready. If a spawn handler neither attaches an entity nor marks it ready, the
client keeps waiting until its bootstrap timeout ends the attempt. If a spawn
handler throws an error, the session reports `SpawnHandlerFailed`, and a
joining client fails with `DisconnectReason.bootstrapFailed`.

Removing your object does not remove the entity: only the host can despawn
it. In Flame, `NetworkedComponent` and `MultiplayerSpawner` handle attaching
and releasing for you; see the
[component lifecycle](/integrations/flame/#component-lifecycle).

## Who writes each value

Each entity has one owner and one authority, which can be different peers.
Each synchronized field is written either by the entity's authority, the
default, or by its owner. The writer reads the value with a getter and sends
it; every other peer receives it and applies it with a setter.

Nothing is sent unless you declare it. Changing an ordinary Dart field does
not reach other peers. To synchronize a value, register a field in the schema
and bind it with `attachment.synchronize`; see
[state synchronization](/guides/state-synchronization/).

## Removing entities

`session.despawn(entity)` runs on the host. It also removes the entity's
children: entities spawned with that entity as their `parent:`, and their
children in turn.

When a client that owns an entity leaves, the entity follows the
`OwnerLeftPolicy` given to `spawn`: `keep`, the default, or `despawn`. If the
host [keeps disconnected clients](/guides/reconnecting/) for a while, the
policy applies only once that wait is over.

## Visibility changes and reconnects

[Visibility](/guides/visibility/) can hide an entity from one client while it
still exists on the host and the other clients. That client's despawn handler
runs, as if the entity were removed. If the entity becomes visible again, the
client creates a new object for it, with the same ID and the current state.

A client that reconnects also creates all its objects again. So do not rely on
one of your objects surviving a visibility change or a reconnect.
