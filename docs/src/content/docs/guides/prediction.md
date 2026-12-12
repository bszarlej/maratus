---
title: Client-side prediction
description: Move the local player at once, and correct it when the host's state arrives.
---

When the host is a player's authority, the player's input has to travel to the
host, and the result has to travel back, before the player sees anything move.
With 100 milliseconds of latency each way, every key press feels a fifth of a
second late.

Prediction fixes this. The player's own peer, its owner, applies each input at
once, using the same rules as the host. It also sends the input to the host,
which stays in charge. When the host's result arrives, the owner corrects its
prediction if they differ.

Before you add prediction, set up [state synchronization](/guides/state-synchronization/)
with the host as the authority. Prediction is for the local player's own
movement; [interpolation](/guides/state-synchronization/#smooth-values-for-presentation)
is what smooths the other players.

## 1. Declare the state and the input

Declare the field that holds the predicted state, and an *input stream* for the
player's input:

```dart
final x = builder.addField(
  const FieldId('arena.player.x'),
  const DoubleCodec(min: 0, max: 2048),
);
final move = builder.addInput(
  const InputId('arena.player.move'),
  const IntCodec(min: -1, max: 1),
  tick: const Duration(milliseconds: 20),
);
```

Here the state is the player's horizontal position, and each input is a
direction: -1, 0, or 1. The input stream has a fixed *tick*: the owner records
one input every 20 milliseconds, and the host applies them at the same pace.

## 2. Create the prediction

On every peer, create the prediction before you synchronize the entity, then
bind its property:

```dart
double step(double x, int move) => (x + move * 4).clamp(0, 2048).toDouble();

final prediction = attachment.predict(
  state: x,
  input: move,
  initial: spawnX,
  step: step,
  interpolator: const DoubleInterpolator(teleportDistance: 200),
);
attachment.synchronize([prediction.property()]);
```

The `step` function is the movement rule. It takes the current state and one
input, and returns the state one tick later: here, 4 units in the input's
direction. `initial` is where the player starts, such as its spawn position.

## 3. Run it every frame

Every frame, on every peer, call `prediction.update` after `session.update()`:

```dart
final shown = prediction.update(readMove(), elapsed);
```

`readMove()` stands for reading the player's controls: -1, 0, or 1. Pass the
input even when it is 0. `elapsed` is the time since the last frame, as a
`Duration`. Draw the player at the returned position, `shown`.

On the owner, `update` applies the input. On every other peer, it ignores the
input and returns the position to show, which follows the host's state.

## How the owner and the host stay in step

1. **The owner predicts.** For every tick that passes, the owner numbers the
   input, applies `step`, and keeps the input until the host confirms it.
   `captureState()` sends the inputs to the host.
2. **The host applies the inputs.** During `update()`, it applies each input
   once and in order, using the same `step`. When it sends the new state, it
   includes the number of the last input it applied.
3. **The owner reconciles.** When the host's state arrives, the owner starts
   again from that state and reapplies the inputs that the host had not applied
   yet. If the result differs from what it showed, the difference blends out
   over `smoothing`, 100 milliseconds by default, instead of jumping.
4. **Everyone else follows the host.** Other peers show the host's state,
   smoothed by the interpolator.

For this to work, `step` must give the same result on the host and on the
owner for the same state and input. States and inputs pass through their
codecs before each step, so both sides always start from the same values. With
unreliable delivery, each input message repeats the inputs that the host has
not confirmed yet, so a lost message is repaired by the next one.

The owner ticks at the pace of the [host's clock](/guides/host-time/), not its
own, so a device whose clock runs slightly fast or slow still sends inputs as
fast as the host applies them.

## Move the player outside the step

To change the state in another way, such as to respawn the player, set it on
the entity's authority:

```dart
prediction.state = spawnX; // On the host.
```

The new state reaches the other peers as usual. The owner jumps to it, then
reapplies its newer inputs. Because the jump is larger than the interpolator's
`teleportDistance`, it shows at once instead of sliding.

The [prediction example](https://github.com/bszarlej/maratus/tree/master/examples/prediction)
runs a host and a client side by side over a simulated network with latency.
With [code generation](/integrations/code-generation/#predict-the-owners-state),
you can declare the same prediction with annotations, and the generated code
runs it every frame.

## When inputs arrive late

By default, the host waits for late inputs. The entity stands still on the host
until the inputs arrive, and then the host applies up to a quarter of a second
of them at once.

To keep the entity moving while the owner's connection stalls, for example so
that gravity still pulls it down, pass the input that means "no control":

```dart
final prediction = attachment.predict(
  // ...
  idleInput: 0, // As if the player let go of the controls.
);
```

When the owner's inputs are more than a quarter of a second late, the host then
applies `idleInput` for each tick instead. If the late inputs arrive together
afterwards, as they can over an unreliable channel, the host applies the newest
quarter of a second of them and skips the older ones, which the idle ticks
replaced. Either way, the owner's prediction corrects itself to the host's
state.

## Limitations

- **The step sees only the state and one input.** Anything else it uses, such
  as the level layout, must be the same on the host and the owner. The owner
  does not predict how other entities affect the player, such as collisions
  with moving objects; the host's state corrects those when it arrives.
- **Bursts of late inputs cause delay.** If more than a quarter of a second of
  inputs arrives at once after a delay, the extra inputs wait on the host, and
  the other peers see the entity lag behind for as long as the owner keeps
  sending. Beyond half a second, the host drops the oldest inputs, and the
  owner's prediction corrects itself. An `idleInput` avoids this when late
  inputs arrive together.
- **Prediction works while the host is the authority.** If the owner itself
  becomes the authority, it keeps its predicted state and applies its inputs
  directly. While another client is the authority, the owner stops predicting
  and follows that client's state. When the host gives the entity to a new
  owner, the new owner starts a new input stream from the latest state.
- **Only the player's own entities are predicted.** Other entities are not
  rewound or replayed.
