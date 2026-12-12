<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus_webrtc" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus_webrtc.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus_webrtc

An optional transport that carries [maratus](https://pub.dev/packages/maratus)
sessions over WebRTC data channels. Browsers, Dart programs, and native Flutter
apps can all host and join. Connections are encrypted, and support reliable and
unreliable delivery on independent channels. The package does not depend on
Flutter.

## Installation

```sh
dart pub add maratus maratus_webrtc
```

Requires Dart `>=3.11.0 <4.0.0`. In browsers, the package uses the browser's
built-in WebRTC. Outside the browser, it builds libdatachannel 0.24.6 and its
dependencies from bundled sources when you build your app, which needs C and C++
compilers. You don't need to install anything else or download anything at
runtime. The [transport guide](https://maratus-dart.dev/transports/webrtc/#installation)
lists what to install on each platform.

## Connect a session

Peers first find each other through a
[signaling server](https://maratus-dart.dev/transports/webrtc/#signaling), which
this package includes. Peers on different networks usually also need
[STUN and TURN servers](https://maratus-dart.dev/transports/webrtc/#stun-and-turn).

Import both packages:

```dart
import 'package:maratus/maratus.dart';
import 'package:maratus_webrtc/maratus_webrtc.dart';
```

Create a `MultiplayerSession` with your game's schema, as in
[your first session](https://maratus-dart.dev/first-session/). Then start it as
the host or as a client.

The host opens a room on the signaling server, and shares the room's name with
the players who should join:

```dart
final signaling = await WebSocketHostSignaling.connect(
  Uri.parse('wss://example.com/signaling'),
);
final peer = WebRtcHost(signaling: signaling);
session.host(peer);
print('Room: ${signaling.room}');
```

Each client joins the room by its name, here `roomName`:

```dart
final peer = WebRtcClient.connect(
  WebSocketSignalingChannel.join(
    Uri.parse('wss://example.com/signaling'),
    room: roomName,
  ),
);
session.join(peer);
```

Replace the example URL with your signaling server's. Anyone who knows the room
name can ask to join, so check joining players with
[admission](https://maratus-dart.dev/guides/admission/).

Keep calling `session.update()` every frame while the client connects, and wait
until the session is ready; see
[sessions and lifecycle](https://maratus-dart.dev/concepts/sessions/). In Flame,
`MultiplayerScope` updates the session for you.

## Documentation

- [WebRTC setup, signaling, STUN and TURN, and limits](https://maratus-dart.dev/transports/webrtc/)
- [Choosing a transport](https://maratus-dart.dev/transports/)
- [Sessions and lifecycle](https://maratus-dart.dev/concepts/sessions/)
- [API reference](https://pub.dev/documentation/maratus_webrtc/latest/)

## License

[MIT](LICENSE). Bundled native sources retain their upstream licenses:
libdatachannel and libjuice under MPL-2.0, usrsctp under BSD-3-Clause, plog under
MIT, and Mbed TLS under Apache-2.0. See [native/UPSTREAM.md](native/UPSTREAM.md)
for source provenance and license files.
