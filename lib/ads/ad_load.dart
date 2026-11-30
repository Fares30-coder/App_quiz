import 'dart:async';

import 'package:flutter/foundation.dart';

/// Au-delà, un chargement de pub est abandonné (SDK sans réponse).
const adLoadTimeout = Duration(seconds: 30);

/// Règle commune aux chargements de pub (bannière, interstitiel, récompense) :
/// lance [load] et attend [done], complété par les callbacks du SDK.
/// `null` si [load] lève ou si rien n'arrive avant [timeout] : [dispose]
/// libère alors ce qui existe déjà. Les callbacks doivent ignorer une réponse
/// tardive (`done.isCompleted`) et libérer une pub arrivée après le délai.
Future<T?> awaitAdLoad<T>(
  Completer<T?> done,
  Future<void> Function() load,
  void Function() dispose, {
  Duration timeout = adLoadTimeout,
}) {
  void giveUp(String reason) {
    if (done.isCompleted) return;
    if (kDebugMode) debugPrint('Pub non chargée : $reason');
    dispose();
    done.complete(null);
  }

  final timer = Timer(timeout, () => giveUp('délai dépassé'));
  Future<void>.sync(load).catchError((Object e) => giveUp('$e'));
  return done.future.whenComplete(timer.cancel);
}
