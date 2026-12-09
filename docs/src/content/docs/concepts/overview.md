---
title: How maratus fits together
description: Learn the main parts of maratus, the roles peers play, and how to choose what to send over the network.
---

maratus does not copy whole Dart objects or Flame components to other players.
Instead, your game declares exactly what travels over the network: which
objects exist on every peer, which messages peers can send, and which values
stay in sync. Each peer then connects those declarations to its own game
objects.

If you have not run a session yet, start with [your first session](/first-session/).

## Key terms

| Term | Meaning |
| --- | --- |
| Peer | One running copy of your game that takes part in a session. |
| Host | The peer that runs the session. Other peers connect to it, and it relays their messages. |
| Client | A peer that joins the host's session. |
| Entity | A networked object, such as a player or a door, that every peer knows by the same ID. |
| Spawn | Create an entity on the host and on every client. |
| RPC | A one-time message sent to an entity, such as "jump" or a chat line. |
| Synchronized field | A value of an entity, such as health, that is kept the same on every peer. |

## The four parts of a multiplayer game

| Part | What it does | Example |
| --- | --- | --- |
| Protocol schema | Lists everything peers can exchange, with names, data formats, permissions, and delivery settings. | A player type, a jump RPC, and an energy field. |
| Session | Admits peers, routes messages, and keeps entities and their state in sync. | A host that admits clients and spawns their players. |
| Transport | Carries the messages between peers. | WebSocket, ENet, WebRTC, or an in-memory network. |
| Local bindings | Connect each entity to a game object on each peer. | An attachment for a Dart object, or a Flame `NetworkedComponent`. |

The core `maratus` package provides the schema, the session, the WebSocket and
in-memory transports, and the attachments that bind entities to Dart objects.
It does not depend on Flutter. `maratus_flame` binds entities to Flame
components, and `maratus_generator` writes the schema and binding code for you.

## Follow an action through the game

Take a player that a client controls, while the host runs the game rules:

1. The client sends a jump RPC to its player's entity.
2. Its session encodes the message and sends it through the transport.
3. The host checks that the client is allowed to control that player, then runs
   its jump handler.
4. The host's gameplay changes the player's energy or position.
5. The host sends the new values, and each other peer applies them to its own
   player object.

All peers agree on the entity's ID, but each holds its own Dart objects and may
draw them differently.

## Host, owner, and authority

Three roles answer different questions:

| Role | Question it answers |
| --- | --- |
| Host | Which peer admits players, creates and removes entities, and hands entities over? There is one per session. |
| Owner | Which peer controls this entity's input? |
| Authority | Which peer runs this entity's gameplay and writes its state? |

For a typical player, make the client the owner and keep the host as the
authority. The client can then send the player's input, but it cannot change
values such as its health or score; only the host can.
[Ownership and authority](/concepts/ownership/) covers other setups and how to
hand an entity over while the game runs.

## Choose what to send

| Information | Use | What a player who joins later receives |
| --- | --- | --- |
| Data needed to create an object, such as a player name | Spawn data | The entity with its spawn data. |
| A value that lasts, such as energy | Synchronized field | The current value. |
| A one-time event, such as an emote | RPC | Nothing: earlier RPCs are not replayed. |
| Input for responsive movement | Prediction input stream | The current state, not past inputs. |

A joining client receives the current entities and their state, then creates
its local objects. It becomes ready only once those objects are ready too. That
is why connecting, creating entities, and starting gameplay are separate steps.

## Where to go next

- [Sessions and lifecycle](/concepts/sessions/): run a session, react to
  events, and set timeouts.
- [Entities and state](/concepts/entities-and-state/): how entities relate to
  your game objects.
- [State synchronization](/guides/state-synchronization/): send values and
  smooth them.
- [Protocol compatibility](/concepts/protocol/): how peers agree on the
  protocol.
