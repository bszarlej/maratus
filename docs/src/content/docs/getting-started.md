---
title: Getting started
description: Install maratus, choose the packages your game needs, and pick a place to start.
---

maratus adds multiplayer to Dart and Flame games. It is split into packages, so
your game depends only on what it uses.

## Choose your packages

| Package | Use it for |
| --- | --- |
| [`maratus`](https://pub.dev/packages/maratus) | The core: sessions, RPCs, replication, and the WebSocket and in-memory transports. Pure Dart, so it needs no Flutter. |
| [`maratus_flame`](https://pub.dev/packages/maratus_flame) | Connecting Flame components to a session. Includes everything in `maratus`. |
| [`maratus_enet`](https://pub.dev/packages/maratus_enet) | Native UDP connections with ENet. |
| [`maratus_webrtc`](https://pub.dev/packages/maratus_webrtc) | WebRTC connections, including from browsers. |
| [`maratus_annotations`](https://pub.dev/packages/maratus_annotations) | Annotations that describe your networked classes. |
| [`maratus_generator`](https://pub.dev/packages/maratus_generator) | A development dependency that turns those annotations into code. |

## Install

Every package requires Dart `>=3.11.0 <4.0.0`.

For a Dart game, a command-line tool, or a dedicated server:

```sh
dart pub add maratus
```

For a Flame game, which also requires Flutter `>=3.41.0` and Flame `^1.38.2`:

```sh
flutter pub add maratus_flame
```

Add the other packages when you need them. ENet, and WebRTC outside the browser,
also need native compilers; each [transport page](/transports/) lists what to
install.

## Choose where to start

- **New to maratus:** follow [your first session](/first-session/) to run a
  host and a client and send a message. Then
  [replicate a player](/tutorials/replicated-player/) to create game objects and
  keep their state in sync.
- **Making a Flame game:** [build a Flame game](/tutorials/flame-game/) step by
  step, or see how to
  [add multiplayer to an existing game](/integrations/flame/#add-multiplayer-to-a-game).
- **Learning the design first:** read [how maratus fits together](/concepts/overview/).
  It explains the protocol, sessions, and the roles of host, owner, and authority.
- **Writing less code by hand:** [code generation](/integrations/code-generation/)
  creates the protocol and binding code from annotations.

## Choose a transport

A transport carries messages between peers. As long as a transport supports the
delivery modes your protocol uses, you can switch to it without changing the
rest of your game.

- **WebSocket**, built into `maratus`: the simplest choice when clients can reach
  the host directly and reliable delivery is enough.
- **ENet:** native UDP connections, with unreliable delivery and multiple channels.
- **WebRTC:** lets browsers host games, and supports unreliable delivery.

The [transport comparison](/transports/) covers platforms, delivery, and setup.
For tests and local simulations, use the in-memory transport,
`InMemoryNetwork`, with a `ManualClock`, as the tutorials do.

## Versions and compatibility

This site is published with each release, so it describes the latest versions
on pub.dev. If you use an older version, the [API reference](/reference/api/)
links to the documentation of every published version.

Every peer in a game must use the same protocol. Read
[protocol compatibility](/concepts/protocol/) before you upgrade a game that
players are already using.
