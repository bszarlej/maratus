---
title: Guides
description: Find the page that explains the multiplayer task you are working on.
sidebar:
  label: Guides by task
---

New to maratus? Start with [your first session](/first-session/),
[replicate a player](/tutorials/replicated-player/), and
[build a Flame game](/tutorials/flame-game/). Then use the tables below to find
the page for what your game needs next.

## Gameplay

| I want to… | Read |
| --- | --- |
| Create objects on every peer, such as players or projectiles | [Entities and state](/concepts/entities-and-state/) |
| Send a one-time event, such as an action request or a chat message | [Typed RPCs](/guides/rpcs/) |
| Keep values such as position or health in sync | [State synchronization](/guides/state-synchronization/) |
| Make other players' movement look smooth | [State synchronization](/guides/state-synchronization/#smooth-values-for-presentation) |
| Show each player only part of the world | [Visibility](/guides/visibility/) |
| Make the local player react to input without network delay | [Client-side prediction](/guides/prediction/) |
| Hand an object to another player, such as a ball or a vehicle | [Ownership and authority](/concepts/ownership/) |

## Networking

| I want to… | Read |
| --- | --- |
| Run the network loop and react to players joining and leaving | [Sessions and lifecycle](/concepts/sessions/) |
| Keep a player in the game through a brief connection loss | [Reconnecting and resume](/guides/reconnecting/) |
| Start an event at the same moment on every peer | [Host time](/guides/host-time/) |
| Protect the host from clients that send too many messages | [Rate limits](/guides/rate-limits/) |
| Send some messages unreliably, or on separate channels | [Delivery and channels](/guides/delivery/) |
| Decide who may join, and make the host reachable | [Admission and deployment](/guides/admission/) |
| Choose between WebSocket, ENet, and WebRTC | [Choosing a transport](/transports/) |

For Flame games, see the [Flame integration](/integrations/flame/). To write
less registration code by hand, see [code generation](/integrations/code-generation/).
The [examples](/examples/) show these features in runnable applications.
