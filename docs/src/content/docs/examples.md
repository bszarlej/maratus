---
title: Examples
description: Run Dart and Flame examples for replication, RPCs, prediction, and visibility.
---

The examples live in the [maratus repository](https://github.com/bszarlej/maratus).
Clone it and fetch the dependencies from the repository root:

```sh
git clone https://github.com/bszarlej/maratus.git
cd maratus
flutter pub get
```

The repository contains Flame packages and apps, so this step needs Flutter,
even if you only want to run the Dart examples.

## Dart examples

These run in the terminal. Each one hosts and joins in a single process over an
in-memory network, so no server is needed.

```sh
cd packages/maratus
dart run example/main.dart
```

The [Dart example](https://github.com/bszarlej/maratus/blob/master/packages/maratus/example/main.dart)
spawns an avatar for a client. The client steers it with an RPC that only the
owner may send, and the host sends the avatar's position back.

The [code generation example](https://github.com/bszarlej/maratus/blob/master/packages/maratus_generator/example/main.dart)
builds the same game with annotations. Run `dart run example/main.dart` from
`packages/maratus_generator`.

## Flame demos

Each demo shows its host and clients side by side in one window, connected by a
simulated network, so you need only one device. The demos are set up for the
web and Windows. From a demo's directory, run it in Chrome or on Windows:

```sh
cd examples/interpolation
flutter run -d chrome
```

To run a demo on another platform, add that platform first, for example with
`flutter create --platforms=macos .`.

| Demo | What it shows |
| --- | --- |
| [Interpolation](https://github.com/bszarlej/maratus/tree/master/examples/interpolation) | Raw and smoothed positions side by side, with sliders for latency, send rate, and smoothing delay. |
| [Ownership](https://github.com/bszarlej/maratus/tree/master/examples/ownership) | A ball that the host hands from player to player while the game runs. |
| [Prediction](https://github.com/bszarlej/maratus/tree/master/examples/prediction) | A client's square that moves at once despite latency, then matches the host's state. |
| [RPC](https://github.com/bszarlej/maratus/tree/master/examples/rpc) | Who may send each RPC and which peers run it, with a host and two clients. |
| [Spawning](https://github.com/bszarlej/maratus/tree/master/examples/spawning) | Entities created on every peer, with clients that join late, leave, and join again. |
| [Visibility](https://github.com/bszarlej/maratus/tree/master/examples/visibility) | A client that receives only the entities near its player. |

The [Flame package example](https://github.com/bszarlej/maratus/blob/master/packages/maratus_flame/example/main.dart)
is a short, single-file game with a host and a client, input RPCs, and smoothed
movement.
