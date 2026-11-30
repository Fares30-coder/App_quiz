/// Jour du défi : jour calendaire de Paris (Europe/Paris), celui que le
/// serveur utilise (`start_quiz`, `challenge_day`). Calculé depuis l'instant
/// UTC de l'appareil : identique au jour serveur quel que soit le fuseau du
/// téléphone, tant que son horloge est à l'heure.
///
/// Règle de l'heure d'été européenne (en vigueur depuis 1996) : UTC+2 du
/// dernier dimanche de mars, 1 h UTC, au dernier dimanche d'octobre, 1 h UTC ;
/// UTC+1 le reste de l'année. Sans base de fuseaux (calcul synchrone, testable).
/// Le serveur, lui, lit la base de fuseaux : si l'UE supprime le changement
/// d'heure, mettre cette règle à jour (sinon décalage d'une heure en été).
library;

/// Dernier dimanche de [month] de [year], à 1 h UTC (heure du changement).
DateTime _lastSundayAt1hUtc(int year, int month) {
  final last = DateTime.utc(year, month + 1, 0);
  return DateTime.utc(year, month, last.day - last.weekday % 7, 1);
}

/// Décalage de Paris par rapport à UTC à l'instant [instant].
Duration parisOffset(DateTime instant) {
  final u = instant.toUtc();
  final summer = !u.isBefore(_lastSundayAt1hUtc(u.year, 3)) &&
      u.isBefore(_lastSundayAt1hUtc(u.year, 10));
  return Duration(hours: summer ? 2 : 1);
}

/// Jour calendaire de Paris à l'instant [instant], en minuit local (comme
/// `dayOf`) : comparable avec `isSameDay` et les autres jours de l'app.
DateTime parisDayOf(DateTime instant) {
  final p = instant.toUtc().add(parisOffset(instant));
  return DateTime(p.year, p.month, p.day);
}

/// Instant (UTC) du prochain minuit de Paris après [instant] : fin du défi
/// du jour.
DateTime parisDayEnd(DateTime instant) {
  final p = instant.toUtc().add(parisOffset(instant));
  final midnight = DateTime.utc(p.year, p.month, p.day + 1);
  // Décalage en vigueur juste avant minuit (aucun changement d'heure entre
  // 22 h et minuit à Paris).
  return midnight
      .subtract(parisOffset(midnight.subtract(const Duration(hours: 3))));
}
