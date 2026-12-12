<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus_flame" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus_flame.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus_flame

Connects Flame components to a [`maratus`](https://pub.dev/packages/maratus)
multiplayer session. A scope runs the session every frame, a spawner creates a
component on every peer when an entity spawns, and each component binds its
synchronized values and RPC handlers. The package includes everything in
`maratus`, so a game needs only this import.

## Installation

Requires Dart `>=3.11.0 <4.0.0`, Flutter `>=3.41.0`, and Flame `^1.38.2`.

```sh
flutter pub add maratus_flame
```

## Example

A networked component binds its synchronized values when it attaches:

```dart
class Player extends PositionComponent with NetworkedComponent {
  Player(this.networkEntity, this.healthField, this.health);

  @override
  final NetworkEntity networkEntity;
  final SyncField<int> healthField;
  int health;

  @override
  void onNetworkAttach(EntityAttachment attachment) {
    attachment.synchronize([
      healthField.property(
        get: () => health,
        set: (value) => health = value,
      ),
    ]);
  }
}
```

Add a scope and a spawner to your game. The spawner creates a `Player` on every
peer whenever the host spawns one:

```dart
final spawner = MultiplayerSpawner()
  ..register(
    playerType,
    (context) => Player(context.entity, healthField, context.data),
  );
await game.add(MultiplayerScope(session: session, children: [spawner]));
if (isHost) session.spawn(playerType, 100);
```

Here `playerType` and `healthField` come from your game's protocol, and
`session` is hosting or joining over a transport.
[Add multiplayer to a game](https://maratus-dart.dev/integrations/flame/#add-multiplayer-to-a-game)
shows the complete setup, and the [example game](example/main.dart) adds input
RPCs and smoothed movement.

## Documentation

- [Tutorial: build a Flame game](https://maratus-dart.dev/tutorials/flame-game/)
- [Flame integration and component lifecycle](https://maratus-dart.dev/integrations/flame/)
- [Code generation](https://maratus-dart.dev/integrations/code-generation/)
- [Visibility](https://maratus-dart.dev/guides/visibility/)
- [Prediction](https://maratus-dart.dev/guides/prediction/)
- [API reference](https://pub.dev/documentation/maratus_flame/latest/)

## License

MIT. See [LICENSE](LICENSE).
