import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'factory_api.dart';
import 'tehhclass.dart';

// Keep only a fingerprint and a retry key on the shared terminal. A lost
// response must not cause another insert after switching networks or restarting.
Future<int> submitInternalDefect(Map<String, Object> draft) async {
  final actor = FactoryApi.actor;
  if (actor == null || actor != tehhclass.user_id) {
    throw const FactoryException('Подтвердите вход в приложение.');
  }
  final fingerprint = sha256.convert(utf8.encode(jsonEncode([actor, draft])));
  final key = 'internal:$fingerprint';
  final db = tehhclass.database;
  final requestId = await db.transaction((tx) async {
    final old = await tx.query('pending_defects',
        columns: ['request_id'], where: 'draft=?', whereArgs: [key]);
    if (old.isNotEmpty) return old.single['request_id'] as String;
    final id = FactoryApi.newRequestId();
    await tx.insert('pending_defects', {'draft': key, 'request_id': id});
    return id;
  });
  if (FactoryApi.actor != actor) {
    throw const FactoryException('Сотрудник сменился.');
  }
  final response = await FactoryApi.request('/v2/internal-defects',
      method: 'POST', jsonBody: {...draft, 'requestId': requestId});
  final data = jsonDecode(utf8.decode(response.bodyBytes));
  if (response.statusCode != 200 ||
      data is! Map ||
      data['id'] is! int ||
      (data['id'] as int) <= 0) {
    final error = data is Map ? data['error'] : null;
    throw FactoryException(switch (error) {
      'detail_changed' =>
        'Деталь не найдена в этом заказе. Выберите её заново.',
      'unsupported_comment' =>
        'Уберите из примечания эмодзи и специальные символы.',
      'request_unconfirmed' ||
      'request_conflict' =>
        'Нет подтверждения. Проверьте запись у ответственного перед созданием нового брака.',
      'internal_not_saved' => 'Брак не сохранён. Повторите отправку.',
      'route_not_found' =>
        'Обновите фабричный API для отправки внутренних браков.',
      _ => 'Сервер не подтвердил запись. Повторите отправку с теми же данными.',
    });
  }
  await db.delete('pending_defects',
      where: 'draft=? AND request_id=?', whereArgs: [key, requestId]);
  return data['id'] as int;
}
