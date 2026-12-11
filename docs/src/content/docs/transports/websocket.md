---
title: WebSocket
description: Connect native or browser clients to a Dart host over WebSocket.
---

The WebSocket transport is built into `maratus`, so it needs no extra package
and no native compiler. Native apps can host and join; browsers can join. It
always delivers messages reliably and in order.

## Connect a session

Create a `MultiplayerSession` with your game's schema, as in
[your first session](/first-session/). Then start it as the host or as a client.

On the host, which must be a native app or a Dart program, inside an `async`
function:

```dart
final peer = await WebSocketHost.bind(address: '0.0.0.0', port: 8080);
session.host(peer);
```

On a client, in a native app or a browser:

```dart
final peer = WebSocketClient.connect(
  Uri.parse('ws://192.168.1.10:8080/netcode'),
);
session.join(peer);
```

Replace `192.168.1.10` with the host's address on your network.

- By default, the host listens on `127.0.0.1`, port 8080, which accepts only
  connections from the same device. `address: '0.0.0.0'` accepts connections
  from other devices on the network.
- Port 0 picks any free port; read the chosen one from `peer.port`.
- Clients connect to the path `/netcode` by default. If you change it with
  `path:` on the host, change the client's URL to match.

Connecting takes a moment, and happens while your game keeps running. Keep
calling `session.update()` every frame, and wait until the session is ready; see
[sessions and lifecycle](/concepts/sessions/).

## Delivery and limits

WebSocket supports only reliable delivery on channel 0. If your schema declares
unreliable delivery or other channels, `session.host` and `session.join` throw
an `UnsupportedError`; use [ENet](/transports/enet/) or
[WebRTC](/transports/webrtc/) instead.

| Setting | Default | Meaning |
| --- | --- | --- |
| `maxConnections` on the host | `64` | The most connections at once. A connection that just closed counts until the session's next `update()`. |
| `incomingLimits`, `outgoingLimits` | 1,024 messages and 4 MiB each | The most messages waiting in each direction, per connection. |
| `connectTimeout` on the client | 10 seconds | How long opening the connection may take. |

A sent message counts as waiting until the other side's session takes it in.
If either limit is exceeded, for example because the other side stopped
updating, the connection closes with `CloseReason.overflow`.

The session's own [timeouts](/concepts/sessions/#timeouts) apply in addition
to `connectTimeout`.

## Deploy

- Allow the host's TCP port through its firewall.
- Browser games served over HTTPS can connect only to a secure `wss:` address.
  Put the host behind a TLS reverse proxy that forwards WebSocket connections
  to it, and use the proxy's `wss:` URL in clients.
- Check joining players with [admission](/guides/admission/).

When your program shuts down, close the session and wait for the transport to
finish:

```dart
session.close();
await peer.done;
```
