---
title: Host time
description: Start events at the same moment on every peer, using the host's clock.
---

Each device has its own clock, and no two clocks agree exactly. To start
something at the same moment everywhere, such as a countdown or the start of a
round, use *host time*: the time on the host's clock, which every peer can
read. This guide assumes a [running session](/concepts/sessions/).

Host time is a `Duration` measured by the host's clock since it started, not a
date or time of day. It is separate from your frame time, and from how often
synchronized fields are sent.

## Start an event at the same moment

On the host, pick the moment, for example three seconds from now:

```dart
final startsAt = session.hostTime! + const Duration(seconds: 3);
```

Then send `startsAt` to the clients. A good way is a synchronized field, for
example `startsAt.inMilliseconds` in an integer field of a static `match`
entity, because clients that join later receive it too. An RPC also works, but
is not replayed to clients that join later.

Every peer, including the host, then checks the time during gameplay, and
starts the round once:

```dart
final now = session.hostTime;
if (!roundStarted && now != null && now >= startsAt) {
  roundStarted = true;
  startRound();
}
```

`roundStarted` is a flag that you keep between frames, initially `false`, so
that the round starts only once.

## How accurate it is

On the host, `session.hostTime` is simply its own clock's time. A client
estimates it:

- It starts from the time that the host reports when it admits the client.
- It then refines the estimate from the host's answers to its regular pings,
  every `pingInterval`, one second by default. It trusts the answers that came
  back fastest, because they pin down the host's time most precisely.
- It also measures how fast the host's clock runs compared with its own, so the
  estimate stays right even if the client's clock runs slightly fast or slow.

`session.hostTimeError` tells you how far off the estimate may be. It is about
half the round trip of the best recent ping, and grows slowly, by a millisecond
per second, until the next good answer. It assumes that the measured clock speed
is off by at most a millisecond per second. Until two answers have measured the
speed, the client assumes that both clocks run at the same speed.

Two peers that wait for the same host time act within the sum of their
`hostTimeError`s of each other.

## Corrections never jump

When a better estimate comes in, the host time does not jump. Instead, it runs
up to one and a half times as fast, or down to half as fast, until it catches
up, over at least a second. It never runs backwards, so a deadline that has
passed stays passed.

`session.hostTime` is `null` while the session is disconnected, and on a client
until the host has admitted it. `session.diagnostics` also reports the
estimate, its error, and `hostClockRate`: how fast the host's clock runs
compared with this peer's.
