<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus_generator" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus_generator.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus_generator

Writes the [maratus](https://pub.dev/packages/maratus) protocol declarations,
binding code, client-side predictions, and value codecs for classes annotated
with [`maratus_annotations`](https://pub.dev/packages/maratus_annotations), so
you don't have to write them by hand. It works with plain Dart classes and
Flame components; Flame components also get typed RPC senders. Generated and
handwritten declarations can be mixed in one schema.

## Installation

For a Flame game:

```sh
flutter pub add maratus_flame maratus_annotations dev:maratus_generator dev:build_runner
```

For a Dart program without Flame:

```sh
dart pub add maratus maratus_annotations dev:maratus_generator dev:build_runner
```

## Example: generate a codec

To send your own class over the network, annotate it. Create `move.dart`:

```dart
import 'package:maratus/maratus.dart';
import 'package:maratus_annotations/maratus_annotations.dart';

part 'move.g.dart';

@NetworkCodec('game.move@1')
final class Move {
  const Move(this.direction);

  @WireKey('direction')
  @Range(min: -1, max: 1)
  final int direction;
}
```

Run `dart run build_runner build`. It writes `MoveCodec` into `move.g.dart`.
Use the codec when you declare RPCs, fields, or input streams, and annotated
members of type `Move` use it automatically. The `@WireKey` names identify the
fields on the network, so keep them stable, and change the descriptor's version,
such as `@1`, whenever their meaning changes.

The [code generation guide](https://maratus-dart.dev/integrations/code-generation/)
also covers networked classes, typed RPC senders, and prediction. The
[Dart example](example/main.dart) is a complete program with a host and a client.

## Documentation

- [Tutorial: build a Flame game](https://maratus-dart.dev/tutorials/flame-game/)
- [Code generation guide, with rules and limits](https://maratus-dart.dev/integrations/code-generation/)
- [Annotation reference](https://maratus-dart.dev/reference/annotations/)
- [Flame integration](https://maratus-dart.dev/integrations/flame/)
- [API reference](https://pub.dev/documentation/maratus_generator/latest/)

## License

MIT. See [LICENSE](LICENSE).
