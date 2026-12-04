String? brakDeletionBlockedReason(Map<dynamic, dynamic> row) {
  if (row['LOG_COUNT'] == 0) return 'Удаление этой записи недоступно';
  if (row['LOG_COUNT'] != 1 || row['BRAK_COUNT'] != 1) {
    return 'Удаление этой записи недоступно';
  }
  if (row['UNCHECKED_COUNT'] != 1)
    return 'Запись уже обработана — удаление недоступно';
  return null;
}
