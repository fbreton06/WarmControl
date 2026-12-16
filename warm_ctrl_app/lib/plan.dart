/// Programme hebdomadaire du mode éco et absences, tels que les gère le
/// serveur domotique (server/warm.py, server/warm_schedule.py) : modèles et
/// textes affichés, sans dépendance à Flutter.
library;

const dayMinutes = 24 * 60;
const days = [
  'Lundi',
  'Mardi',
  'Mercredi',
  'Jeudi',
  'Vendredi',
  'Samedi',
  'Dimanche',
];
const daysShort = ['Lun', 'Mar', 'Mer', 'Jeu', 'Ven', 'Sam', 'Dim'];
const _weekdaysAbbr = ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'];
const _monthsAbbr = [
  'janv.',
  'févr.',
  'mars',
  'avr.',
  'mai',
  'juin',
  'juil.',
  'août',
  'sept.',
  'oct.',
  'nov.',
  'déc.',
];

/// Plage éco `[début, fin]` en minutes depuis minuit ; `fin` peut dépasser
/// 24 h (plage qui passe minuit), `début < fin ≤ début + 24 h`.
typedef Range = List<int>;

/// Programme d'un radiateur : plages éco des 7 jours (lundi en premier).
class Schedule {
  Schedule({required this.enabled, required this.days});

  final bool enabled;
  final List<List<Range>> days;

  factory Schedule.empty() =>
      Schedule(enabled: false, days: List.generate(7, (_) => <Range>[]));

  factory Schedule.fromJson(Map<String, dynamic> m) => Schedule(
    enabled: m['enabled'] == true,
    days: [
      for (final day in (m['days'] as List? ?? const []))
        [
          for (final r in day as List) [(r as List)[0] as int, r[1] as int],
        ],
    ],
  );

  Map<String, dynamic> toJson() => {'enabled': enabled, 'days': days};

  bool get hasRanges => days.any((d) => d.isNotEmpty);

  /// Copie modifiable des plages.
  List<List<Range>> copyDays() => [
    for (final d in days) [for (final r in d) List<int>.of(r)],
  ];
}

/// Absence telle que la renvoie le serveur.
class Vacation {
  Vacation(this.data);

  final Map<String, dynamic> data;

  double get start => (data['start'] as num).toDouble();
  double get end => (data['end'] as num).toDouble();
  double get preheatH => (data['preheat_h'] as num).toDouble();
  double get preheatAt => (data['preheat_at'] as num).toDouble();
  bool get frostMode => data['mode'] == 'frost';
  double get frost => (data['frost'] as num).toDouble();
  List<String> get sources => [
    for (final s in data['sources'] as List? ?? const []) s as String,
  ];

  /// null (prévue), `away`, `preheat` ou `back` (retour passé).
  String? get phase => data['phase'] as String?;
  bool get inProgress => phase == 'away' || phase == 'preheat';
}

/// Limites des réglages, données par le serveur.
class PlanLimits {
  const PlanLimits({
    this.frost = 8,
    this.frostMin = 5,
    this.frostMax = 12,
    this.preheatH = 12,
    this.preheatMaxH = 72,
    this.maxRanges = 8,
  });

  final double frost;
  final double frostMin;
  final double frostMax;
  final double preheatH;
  final double preheatMaxH;
  final int maxRanges;

  factory PlanLimits.fromJson(Map<String, dynamic> m) {
    double n(String k, double d) => (m[k] as num?)?.toDouble() ?? d;
    return PlanLimits(
      frost: n('frost', 8),
      frostMin: n('frost_min', 5),
      frostMax: n('frost_max', 12),
      preheatH: n('preheat_h', 12),
      preheatMaxH: n('preheat_max_h', 72),
      maxRanges: (m['max_ranges'] as num?)?.toInt() ?? 8,
    );
  }
}

/// Réglages complets (`GET /api/plan`, événement `plan` du flux).
class PlanConfig {
  PlanConfig({
    required this.schedules,
    required this.vacation,
    required this.restores,
    required this.limits,
  });

  final Map<String, Schedule> schedules;

  /// Absence prévue, en cours ou au retour ; null sans absence.
  final Vacation? vacation;

  /// Radiateurs encore à rétablir après une absence.
  final List<String> restores;
  final PlanLimits limits;

  factory PlanConfig.fromJson(Map<String, dynamic> m) => PlanConfig(
    schedules: {
      for (final e in (m['schedules'] as Map? ?? const {}).entries)
        e.key as String: Schedule.fromJson(e.value as Map<String, dynamic>),
    },
    vacation: m['vacation'] == null
        ? null
        : Vacation(m['vacation'] as Map<String, dynamic>),
    restores: [for (final s in m['restores'] as List? ?? const []) s as String],
    limits: PlanLimits.fromJson(m['limits'] as Map<String, dynamic>? ?? {}),
  );

  /// Absence prévue ou en cours (une absence à son retour est terminée).
  Vacation? get current =>
      vacation != null && vacation!.phase != 'back' ? vacation : null;
}

/// Partie programmation de la vue d'un radiateur côté serveur.
class DevicePlan {
  const DevicePlan(this.data);

  final Map<String, dynamic> data;

  bool get scheduled => data['scheduled'] == true;

  /// Mode du programme maintenant (null sans programme actif, ou pendant
  /// une absence).
  bool? get eco => data['eco'] as bool?;

  /// Prochaine bascule : (horodatage, éco).
  (double, bool)? get next {
    final n = data['next'] as List?;
    return n == null ? null : ((n[0] as num).toDouble(), n[1] == true);
  }

  /// Étape d'absence : `away`, `preheat`, `restore` ou null.
  String? get vacation => data['vacation'] as String?;
  bool get pending => data['pending'] == true;
  bool get override => data['override'] == true;
}

/// Radiateur connu du serveur (`/api/devices`, flux).
class ServerDevice {
  ServerDevice(this.data);

  final Map<String, dynamic> data;

  String get source => data['source'] as String;
  String get label => data['label'] as String? ?? source;
  bool get online => data['online'] == true;
  DevicePlan get plan =>
      DevicePlan(data['plan'] as Map<String, dynamic>? ?? const {});
}

// ── Textes ──────────────────────────────────────────────────────────────

String _pad2(int n) => n.toString().padLeft(2, '0');

/// « 22:00 » (minutes, éventuellement au-delà de 24 h).
String hhmm(int minutes) =>
    '${_pad2((minutes ~/ 60) % 24)}:${_pad2(minutes % 60)}';

DateTime fromTs(double ts) =>
    DateTime.fromMillisecondsSinceEpoch((ts * 1000).round());

double toTs(DateTime d) => d.millisecondsSinceEpoch / 1000;

String _time(DateTime d) => '${_pad2(d.hour)}:${_pad2(d.minute)}';

String _dayMonth(DateTime d) =>
    '${_weekdaysAbbr[d.weekday - 1]} ${d.day} ${_monthsAbbr[d.month - 1]}';

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;

/// « à 22:00 », « demain à 06:30 », « lun. à 06:30 », « sam. 27 déc. à
/// 18:00 ».
String whenText(double ts, {DateTime? now}) {
  final d = fromTs(ts);
  now ??= DateTime.now();
  final time = 'à ${_time(d)}';
  if (_sameDay(d, now)) return time;
  if (_sameDay(d, DateTime(now.year, now.month, now.day + 1))) {
    return 'demain $time';
  }
  final delta = d.difference(now);
  if (!delta.isNegative && delta < const Duration(days: 6)) {
    return '${_weekdaysAbbr[d.weekday - 1]} $time';
  }
  return '${_dayMonth(d)} $time';
}

/// « sam. 27 déc. à 18:00 ».
String longText(double ts) {
  final d = fromTs(ts);
  return '${_dayMonth(d)} à ${_time(d)}';
}

String _deg(double v) => '${v.toStringAsFixed(1).replaceAll('.', ',')} °C';

String vacationModeText(Vacation v) =>
    v.frostMode ? 'hors-gel ${_deg(v.frost)}' : 'radiateurs éteints';

enum PlanTone { normal, override, vacation }

/// Ligne affichée sous un radiateur pour son programme ou son absence.
class PlanInfo {
  const PlanInfo(this.tone, this.text, {this.frost = false});

  final PlanTone tone;
  final String text;

  /// Icône du hors-gel plutôt que celle de l'absence.
  final bool frost;

  @override
  String toString() => text;
}

PlanInfo? planInfo(DevicePlan p, PlanConfig? config, {DateTime? now}) {
  final v = config?.vacation;
  if (p.vacation == 'away' && v != null) {
    return v.frostMode
        ? PlanInfo(PlanTone.vacation, 'Hors-gel ${_deg(v.frost)}', frost: true)
        : const PlanInfo(PlanTone.vacation, 'Absence : arrêt');
  }
  if (p.vacation == 'preheat' && v != null) {
    return PlanInfo(
      PlanTone.vacation,
      'Relance · retour ${whenText(v.end, now: now)}',
    );
  }
  if (p.vacation == 'restore') {
    return const PlanInfo(PlanTone.vacation, 'À rétablir à son retour');
  }
  if (!p.scheduled) return null;
  if (p.pending) {
    return const PlanInfo(PlanTone.normal, 'Programmation en cours…');
  }
  final next = p.next;
  if (p.override) {
    return PlanInfo(
      PlanTone.override,
      next == null
          ? 'Dérogation au programme'
          : 'Dérogation · reprise ${whenText(next.$1, now: now)}',
    );
  }
  if (next != null) {
    return PlanInfo(
      PlanTone.normal,
      '${next.$2 ? 'Éco' : 'Normal'} ${whenText(next.$1, now: now)}',
    );
  }
  return PlanInfo(
    PlanTone.normal,
    p.eco == true ? 'Programme : toujours éco' : 'Programme : toujours normal',
  );
}

/// Titre et détail du bandeau d'absence ; null sans rien à afficher.
/// [waiting] : noms des radiateurs à rétablir encore injoignables.
(String, String)? vacationBanner(
  PlanConfig? config,
  List<String> waiting, {
  DateTime? now,
}) {
  final v = config?.current;
  if (v == null) {
    if (waiting.isEmpty) return null;
    return (
      'Retour d\'absence : radiateurs à rétablir',
      'Dès qu\'ils seront joignables : ${waiting.join(', ')}',
    );
  }
  return switch (v.phase) {
    null => (
      'Absence prévue : ${vacationModeText(v)}',
      'Du ${longText(v.start)} au ${longText(v.end)}',
    ),
    'away' => (
      'Absence en cours : ${vacationModeText(v)}',
      'Relance en éco ${whenText(v.preheatAt, now: now)} · retour '
          '${whenText(v.end, now: now)}',
    ),
    _ => (
      'Relance en cours : radiateurs en éco',
      'Retour ${whenText(v.end, now: now)}',
    ),
  };
}

/// Plages éco de chaque jour à dessiner (`[début, fin]` dans la journée),
/// une plage qui passe minuit étant coupée sur le lendemain.
List<List<Range>> daySpans(List<List<Range>> days) {
  final spans = List.generate(7, (_) => <Range>[]);
  for (var d = 0; d < days.length; d++) {
    for (final r in days[d]) {
      spans[d].add([r[0], r[1] < dayMinutes ? r[1] : dayMinutes]);
      if (r[1] > dayMinutes) spans[(d + 1) % 7].add([0, r[1] - dayMinutes]);
    }
  }
  return spans;
}

/// Plage à partir d'un début et d'une fin dans la journée : une fin pas
/// après le début est le lendemain (même heure : 24 h).
Range rangeOf(int start, int end) => [
  start,
  end > start ? end : end + dayMinutes,
];

/// Résumé du formulaire d'absence, ou ce qu'il y manque.
String vacationSummary({
  required bool started,
  required bool now,
  required double? start,
  required double? end,
  required double preheatH,
  required bool frostMode,
  required double frost,
  required int count,
  DateTime? clock,
}) {
  final at = toTs(clock ?? DateTime.now());
  final from = now ? at : start;
  if (from == null) return 'Indique la date et l\'heure du départ.';
  if (end == null) return 'Indique la date et l\'heure du retour.';
  if (end <= from) return 'Le retour doit suivre le départ.';
  if (count == 0) return 'Choisis au moins un radiateur.';
  final relaunch = end - preheatH * 3600 > from ? end - preheatH * 3600 : from;
  final during = frostMode
      ? 'hors-gel à ${_deg(frost)}'
      : 'radiateurs allumés éteints';
  final head = started
      ? 'Depuis le départ'
      : now
      ? 'Dès maintenant'
      : 'À partir du ${longText(from)}';
  return '$head : $during ($count radiateur${count > 1 ? 's' : ''}). '
      'Relance en éco le ${longText(relaunch)}'
      '${frostMode ? ', avec les consignes d\'avant le départ' : ''}. '
      'Retour le ${longText(end)} : chacun reprend son programme, ou le mode '
      'qu\'il avait avant le départ.';
}
