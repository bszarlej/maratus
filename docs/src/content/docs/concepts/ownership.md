---
title: Ownership and authority
description: Decide which peer controls each entity, and hand entities over while the game runs.
---

Every entity has two roles, which can belong to different peers:

- The **owner** controls the entity's input. Only the owner may send RPCs
  declared with `caller: RpcCaller.owner`, and write fields declared with
  `writer: FieldWriter.owner`.
- The **authority** runs the entity's gameplay and writes its other
  synchronized fields, such as position, health, or score.

The host decides who has each role, and can change them while the game runs.

## The usual setup: the client owns, the host decides

For a player, make the client the owner and leave the authority with the host,
which is the default:

```dart
// On the host, when `joiningPeer` joins:
final player = session.spawn(
  playerType,
  'Alex',
  owner: joiningPeer,
  onOwnerLeft: OwnerLeftPolicy.despawn,
);
```

The client can now send its player's input, and the host decides the results,
such as the player's energy, position, or score. Owning the player does not let
the client change those values, which makes cheating harder.

| What a peer can do | Owner | Authority | Host |
| --- | --- | --- | --- |
| Send an RPC limited to a role | With `RpcCaller.owner` | With `RpcCaller.authority` | With `RpcCaller.host` |
| Write a synchronized field | With `FieldWriter.owner` | With `FieldWriter.authority`, the default | Only if it is the field's writer |
| Spawn and despawn entities, and change their roles | Only if it is also the host | Only if it is also the host | Yes |

Roles apply to each entity separately. A peer can own its player, be the
authority of another object, and only receive state for everything else.

To make a client the authority from the start, pass `authority:` to `spawn`.
The authority must be the host or the entity's owner.

## Hand over the authority

The host can let a ready client run an entity's gameplay, and take it back
later:

```dart
session.transferAuthority(vehicle, driver); // The driver runs the vehicle.
session.transferAuthority(vehicle, PeerId.host); // The host takes it back.
```

Every peer reports each transfer as an `AuthorityChanged` event. After the
transfer, the host ignores state from the previous authority. Fields written by
the owner keep their writer. If a client that is the authority leaves, and the
entity stays in the game, the host takes the authority back.

Give a client the authority only over things the game may let that client
decide. maratus checks *who* sends a value, but it cannot check whether the
client calculated it fairly.

## Hand over the ownership

The host can also give an entity to another player while the game runs, for
example when a player gets into a vehicle, passes a ball, or comes back after
leaving:

```dart
// A player who left and joined again is a new peer. Give them back the
// avatar that was kept with OwnerLeftPolicy.keep.
session.transferOwnership(avatar, returningPeer);

// Hand over a vehicle whose owner is also its authority, in one step.
session.transferOwnership(vehicle, driver, withAuthority: true);
```

A player who [resumes](/guides/reconnecting/) after a short disconnect keeps
their peer and their entities, so they need no transfer.

What a transfer guarantees:

- **The entity stays the same.** It keeps its ID, children, and state. Every
  peer reports the change as an `OwnerChanged` event, after an
  `AuthorityChanged` event if the authority moved too. Clients that join later
  receive the current owner.
- **There is always exactly one owner.** As soon as the previous owner learns
  of the transfer, it stops sending input. The host ignores input that it sent
  before then, and afterwards treats it like any other peer that is not the
  owner.
- **Owner-written values carry over.** The new owner starts from the latest
  owner-written values it received, and the previous owner returns to the
  values the host accepted from it.
- **[Prediction](/guides/prediction/) starts over.** The previous owner drops
  its unsent inputs, the host drops inputs it has not applied, and the new
  owner predicts from the latest authoritative state.
- **The new owner can see the entity.** A client that becomes the owner always
  sees the entity. The previous owner sees it only if
  [visibility](/guides/visibility/) allows.
- **`OwnerLeftPolicy` follows the owner.** It applies to whoever owns the
  entity when they leave, even a new owner that leaves before the transfer
  reaches it.
- **Children keep their own owners.** Transfer each child that should move
  too. To leave an entity without a client owner, transfer it to `PeerId.host`.

Without `withAuthority: true`, a transfer moves only the ownership, and the
authority stays where it is. An owner predicts and sends input only while the
host or the owner itself is the authority. So if an entity's owner is also its
authority, move both together.
