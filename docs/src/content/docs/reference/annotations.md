---
title: Annotations
description: Reference for the annotations of maratus_annotations, their parameters, and their defaults.
---

`maratus_annotations` provides the annotations that
[`maratus_generator`](/integrations/code-generation/) turns into protocol
declarations and binding code. They work with plain Dart classes and with Flame
components; Flame components also get typed RPC senders.

To install both packages and set up generation, see
[code generation](/integrations/code-generation/#installation).

## Overview

| Annotation | Put it on | What it declares |
| ---------- | --------- | ---------------- |
| `@Networked` | A class | That the class has generated network code, and optionally its spawn type and sync timing. |
| `@RpcMethod` | A method | An RPC that runs this method. |
| `@SyncedField` | A field or getter | A synchronized field. |
| `@Prediction` | A static method | The step of a client-side prediction, and its input stream. |
| `@NetworkCodec` | A class | A generated codec for sending the class's values. |
| `@WireKey` | A field of a `@NetworkCodec` class | The stable name of the field on the network. |
| `@Range` | A parameter, field, or getter | The lowest and highest allowed number, inclusive. |
| `@MaxLength` | A parameter, field, or getter | The longest allowed string or list. |
| `@UseCodec` | A parameter, field, or getter | A constant codec to use instead of the generated one. |

## Parameters and defaults

### `@Networked`

| Parameter | Default | Meaning |
| --- | --- | --- |
| `spawnType` | None | The ID of the class's spawn type. Without it, the class is not spawned, for example a component of a static entity. |
| `syncInterval` | 50 milliseconds | The shortest time between two checks of the synchronized fields. |
| `interpolationDelay` | Twice `syncInterval` | How far smoothed values trail the newest received value. |

### `@RpcMethod`

| Parameter | Default | Meaning |
| --- | --- | --- |
| `id` | Required | The RPC's ID. |
| `caller` | `RpcCaller.anyPeer` | Who may send it. |
| `target` | `RpcTarget.host` | Who runs it. |
| `local` | `RpcLocal.exclude` | Whether the sender runs its own message. |
| `deliveryMode` | `DeliveryMode.reliable` | How it is delivered. |
| `channel` | `0` | Which channel it uses. |
| `version` | `1` | Raise it when the parameters' meaning or order changes but their codecs do not. |

Set `caller` explicitly when only the owner, the authority, or the host should
send an RPC. `@RpcMethod` has no rate-limit setting; use the schema-wide
[`ClientRateLimits.rpcs`](/guides/rate-limits/), or declare the RPC by hand.
[Typed RPCs](/guides/rpcs/) explains these options.

### `@SyncedField`

| Parameter | Default | Meaning |
| --- | --- | --- |
| `id` | Required | The field's ID. |
| `mode` | `SyncMode.onChange` | Send only changed values, or `SyncMode.always` to send at every check. |
| `writer` | `FieldWriter.authority` | Whether the entity's authority or its owner writes the field. |
| `deliveryMode` | `DeliveryMode.reliable` | How updates are delivered. Unreliable fields need `SyncMode.always`. |
| `channel` | `0` | Which channel updates use. |
| `interpolator` | None | Smooths received values, such as `Vector2Interpolator`. |
| `applyInterpolated` | `true` | Whether the setter receives smoothed values rather than each value as it arrives. |

### `@Prediction`

| Parameter | Default | Meaning |
| --- | --- | --- |
| `id` | Required | The ID of the generated input stream. |
| `of` | Required | The name of the `@SyncedField` member that the step advances. |
| `input` | Required | The name of the member that holds the owner's current input. |
| `tick` | Required | How much time one step covers. |
| `deliveryMode` | `DeliveryMode.reliable` | How the inputs are delivered. |
| `channel` | `0` | Which channel the inputs use. |
| `smoothing` | 100 milliseconds | How long a correction takes to blend out. |
| `idleInput` | None | The input that the host applies while the owner's inputs are late. |

See [client-side prediction](/guides/prediction/) for how these work.

## Codecs for values

The generator picks a codec for `bool`, `int`, `double`, `String`, enums,
lists, nullable types, and classes annotated with `@NetworkCodec`. Strings and
lists hold at most 256 items unless you set `@MaxLength`. For any other type,
add `@UseCodec` with a constant codec. A custom codec cannot be combined with
`@Range` or `@MaxLength` on the same value.

The [API reference](https://pub.dev/documentation/maratus_annotations/latest/)
documents every annotation in full.
