<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus_enet" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus_enet.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus_enet

An optional transport that carries [maratus](https://pub.dev/packages/maratus)
sessions over UDP using ENet. It supports reliable and unreliable delivery on
independent channels, which suits fast-paced games. It runs in Dart programs,
such as a dedicated server, and in native Flutter apps, without depending on
Flutter. Browsers are not supported.

## Installation

```sh
dart pub add maratus maratus_enet
```

Requires Dart `>=3.11.0 <4.0.0` and a C compiler. The package builds ENet 1.3.18
from its bundled sources when you build your app, so you don't need to install
ENet or download anything at runtime. The
[transport guide](https://maratus-dart.dev/transports/enet/#installation) lists
what to install on each platform.

## Connect a session

Import both packages:

```dart
import 'package:maratus/maratus.dart';
import 'package:maratus_enet/maratus_enet.dart';
```

Create a `MultiplayerSession` with your game's schema, as in
[your first session](https://maratus-dart.dev/first-session/). Then start it as
the host or as a client.

On the host, inside an `async` function:

```dart
final peer = await EnetHost.bind(address: '0.0.0.0', port: 7777);
session.host(peer);
```

On a client, with the host's IPv4 address:

```dart
final peer = EnetClient.connect('192.168.1.10', port: 7777);
session.join(peer);
```

By default, the host listens on `127.0.0.1`, which accepts only connections
from the same device; `address: '0.0.0.0'` accepts connections from other
devices on the network. Keep calling `session.update()` every frame while the
client connects, and wait until the session is ready; see
[sessions and lifecycle](https://maratus-dart.dev/concepts/sessions/). In Flame,
`MultiplayerScope` updates the session for you.

## Documentation

- [ENet setup, limits, throttling, and deployment](https://maratus-dart.dev/transports/enet/)
- [Choosing a transport](https://maratus-dart.dev/transports/)
- [Sessions and lifecycle](https://maratus-dart.dev/concepts/sessions/)
- [API reference](https://pub.dev/documentation/maratus_enet/latest/)

## License

[MIT](LICENSE). The bundled ENet sources retain their
[upstream MIT license](native/enet-1.3.18/LICENSE).
