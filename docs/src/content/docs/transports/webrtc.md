---
title: WebRTC
description: Connect browser and native peers over WebRTC, with signaling, STUN, and TURN.
---

The optional `maratus_webrtc` package carries sessions over WebRTC data
channels. Browsers, Dart programs, and native Flutter apps can all host and
join. Connections are encrypted, and support reliable and unreliable delivery
on independent channels. The package does not depend on Flutter.

WebRTC needs a little more setup than other transports: peers first find each
other through a [signaling server](#signaling), and peers on different networks
usually need [STUN and TURN servers](#stun-and-turn).

## Installation

```sh
dart pub add maratus maratus_webrtc
```

Requires Dart `>=3.11.0 <4.0.0`. In browsers, the package uses the browser's
built-in WebRTC. Outside the browser, it builds libdatachannel 0.24.6 and its
dependencies from bundled sources when you build your app, which needs C and C++
compilers. You don't need to install anything else or download anything at
runtime.

| Platform | What to install |
| ------ | ------------------ |
| Browser | Nothing |
| Windows | Visual Studio or Build Tools, with **Desktop development with C++** |
| macOS | Xcode command-line tools |
| Linux | Clang, and the C++ standard library headers |
| Android | Flutter with Dart 3.11 or newer, plus the Android SDK and NDK |
| iOS | Flutter with Dart 3.11 or newer, plus Xcode on macOS |

**Tested platforms:** the [CI](https://github.com/bszarlej/maratus/blob/master/.github/workflows/webrtc.yaml)
runs the transport's tests on Windows, macOS, and Linux, with Dart 3.11.0 and
the latest stable Dart, and in Chrome, compiled to JavaScript and to
WebAssembly. The browser tests include connections between Chrome and native
peers. For Android and iOS, it checks that release builds succeed and include
the native library, but does not run the tests on devices.

## Signaling

Before two peers can connect directly, they exchange a few setup messages
through a *signaling server*. The package includes one, which organizes games
into rooms. Run it in a Dart program or a native app; it cannot run in a
browser:

```dart
import 'package:maratus_webrtc/signaling_server.dart';

Future<void> main() async {
  await SignalingServer.bind(address: '0.0.0.0', port: 8080);
}
```

The server accepts connections at the path `/signaling`. When you deploy it,
make it available over a secure `wss:` address through a TLS reverse proxy.
Browser games served over HTTPS can only connect to such an address.

The signaling server only helps peers find each other; game traffic then goes
directly between the peers, or through a TURN server. Each client disconnects
from the signaling server once it is connected to the host, while the host
stays in its room so that more clients can join.

If you already run a lobby service, you can use it for signaling instead, by
implementing `HostSignaling` and `SignalingChannel`. They only need to pass
text messages, in order, between the host and each client.

## Connect a session

Import both packages:

```dart
import 'package:maratus/maratus.dart';
import 'package:maratus_webrtc/maratus_webrtc.dart';
```

Create a `MultiplayerSession` with your game's schema, as in
[your first session](/first-session/). Then start it as the host or as a client.

The host opens a room on the signaling server, and shares the room's name with
the players who should join, for example by showing it on screen:

```dart
final signaling = await WebSocketHostSignaling.connect(
  Uri.parse('wss://example.com/signaling'),
);
final peer = WebRtcHost(signaling: signaling);
session.host(peer);
print('Room: ${signaling.room}');
```

The server makes up a room name, unless you ask for one with `room:`.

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
[admission](/guides/admission/).

Connecting takes a moment, and happens while your game keeps running. Keep
calling `session.update()` every frame, and wait until the session is ready; see
[sessions and lifecycle](/concepts/sessions/). In Flame, `MultiplayerScope`
updates the session for you.

## STUN and TURN

Peers on the same network can usually connect without any extra servers. Across
the internet, routers often stand in the way:

- A **STUN** server helps each peer find out its public address.
- A **TURN** server relays the traffic when no direct path works.

Give the same servers to the host and every client:

```dart
const iceServers = [
  IceServer(['stun:stun.example.com:3478']),
  IceServer(
    ['turn:turn.example.com:3478'],
    username: 'user',
    credential: 'secret',
  ),
];
final peer = WebRtcHost(signaling: signaling, iceServers: iceServers);
```

Pass `iceServers` to `WebRtcClient.connect` as well, and replace the example
addresses and credentials with your own servers'. Outside the browser, peers
use STUN and TURN over UDP only: they skip `stuns:` and `turns:` URLs, and TURN
URLs with `transport=tcp`. In browsers, support depends on the browser.

## Delivery and limits

WebRTC supports all three delivery modes: `DeliveryMode.reliable`,
`unreliableOrdered`, and `unreliable`. You choose the mode and channel for each
RPC and field, as the [delivery guide](/guides/delivery/) describes.

| Setting | Default | Allowed values |
| ------- | ------- | ---------- |
| `channelCount` | `1` | 1 to 64 channels, numbered from 0. Must be the same on the host and every client. |
| `maxConnections` on the host | `64` | The most connections at once, including clients still connecting. A connection that just closed counts until the session's next `update()`. |
| `incomingLimits`, `outgoingLimits` | 1,024 messages and 4 MiB each | The most messages waiting in each direction, per connection. |
| Size of an unreliable message | At most 1,000 bytes | Reliable messages can be larger, within the limits above. |
| `connectTimeout` | 15 seconds | How long setting up a connection may take. |
| `closeTimeout` | 2 seconds | How long closing waits for sent reliable messages to go out. |

Messages keep their order only within the same channel and delivery mode.

## Queues and shutdown

If a connection's queue overflows, for example because the other side stopped
updating its session, the connection closes with `CloseReason.overflow`.
Incoming unreliable messages that do not fit are dropped instead. A sent
reliable message counts as waiting until the other side has taken it in and
confirmed it. Browsers also limit how much data can wait to be sent.

When your program shuts down, close the session and wait for the transport to
finish:

```dart
session.close();
await peer.done;
```

Closing discards events that were not processed yet, and waits up to
`closeTimeout` for sent reliable messages to go out. If the time runs out or the
connection breaks first, those messages may not arrive, and unsent unreliable
messages may be dropped.

## Deploy

- WebRTC encrypts all connections.
- If a peer's network changes, for example from Wi-Fi to mobile data, its
  connection breaks and must be replaced, by joining again or by
  [resuming](/guides/reconnecting/).
- maratus uses its own message format, so it cannot connect to other WebRTC
  applications.

Native apps may also need network permissions on their platform:

- [Flutter networking setup](https://docs.flutter.dev/cookbook/networking/fetch-data)
- [Android local-network access](https://developer.android.com/privacy-and-security/local-network-permission)
- [Apple local-network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- [macOS network entitlements](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)

## Licenses

`maratus_webrtc` is [MIT licensed](https://github.com/bszarlej/maratus/blob/master/packages/maratus_webrtc/LICENSE).
The bundled native sources keep their own licenses: libdatachannel and libjuice
under MPL-2.0, usrsctp under BSD-3-Clause, plog under MIT, and Mbed TLS under
Apache-2.0. See [native/UPSTREAM.md](https://github.com/bszarlej/maratus/blob/master/packages/maratus_webrtc/native/UPSTREAM.md)
for where each comes from.
