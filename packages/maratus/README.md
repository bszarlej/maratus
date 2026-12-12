<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg">
    <img src="https://raw.githubusercontent.com/bszarlej/maratus/master/assets/maratus-lockup-on-light.svg" alt="Maratus logo" width="300">
  </picture>
</p>

<p align="center">
  <a title="Pub" href="https://pub.dev/packages/maratus" ><img alt="pub version" src="https://img.shields.io/pub/v/maratus.svg"></a>
  <a title="Documentation" href="https://maratus-dart.dev"><img alt="documentation" src="https://img.shields.io/badge/docs-maratus--dart.dev-blue.svg"/></a>
</p>

# maratus

Multiplayer for Dart games: sessions, typed RPCs, entities that exist on every
peer, and synchronized state. The core has no Flutter dependency, so it runs in
native apps, browsers, and dedicated servers. Flame games can use
[`maratus_flame`](https://pub.dev/packages/maratus_flame), which includes this
package.

## Installation

Requires Dart `>=3.11.0 <4.0.0`.

```sh
dart pub add maratus
```

## Example

Every peer declares the same protocol. This one has a chat room, and a chat
message that every peer receives:

```dart
final builder = ProtocolSchemaBuilder();
final chatRoom = builder.addStaticEntity(const StaticEntityId('chat.room'));
final chatMessage = builder.addRpc(
  const RpcId('chat.message'),
  const StringCodec(maxLength: 240),
  target: RpcTarget.all,
  local: RpcLocal.include,
);
final session = MultiplayerSession(schema: builder.build());
```

The host starts the session, and clients join it, here over WebSocket:

```dart
// On the host:
session.host(await WebSocketHost.bind(port: 8080));

// On a client:
session.join(WebSocketClient.connect(Uri.parse('ws://127.0.0.1:8080/netcode')));
```

Each peer prints the messages that its chat room receives:

```dart
session
    .attachEntity(
      session.staticEntity(chatRoom),
      isReady: () => true,
      isValid: () => true,
    )
    .bindRpc(chatMessage, (context, text) => print(text));
```

Call `session.update()` and `session.captureState()` once per frame. Once the
session is hosting or ready, send a message:

```dart
session.callRpc(session.staticEntity(chatRoom), chatMessage, 'Hello');
```

[Your first session](https://maratus-dart.dev/first-session/) builds a complete
program like this step by step, and runs it without a server. The
[Dart example](example/main.dart) adds spawning, input RPCs, and synchronized
state.

## Documentation

- [Getting started](https://maratus-dart.dev/getting-started/)
- [Sessions and lifecycle](https://maratus-dart.dev/concepts/sessions/)
- [Entities and state](https://maratus-dart.dev/concepts/entities-and-state/)
- [State synchronization and interpolation](https://maratus-dart.dev/guides/state-synchronization/)
- [Guides: RPCs, ownership, prediction, visibility, and resume](https://maratus-dart.dev/guides/)
- [Transports and delivery](https://maratus-dart.dev/transports/)
- [API reference](https://pub.dev/documentation/maratus/latest/)

## License

[MIT](LICENSE).
