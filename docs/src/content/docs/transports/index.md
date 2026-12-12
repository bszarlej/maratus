---
title: Choosing a transport
description: Compare WebSocket, ENet, WebRTC, and in-memory connections, and pick the right one for your game.
---

A transport carries messages between peers. You pass one to `session.host` or
`session.join`. Your protocol and game code stay the same whichever transport
you use, as long as it supports the delivery modes and channels that your
protocol declares.

## Which one should I use?

- **Start with WebSocket.** It is built into `maratus`, needs no native
  compiler, and works for native apps and browser clients. Its delivery is
  always reliable.
- **Choose ENet** for native games that need unreliable delivery or several
  channels, such as fast-paced action games on desktop and mobile.
- **Choose WebRTC** when a browser must host a game, when browsers need
  unreliable delivery, or when players connect across home networks without a
  public server.
- **Use the in-memory network** for tests and local simulations.

## Comparison

| Transport | Who can host and join | Delivery | What you need |
| --- | --- | --- | --- |
| [WebSocket](/transports/websocket/) | Native apps host and join; browsers join | Reliable and ordered, on one channel | A host that clients can reach over TCP; `wss:` for browser games served over HTTPS |
| [ENet](/transports/enet/) | Desktop and mobile apps host and join | Reliable and unreliable, on independent channels | A host that clients can reach over IPv4 UDP; native compilers to build |
| [WebRTC](/transports/webrtc/) | Desktop, mobile, and browser apps host and join | Reliable and unreliable, on independent channels | A signaling server, and usually STUN or TURN servers across networks; native compilers to build outside the browser |
| In-memory | Peers in one Dart program | Any, as configured | Nothing: no sockets or servers |

## WebSocket

Included in `maratus`, with no native build step. Use it when reliable delivery
is enough and clients can reach the host directly. Browsers can join, but
cannot host. See [WebSocket setup](/transports/websocket/).

## ENet

`maratus_enet` provides native UDP connections with unreliable delivery and
independent channels. You can also tune its throttling and limit its bandwidth.
It does not encrypt traffic or work around routers (NAT traversal), so the host
must be reachable. See [ENet setup](/transports/enet/).

## WebRTC

`maratus_webrtc` lets browsers host and join, with encrypted connections and
unreliable delivery. Peers first find each other through a signaling server,
which the package includes, and may need a TURN server to relay traffic. You
run these servers yourself; maratus does not provide hosted ones. See
[WebRTC setup](/transports/webrtc/).

## In-memory network

`InMemoryNetwork` connects sessions inside one Dart program, without sockets.
With a `ManualClock`, you control how time passes and can simulate latency. Its
delivery settings, and `dropNextUnreliable` and `delayNextUnreliable`, let tests
lose or delay messages on purpose. The [tutorials](/first-session/) and the
[Dart examples](/examples/#dart-examples) use it.

## The same rules for every transport

- Call `session.update()` and `session.captureState()` every frame, as described
  in [sessions and lifecycle](/concepts/sessions/#run-the-session-every-frame).
- An open connection is not a ready game session; wait for the session to be
  ready before you send gameplay RPCs.
- Both ends of a connection must provide every channel that the protocol uses;
  see [delivery and channels](/guides/delivery/).
