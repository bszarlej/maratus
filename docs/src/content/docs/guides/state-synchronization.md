---
title: State synchronization
description: Keep values such as position or health the same on every peer, and smooth how they change.
---

Use a synchronized field for a value that every peer needs to know at any time,
such as a position, a player's energy, whether a door is open, or a player's
current input. Unlike an RPC, a field always has a current value, so a client
that joins later receives it too.

This guide assumes you know [entities and attachments](/concepts/entities-and-state/).
For a working example, see [replicate a player](/tutorials/replicated-player/).

## Synchronize a value

First, declare the field in the schema:

```dart
final energy = builder.addField(
  const FieldId('arena.player.energy'),
  const IntCodec(min: 0, max: 100),
);
```

Then, on every peer, bind it to that peer's object for the entity:

```dart
attachment.synchronize([
  energy.property(
    get: () => player.energy,
    set: (value) => player.energy = value,
  ),
]);
```

By default, the entity's authority writes the field. With the host as the
authority:

1. The host's gameplay changes `player.energy`.
2. `captureState()` on the host reads it with `get` and sends it.
3. `update()` on each client applies it with `set`.

If a client changes its own `player.energy`, nothing is sent, and the next
value from the host replaces it.

Each entity can have only one synchronizer, so bind all of an entity's fields
in one `synchronize` call. If the entity uses [prediction](/guides/prediction/),
create the prediction first.

## Choose how often values are sent

The writer checks its values at most once per `interval`, 50 milliseconds by
default, however often you call `captureState()`. To send less often, pass a
longer interval:

```dart
attachment.synchronize(
  [energy.property(get: () => player.energy, set: (v) => player.energy = v)],
  interval: const Duration(milliseconds: 100),
);
```

Each property's `mode` decides whether a value is sent at each check:

| Mode | Sends the value | Good for |
| --- | --- | --- |
| `SyncMode.onChange` (default) | Only when it changed | Most values, such as energy or a score. |
| `SyncMode.always` | At every check, even if unchanged | Values sent with [unreliable delivery](/guides/delivery/), where a lost update must be repaired by the next one. |

Set it on the property, for example
`x.property(get: () => player.x, mode: SyncMode.always)`.

A value that never changes after the entity is created, such as a player's
name, belongs in the entity's spawn data instead of a field.

Synchronized state is not a history: if a connection falls behind, a newer
value can replace one that was not sent yet. When every single event matters,
such as each shot fired, use an [RPC](/guides/rpcs/). Clients that join later
always receive the current values, reliably.

## Let the owner write a field

Usually the host decides an entity's state, but the entity's owner is the best
source for its input, such as which direction the player steers. Declare such
a field with `writer: FieldWriter.owner`:

```dart
final direction = builder.addField(
  const FieldId('arena.player.direction'),
  const IntCodec(min: -1, max: 1),
  writer: FieldWriter.owner,
);
```

Bind it like any other field. The owner sends the value, and the host and the
other clients apply it. The host accepts the value only from the current owner,
and passes it on to the other clients. One synchronizer can mix owner-written
fields, such as the input, with authority-written fields, such as the position
that the host calculates from it.

An owner-written field carries only the latest input. To move the player on
the owner's screen without waiting for the host, use [prediction](/guides/prediction/).

## Smooth values for presentation

Values arrive only a few times a second, while the screen redraws much more
often, so other players' movement can look jerky. An *interpolator* fixes this
by blending between the values received:

```dart
final synchronizer = attachment.synchronize([
  xField.property(
    get: () => player.x,
    set: (value) => player.x = value,
    interpolator: const DoubleInterpolator(teleportDistance: 200),
  ),
]);
```

Here `xField` is a field of type `double`. On the peers that receive it, the
setter now gets smoothly changing values during `update()`. A change of 200 or
more, such as a respawn, shows at once instead of sliding across the screen.

To blend, the shown value runs slightly behind the newest one: by
`interpolationDelay`, which defaults to twice the interval. You can set it in
`attachment.synchronize`. Interpolation smooths other players' movement; to
make the local player's own movement respond at once, use
[prediction](/guides/prediction/).

If gameplay code needs the latest value rather than the smoothed one, such as
the host reading a player's owner-written input, set `applyInterpolated: false`
on the property. The setter then receives each value as it arrives. Read the
smoothed value where you draw the object, with
`synchronizer.interpolated(xField)?.value`.

For Flame positions, use `Vector2Interpolator`; see the
[Flame guide](/integrations/flame/#smooth-movement).

## Keep values valid and small

Codecs define which values are valid, and how many bytes they take. Limit
numbers, strings, and lists to what your game needs. When some precision loss is
acceptable, use `QuantizedDoubleCodec(min: -1000, max: 1000, step: 0.01)`,
which rounds values to the nearest step and encodes them in fewer bytes.
`DoubleCodec` keeps values exactly.

[Delivery and channels](/guides/delivery/) covers unreliable delivery and
message size limits. [Rate limits](/guides/rate-limits/) covers how much state
the host accepts from each client.

When a getter, setter, or codec fails, the session reports a
`PropertySyncFailed` event. If values stop arriving, check the session's events
and `session.diagnostics`.
