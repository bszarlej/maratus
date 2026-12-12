---
title: ENet
description: Connect native peers over UDP, with unreliable delivery, channels, throttling, and bandwidth limits.
---

The optional `maratus_enet` package carries sessions over UDP using
[ENet](http://enet.bespin.org/). It supports reliable and unreliable delivery on
independent channels, which suits fast-paced games. It runs in Dart programs,
such as a dedicated server, and in native Flutter apps, without depending on
Flutter. Browsers are not supported; use [WebSocket](/transports/websocket/) or
[WebRTC](/transports/webrtc/) there.

## Installation

```sh
dart pub add maratus maratus_enet
```

Requires Dart `>=3.11.0 <4.0.0` and a C compiler. The package builds ENet 1.3.18
from its bundled sources when you build your app, so you don't need to install
ENet or download anything at runtime.

| Platform | What to install |
| ------ | ------------------ |
| Windows | Visual Studio or Build Tools, with **Desktop development with C++** |
| macOS | Xcode command-line tools |
| Linux | A C toolchain, such as `build-essential` on Ubuntu |
| Android | Flutter with Dart 3.11 or newer, plus the Android SDK and NDK |
| iOS | Flutter with Dart 3.11 or newer, plus Xcode on macOS |

**Tested platforms:** the [CI](https://github.com/bszarlej/maratus/blob/master/.github/workflows/enet.yaml)
runs the transport's tests on Windows, macOS, and Linux, with Dart 3.11.0 and
the latest stable Dart. For Android and iOS, it checks that release builds
succeed and include the native library, but does not run the tests on devices.

## Connect a session

Import both packages:

```dart
import 'package:maratus/maratus.dart';
import 'package:maratus_enet/maratus_enet.dart';
```

Create a `MultiplayerSession` with your game's schema, as in
[your first session](/first-session/). Then start it as the host or as a client.

On the host, inside an `async` function:

```dart
final peer = await EnetHost.bind(address: '0.0.0.0', port: 7777);
session.host(peer);
```

On a client:

```dart
final peer = EnetClient.connect('192.168.1.10', port: 7777);
session.join(peer);
```

Replace `192.168.1.10` with the host's IPv4 address.

- By default, the host listens on `127.0.0.1`, port 7777, which accepts only
  connections from the same device. `address: '0.0.0.0'` accepts connections
  from other devices on the network.
- Port 0 picks any free port; read the chosen one from the host's `peer.port`.

Connecting takes a moment, and happens while your game keeps running. A client
gives up after `connectTimeout`, 10 seconds by default. Keep calling
`session.update()` every frame, and wait until the session is ready; see
[sessions and lifecycle](/concepts/sessions/). In Flame, `MultiplayerScope`
updates the session for you.

## Delivery and limits

ENet supports all three delivery modes: `DeliveryMode.reliable`,
`unreliableOrdered`, and `unreliable`. You choose the mode and channel for each
RPC and field, as the [delivery guide](/guides/delivery/) describes.

| Setting | Default | Allowed values |
| ------- | ------- | ---------- |
| `channelCount` | `1` | 1 to 85 channels, numbered from 0. Must be the same on the host and every client. |
| `maxConnections` on the host | `64` | The most connections at once. A connection that just closed counts until the session's next `update()`. |
| `incomingLimits`, `outgoingLimits` | 1,024 messages and 4 MiB each | The most messages waiting in each direction, per connection. |
| Size of an unreliable message | At most 1,000 bytes | Reliable messages can be larger, within the limits above. |
| `closeTimeout` | 2 seconds | How long closing waits for sent messages to go out. |
| `throttle` | 5-second interval, acceleration and deceleration of 2 | See [throttling](#throttling). |
| `bandwidth` | Unlimited | See [bandwidth limits](#bandwidth-limits). |

Messages keep their order only within the same channel and delivery mode.

### Throttling

When round trips get slower, ENet assumes the network is congested, and starts
dropping some outgoing unreliable messages. The slower the round trips, the
more it drops. Reliable messages are never dropped.

You can tune this with `EnetThrottle`. The settings apply to the messages that
this side sends:

```dart
final peer = await EnetHost.bind(
  throttle: const EnetThrottle(
    interval: Duration(seconds: 1),
    acceleration: 4,
    deceleration: 8,
  ),
);
```

ENet compares each round trip with the fastest one from the previous
`interval`. A faster round trip raises the share of unreliable messages that it
sends by `acceleration`; a clearly slower one lowers it by `deceleration`. Both
are counted in 32nds (`EnetThrottle.scale`), from 0 to 32.
`EnetThrottle.disabled` sends every unreliable message, however slow the round
trips get.

You can change the settings at any time. They apply at once, to open and future
connections:

```dart
peer.throttle = EnetThrottle.disabled;
```

### Bandwidth limits

By default, ENet sends as fast as the network allows. To stay within a known
connection speed or hosting budget, set limits in bytes per second:

```dart
final peer = await EnetHost.bind(
  bandwidth: const EnetBandwidth(incoming: 256 * 1024, outgoing: 512 * 1024),
);
```

- `outgoing` caps how much this side uploads in total, across all its
  connections. Above the limit, ENet drops unreliable messages and slows down
  reliable ones, which still arrive.
- `incoming` is how much this side wants to receive. ENet tells the other side,
  which then sends no more than that. A host splits its `incoming` limit among
  its clients.

Each limit can be from 1 to 4,294,967,295 bytes per second. You can change them
at any time:

```dart
peer.bandwidth = EnetBandwidth.unlimited;
```

A new outgoing limit applies within about a second. The other side learns of a
new incoming limit after about a second plus one round trip.

## Queues and shutdown

If a connection's queue overflows, for example because the other side stopped
updating its session, the connection closes with `CloseReason.overflow`.
Incoming unreliable messages that do not fit are dropped instead. A sent
reliable message counts as waiting until the other side has taken it in and
confirmed it.

When your program shuts down, close the session and wait for the transport to
finish:

```dart
session.close();
await peer.done;
```

Closing discards events that were not processed yet, and waits up to
`closeTimeout` for sent messages to go out. If the time runs out or the
connection breaks first, those messages may not arrive.

## Deploy

- The host must be reachable over IPv4 UDP, so open its UDP port in the
  firewall.
- The transport does not encrypt traffic, verify who is connecting, cross
  routers (NAT traversal), relay traffic, or compress messages. Check joining
  players with [admission](/guides/admission/).
- maratus uses its own message format, so it cannot connect to Godot or other
  ENet applications.

Apps may also need network permissions on their platform:

- [Flutter networking setup](https://docs.flutter.dev/cookbook/networking/fetch-data)
- [Android local-network access](https://developer.android.com/privacy-and-security/local-network-permission)
- [Apple local-network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)
- [macOS network entitlements](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.network.client)

## Licenses

`maratus_enet` is [MIT licensed](https://github.com/bszarlej/maratus/blob/master/packages/maratus_enet/LICENSE).
The bundled ENet sources keep their
[upstream MIT license](https://github.com/bszarlej/maratus/blob/master/packages/maratus_enet/native/enet-1.3.18/LICENSE).
