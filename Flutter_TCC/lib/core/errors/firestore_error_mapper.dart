import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/logger.dart';

import 'failures.dart';

/// Converte exceções do Firestore em [Failure] tipadas, com mensagens em PT-BR.
Failure mapFirestoreException(Object error) {
  if (error is FirebaseException) {
    return switch (error.code) {
      'unavailable' ||
      'deadline-exceeded' =>
        const NetworkFailure('Sem conexão. Verifique sua internet.'),
      'permission-denied' =>
        const AuthFailure('Você não tem permissão para acessar estes dados.'),
      'unauthenticated' =>
        const AuthFailure(),
      _ => ServerFailure(
          error.message ?? 'Erro ao comunicar com o servidor.',
        ),
    };
  }
  return const UnknownFailure();
}

/// Mixin para data sources do Firestore: encapsula chamadas mapeando
/// qualquer [FirebaseException] para uma [Failure] amigável.
mixin FirestoreErrorHandler {
  Future<T> guardFirestore<T>(Future<T> Function() operation) async {
    try {
      return await operation();
    } on FirebaseException catch (e) {
      throw mapFirestoreException(e);
    }
  }
}

/// Quanto [queueWrite] espera pela confirmação do servidor antes de seguir.
const Duration kWriteConfirmGrace = Duration(seconds: 1);

/// Grava sem travar quando o app está offline.
///
/// O `Future` de `set`/`update`/`delete`/`batch.commit()` só completa quando o
/// SERVIDOR confirma — sem internet, nunca. Mas a gravação já vai para o cache
/// local e para a fila de sincronização no instante da chamada: as leituras
/// seguintes já a enxergam e o Firestore envia sozinho quando a rede voltar.
///
/// Por isso espera só [grace]: online, a confirmação costuma chegar antes e
/// um erro do servidor (ex.: regra negada) ainda chega à tela; offline, segue
/// com a gravação pendente. Uma recusa que chegue depois só é registrada no
/// log (o Firestore já desfaz a gravação local nesse caso).
Future<void> queueWrite(
  Future<void> write, {
  Duration grace = kWriteConfirmGrace,
}) {
  final result = Completer<void>();
  final timer = Timer(grace, () {
    if (!result.isCompleted) result.complete();
  });
  write.then(
    (_) {
      timer.cancel();
      if (!result.isCompleted) result.complete();
    },
    onError: (Object e, StackTrace st) {
      timer.cancel();
      if (!result.isCompleted) {
        result.completeError(e, st);
      } else {
        appLogger.w('Gravação pendente recusada pelo servidor', error: e);
      }
    },
  );
  return result.future;
}

/// `true` se o documento existe — consultando o servidor quando há internet
/// e o cache local quando não há. Offline, um documento que nunca passou pelo
/// aparelho (ex.: id recém-gerado num cadastro) conta como inexistente em vez
/// de lançar `unavailable`.
Future<bool> docExists(DocumentReference<Object?> ref) async {
  try {
    return (await ref.get()).exists;
  } on FirebaseException catch (e) {
    if (e.code == 'unavailable') return false;
    rethrow;
  }
}
