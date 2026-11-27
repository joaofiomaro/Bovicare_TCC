import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../../../../core/errors/firestore_error_mapper.dart';
import '../../../health/domain/entities/health_event.dart';
import '../../domain/entities/activity_item.dart';
import '../../domain/entities/dashboard_stats.dart';

class DashboardFirestoreDataSource with FirestoreErrorHandler {
  DashboardFirestoreDataSource({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
  })  : _firestore = firestore ?? FirebaseFirestore.instance,
        _auth = auth ?? FirebaseAuth.instance;

  final FirebaseFirestore _firestore;
  final FirebaseAuth _auth;

  String get _uid => _auth.currentUser!.uid;

  CollectionReference<Map<String, dynamic>> get _animalsCol =>
      _firestore.collection('users/$_uid/animals');

  CollectionReference<Map<String, dynamic>> get _vaccinationsCol =>
      _firestore.collection('users/$_uid/vaccinations');

  CollectionReference<Map<String, dynamic>> get _weighingsCol =>
      _firestore.collection('users/$_uid/weighings');

  CollectionReference<Map<String, dynamic>> get _salesCol =>
      _firestore.collection('users/$_uid/sales');

  Future<DashboardStats> getStats() => guardFirestore(() async {
        final now = DateTime.now();
        final in30Days = now.add(const Duration(days: 30));

        // Conta apenas animais ATIVOS (exclui vendidos/óbito). Filtra em memória
        // sobre o campo normalizado — docs antigos sem `exitType` contam como
        // ativos, evitando o problema de `where` em campo ausente (ver §8.3).
        final animalsSnap = await _animalsCol.get();
        final active = animalsSnap.docs.where((d) {
          final exitType = (d.data()['exitType'] as String?) ?? 'active';
          return exitType == 'active';
        }).toList();

        final total    = active.length;
        final pregnant =
            active.where((d) => d.data()['status'] == 'pregnant').length;
        final alerts = active.where((d) {
          final status = d.data()['status'];
          return status == 'sick' || status == 'attention';
        }).length;

        // Consulta comum, NÃO `.count()`: agregações só rodam no servidor e
        // falham sem internet (derrubando o dashboard inteiro). A consulta
        // comum cai no cache local quando o app está offline.
        final upcomingSnap = await _vaccinationsCol
            .where('nextDoseDateIso',
                isGreaterThanOrEqualTo: now.toIso8601String())
            .where('nextDoseDateIso',
                isLessThanOrEqualTo: in30Days.toIso8601String())
            .get();
        final upcoming = upcomingSnap.size;

        return DashboardStats(
          totalAnimals:         total,
          pregnantCount:        pregnant,
          alertCount:           alerts,
          upcomingVaccinations: upcoming,
          alertMessage: alerts > 0
              ? alerts == 1
                  ? '1 animal necessita de atenção'
                  : '$alerts animais necessitam de atenção'
              : null,
        );
      });

  /// Atividades recentes REAIS do usuário: últimas vacinações, pesagens e
  /// vendas, mescladas e ordenadas da mais recente para a mais antiga.
  /// (Substitui o mock fixo que exibia eventos fictícios como se fossem dados.)
  Future<List<ActivityItem>> getRecentActivities({int limit = 6}) =>
      guardFirestore(() async {
        final results = await Future.wait([
          _vaccinationsCol
              .orderBy('dateIso', descending: true)
              .limit(limit)
              .get(),
          _weighingsCol.orderBy('dateIso', descending: true).limit(limit).get(),
          _salesCol.orderBy('dateIso', descending: true).limit(limit).get(),
          _animalsCol.get(),
          _firestore
              .collection('users/$_uid/healthEvents')
              .orderBy('dateIso', descending: true)
              .limit(limit)
              .get(),
        ]);

        final animalNames = {
          for (final d in results[3].docs) d.id: _animalLabel(d.data()),
        };
        String animalOf(Map<String, dynamic> data) =>
            animalNames[data['animalId']] ?? 'Animal removido';

        final items = <ActivityItem>[
          for (final d in results[0].docs)
            if (_date(d.data()) case final date?)
              ActivityItem(
                type:     ActivityType.vaccination,
                title:    'Vacinação — ${d.data()['vaccineName'] ?? 'vacina'}',
                subtitle: '${animalOf(d.data())} · ${d.data()['dose'] ?? ''}',
                date:     date,
              ),
          for (final d in results[1].docs)
            if (_date(d.data()) case final date?)
              ActivityItem(
                type:     ActivityType.weight,
                title:    'Pesagem — ${animalOf(d.data())}',
                subtitle: '${_kg(d.data()['weightKg'])} kg',
                date:     date,
              ),
          for (final d in results[2].docs)
            if (_date(d.data()) case final date?)
              ActivityItem(
                type:     ActivityType.other,
                title:    'Venda — ${_heads(d.data()['headCount'])}',
                subtitle: (d.data()['buyer'] as String?)?.trim().isNotEmpty ??
                        false
                    ? 'Comprador: ${d.data()['buyer']}'
                    : null,
                date:     date,
              ),
          for (final d in results[4].docs)
            if (_date(d.data()) case final date?)
              ActivityItem(
                type:     d.data()['type'] == 'birth'
                    ? ActivityType.birth
                    : ActivityType.other,
                title:    _healthTitle(d.data()),
                subtitle: animalOf(d.data()),
                date:     date,
              ),
        ]..sort((a, b) => b.date.compareTo(a.date));

        return items.take(limit).toList();
      });

  // ---------------------------------------------------------------------------

  static DateTime? _date(Map<String, dynamic> data) =>
      DateTime.tryParse((data['dateIso'] as String?) ?? '');

  static String _animalLabel(Map<String, dynamic> data) {
    final name   = (data['name'] as String?)?.trim();
    final earTag = data['earTag'] ?? '?';
    return name != null && name.isNotEmpty ? '$name — #$earTag' : '#$earTag';
  }

  static String _healthTitle(Map<String, dynamic> data) {
    final type  = HealthEventType.values.asNameMap()[data['type']];
    final title = (data['title'] as String?) ?? 'Manejo';
    return type != null && type.isTreatment ? '${type.label} — $title' : title;
  }

  static String _kg(Object? value) =>
      value is num ? value.toStringAsFixed(0) : '?';

  static String _heads(Object? value) {
    final n = value is num ? value.toInt() : 0;
    return '$n ${n == 1 ? 'animal' : 'animais'}';
  }
}
