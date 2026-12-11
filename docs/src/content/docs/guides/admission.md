---
title: Admission and deployment
description: Decide which players may join, and make the host reachable over the network.
---

Any client that can reach your host can ask to join. *Admission* is the host's
decision whether to let it in. Set it up on the host before players connect.

## Decide who may join

By default, the host admits every client whose [protocol](/concepts/protocol/)
matches. To decide yourself, set `session.onJoinRequest` on the host. The
handler can look at data that the client sends with its request, such as a
player name or a login token.

To send data with the request, declare its codec in the schema, on every peer:

```dart
builder.setJoinRequest(const StringCodec(maxLength: 32));
```

On the host, check the request and admit or reject the client:

```dart
host.onJoinRequest = (request) {
  final name = request.data! as String;
  if (name.trim().isEmpty) return Admission.reject('Choose a player name.');
  return const Admission.admit();
};
```

On the client, pass the data when joining:

```dart
client.join(clientTransport, request: 'Alex');
```

Here `host` and `client` are sessions built from that schema, and
`clientTransport` is a client [transport](/transports/) that connects to the
host. Until the host admits a client, the client receives nothing from the
game.

A display name proves nothing about who the player is. For accounts, send a
token or other credentials from your login system, and check them in the
handler.

## Decide asynchronously

The handler can return a `Future<Admission>`, for example while it asks your
backend to check a token. The decision takes effect at the next `update()`, so
keep running the session while you wait. The client's
[handshake timeout](/concepts/sessions/#timeouts), 10 seconds by default,
includes this wait.

## What a rejected client sees

A rejected client disconnects with `DisconnectReason.rejected`, and
`session.rejectionReason` holds the reason you gave, if any. If the handler
throws an error, the host rejects the client and reports `AdmissionFailed`.

## Stop admitting players

Set `session.admitting = false`, for example once a match has started. The host
then turns new clients away with `DisconnectReason.notAdmitting`, without
calling your handler. Requests that are already being decided are not
cancelled; if that matters, check `admitting` again in your handler after it
waits.

Clients that [resume](/guides/reconnecting/) after a short disconnect skip
admission, even while `admitting` is `false`: they already had a place in the
game.

## Make the host reachable

For clients on other devices to connect, the host must be reachable:

- The WebSocket and ENet hosts listen on `127.0.0.1` by default, which accepts
  only connections from the same device. Pass `address: '0.0.0.0'` to accept
  connections from the local network.
- Allow the host's port through its firewall, and give clients the host's
  address on the network.
- Browser games served over HTTPS can only connect to a secure `wss:`
  WebSocket address. Put the host behind a TLS reverse proxy that provides one.

Desktop and mobile apps can host and join with all three transports. Browsers
can join over WebSocket, and host or join over WebRTC. WebRTC can also connect
players on different home networks, using signaling and STUN or TURN servers;
see the [WebRTC page](/transports/webrtc/).
