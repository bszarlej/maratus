---
title: Reconnecting and resume
description: Keep a player in the game through a brief connection loss.
---

Phones switch between Wi-Fi and mobile data, and connections drop for a moment.
By default, a client whose connection breaks leaves the game at once, and its
entities follow their `OwnerLeftPolicy`, so its player may disappear.

With *resume*, the host keeps a disconnected client's place for a while. If the
client reconnects in time, it continues as the same peer, with the same player
and entities. This builds on [sessions and timeouts](/concepts/sessions/).

## Turn on resume

Set `SessionTimeouts.resume` on the host to say how long it waits:

```dart
final host = MultiplayerSession(
  schema: schema,
  timeouts: const SessionTimeouts(resume: Duration(seconds: 15)),
)..host(peer);
```

When the connection of a ready client times out or fails, the host now
*suspends* the client instead of removing it, and every peer reports
`PeerSuspended`. While suspended:

- The client keeps its peer ID, the entities it owns or is the authority of, and
  its visibility settings. Nothing is despawned.
- The client is not ready. RPCs addressed to it are refused, and no state is
  saved up for it.

A client that closes its session on purpose, or that the host kicks, leaves at
once instead.

## Reconnect

When the host welcomes a client, it gives the client a `ResumeTicket`. After
the connection breaks, the client keeps the ticket in `session.resumeTicket`.
To resume, the client joins again with the ticket over a new transport:

```dart
for (var event = session.poll(); event != null; event = session.poll()) {
  if (event case SessionStateChanged(state: SessionState.disconnected)
      when session.resumeTicket != null) {
    // Show "Reconnecting…", then join again, for example after a short delay.
    session.join(
      connectToHost(),
      request: joinRequest,
      resume: session.resumeTicket,
    );
  }
}
```

Here `connectToHost()` stands for creating a new client transport, such as
`WebSocketClient.connect(...)`. `joinRequest` is the same
[join request](/guides/admission/) that the client sent the first time; leave
out `request:` if your game does not use one. If the attempt times out or
cannot connect, the client keeps the ticket and can try again until the host's
resume time runs out.

## What happens when the client resumes

If the host is still keeping the client's place, it lets the client back in
without asking `onJoinRequest`, even if `admitting` is `false`. The client
continues as the same peer, and every peer reports `PeerResumed` once the
client is ready again.

Like any joining client, the resumed client starts empty and receives the
current entities and their state from the host. So rebuild your game objects
as on a first join: attach static entities again, and let your spawn handlers
create the spawned ones. Do not keep using objects from before the disconnect.

## When the client is too late

If the client comes back after the resume time, or the host does not accept
its ticket, it joins as a new peer, through normal
[admission](/guides/admission/), using its `request:`. Its old place ends when
the resume time runs out: every peer reports `PeerLeft`, and its entities follow
their `OwnerLeftPolicy`. To give the new peer its old player back, see
[hand over the ownership](/concepts/ownership/#hand-over-the-ownership).

Each ticket works once; a resumed client receives a new one. If a client
reconnects before the host has noticed that its old connection broke, the new
connection simply takes over the client's place.

## Kicks

Kicking a client ends its place in the game and makes its ticket useless, but
it is not a ban. A kicked client whose connection was already broken, so that it
never heard of the kick, may still try its old ticket; the host then treats it
as a new client. To keep someone out, check them in your
[admission handler](/guides/admission/).
