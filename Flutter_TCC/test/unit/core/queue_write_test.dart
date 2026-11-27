import 'dart:async';

import 'package:bovicare/core/errors/firestore_error_mapper.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const grace = Duration(milliseconds: 50);

  test('confirmação do servidor dentro do prazo completa na hora', () async {
    await queueWrite(Future<void>.value(), grace: grace);
  });

  test('erro imediato (ex.: regra negada online) chega a quem chamou', () {
    expect(
      queueWrite(Future<void>.error(StateError('negado')), grace: grace),
      throwsStateError,
    );
  });

  test('offline (servidor nunca responde) não trava: segue após o prazo',
      () async {
    final neverConfirmed = Completer<void>().future;
    await queueWrite(neverConfirmed, grace: grace)
        .timeout(const Duration(seconds: 2));
  });

  test('recusa que chega depois do prazo não vira erro não tratado', () async {
    final pending = Completer<void>();
    await queueWrite(pending.future, grace: grace);
    pending.completeError(StateError('recusado depois'));
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });
}
