<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus_annotations" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus_annotations.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus_annotations

Annotations that describe the networked parts of your classes for
[maratus](https://pub.dev/packages/maratus): RPC handlers, synchronized fields,
spawn types, predictions, and value codecs.
[`maratus_generator`](https://pub.dev/packages/maratus_generator) turns them
into protocol declarations and binding code. Both work with plain Dart classes
and Flame components; Flame components also get typed RPC senders.

## Installation

For a Flame game:

```sh
flutter pub add maratus_flame maratus_annotations dev:maratus_generator dev:build_runner
```

For a Dart program without Flame:

```sh
dart pub add maratus maratus_annotations dev:maratus_generator dev:build_runner
```

The [code generation guide](https://maratus-dart.dev/integrations/code-generation/)
shows how to annotate a class, generate the code, and use it.

## Annotations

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

RPCs default to any sender, the host as the receiver, no local execution, and
reliable delivery on channel 0. Synchronized fields default to
`SyncMode.onChange`, written by the entity's authority, with reliable delivery
on channel 0. Set `caller` explicitly when only an entity's owner, its
authority, or the host should send an RPC.

The generator picks a codec for `bool`, `int`, `double`, `String`, enums,
lists, nullable types, and classes annotated with `@NetworkCodec`. Strings and
lists hold at most 256 items unless you set `@MaxLength`. For any other type,
add `@UseCodec` with a constant codec, which cannot be combined with `@Range`
or `@MaxLength`.

## Documentation

- [Annotation reference, with every parameter and default](https://maratus-dart.dev/reference/annotations/)
- [Code generation guide](https://maratus-dart.dev/integrations/code-generation/)
- [API reference](https://pub.dev/documentation/maratus_annotations/latest/)

## License

MIT. See [LICENSE](LICENSE).
