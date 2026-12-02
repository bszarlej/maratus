part of 'multiplayer_session.dart';

/// Lets a client that lost its connection to the host rejoin as the same
/// peer, with [MultiplayerSession.join].
///
/// The host gives a client a ticket when it welcomes it, if the host
/// resumes clients; see [SessionTimeouts.resume]. Each ticket is good for
/// one resume: the resumed client receives a new one.
final class ResumeTicket {
  const ResumeTicket._(this.peer, this.epoch, this._token);

  /// The peer that the client was, and resumes as.
  final PeerId peer;

  /// The [MultiplayerSession.epoch] of the host's session that the client
  /// was part of.
  final int epoch;

  /// The secret that proves the client's identity to the host.
  final String _token;

  @override
  String toString() => 'ResumeTicket(${peer.value}, $epoch)';
}

/// A client that the host keeps after losing its connection, until it
/// resumes or [deadline] passes.
final class _Suspension {
  _Suspension({
    required this.tokens,
    required this.deadline,
    required this.reason,
  });

  /// The resume tokens that the client may present.
  ///
  /// A client that loses its connection again while it resumes may not
  /// have received its new token, so the one it resumed with stays valid
  /// until it is ready.
  final Set<String> tokens;
  final Duration deadline;

  /// Why the host lost the client's connection.
  final DisconnectReason reason;

  /// Whether [token] is one of [tokens].
  bool accepts(String token) => _acceptsToken(tokens, token);
}

/// Whether [token] is one of [tokens], compared in a time that does not
/// depend on where they differ.
bool _acceptsToken(Iterable<String> tokens, String token) {
  var accepted = false;
  for (final candidate in tokens) {
    if (candidate.length != token.length) continue;
    var difference = 0;
    for (var i = 0; i < token.length; i++) {
      difference |= candidate.codeUnitAt(i) ^ token.codeUnitAt(i);
    }
    accepted |= difference == 0;
  }
  return accepted;
}

/// Generates resume tokens that cannot be guessed.
final class _ResumeTokens {
  Random? _random;

  /// A new token of 128 random bits, as 32 hexadecimal digits.
  String next() {
    final random = _random ??= Random.secure();
    final buffer = StringBuffer();
    // 16 bits at a time, which every platform's integers hold.
    for (var i = 0; i < 8; i++) {
      buffer.write(random.nextInt(0x10000).toRadixString(16).padLeft(4, '0'));
    }
    return buffer.toString();
  }
}
