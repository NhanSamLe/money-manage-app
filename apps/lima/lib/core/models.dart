/// LiMa data models (mirror the /v1/life JSON).
DateTime? _dt(Object? v) => v == null ? null : DateTime.tryParse('$v')?.toLocal();

class LifeEvent {
  const LifeEvent({
    required this.id,
    required this.title,
    required this.kind,
    required this.start,
    this.end,
    this.place,
    this.note,
    this.source = 'MANUAL',
    this.status = 'PLANNED',
    this.taskId,
    this.locked = false,
    this.flexible = false,
    this.version = 1,
  });
  factory LifeEvent.fromJson(Map<String, dynamic> j) => LifeEvent(
        id: '${j['id']}',
        title: '${j['title'] ?? ''}',
        kind: '${j['kind'] ?? 'OTHER'}',
        start: _dt(j['start_at']) ?? DateTime.now(),
        end: _dt(j['end_at']),
        place: j['place'] as String?,
        note: j['note'] as String?,
        source: '${j['source'] ?? 'MANUAL'}',
        status: '${j['status'] ?? 'PLANNED'}',
        taskId: j['task_id'] as String?,
        locked: j['locked'] == true,
        flexible: j['flexible'] == true,
        version: (j['version'] as num?)?.toInt() ?? 1,
      );
  final String id;
  final String title;
  final String kind;
  final DateTime start;
  final DateTime? end;
  final String? place;
  final String? note;
  final String source;
  final String status;
  final String? taskId;
  final bool locked;
  final bool flexible;
  final int version;

  bool get done => status == 'DONE';
  bool get skipped => status == 'SKIPPED';
  bool get byAssistant => source == 'AI' || source == 'AUTO' || source == 'TEMPLATE' || source == 'RECURRING';
  int get minutes => end == null ? 30 : end!.difference(start).inMinutes;
}

class LifeTask {
  const LifeTask({required this.id, required this.title, this.due, this.priority = 2, this.estimate = 30, this.energy = 'ANY', this.done = false, this.carried = 0, this.placedEventId});
  factory LifeTask.fromJson(Map<String, dynamic> j) => LifeTask(
        id: '${j['id']}',
        title: '${j['title'] ?? ''}',
        due: _dt(j['due_at']),
        priority: (j['priority'] as num?)?.toInt() ?? 2,
        estimate: (j['estimate_min'] as num?)?.toInt() ?? 30,
        energy: '${j['energy'] ?? 'ANY'}',
        done: j['done'] == true,
        carried: (j['carried_count'] as num?)?.toInt() ?? 0,
        placedEventId: j['placed_event_id'] as String?,
      );
  final String id;
  final String title;
  final DateTime? due;
  final int priority;
  final int estimate;
  final String energy;
  final bool done;
  final int carried;
  final String? placedEventId;
}

class LifeHabit {
  const LifeHabit({required this.id, required this.name, required this.kind, required this.target, required this.period, required this.today, required this.streak, this.usualTime, this.last14 = const []});
  factory LifeHabit.fromJson(Map<String, dynamic> j) => LifeHabit(
        id: '${j['id']}',
        name: '${j['name'] ?? ''}',
        kind: '${j['kind'] ?? 'OTHER'}',
        target: (j['target'] as num?)?.toInt() ?? 1,
        period: '${j['period'] ?? 'DAY'}',
        today: (j['today'] as num?)?.toInt() ?? 0,
        streak: (j['streak'] as num?)?.toInt() ?? 0,
        usualTime: j['usual_time'] as String?,
        last14: [for (final x in (j['last14'] as List? ?? const [])) (x as Map)['count'] as int? ?? 0],
      );
  final String id;
  final String name;
  final String kind;
  final int target;
  final String period;
  final int today;
  final int streak;
  final String? usualTime;
  final List<int> last14;
}

class Conflict {
  const Conflict({required this.kind, required this.message, this.proposalEventId, this.proposalStart, this.proposalEnd, this.proposalLabel});
  factory Conflict.fromJson(Map<String, dynamic> j) {
    final p = j['proposal'] as Map?;
    return Conflict(
      kind: '${j['kind']}',
      message: '${j['message']}',
      proposalEventId: p?['event_id'] as String?,
      proposalStart: p?['start_at'] as String?,
      proposalEnd: p?['end_at'] as String?,
      proposalLabel: p?['label'] as String?,
    );
  }
  final String kind;
  final String message;
  final String? proposalEventId;
  final String? proposalStart;
  final String? proposalEnd;
  final String? proposalLabel;
}

class Reminder {
  const Reminder({required this.id, required this.at, required this.kind, required this.title, required this.body, this.eventId});
  factory Reminder.fromJson(Map<String, dynamic> j) =>
      Reminder(id: (j['id'] as num).toInt(), at: _dt(j['at']) ?? DateTime.now(), kind: '${j['kind']}', title: '${j['title']}', body: '${j['body']}', eventId: j['event_id'] as String?);

  /// The calendar block a BLOCK reminder is about (its notification gets "Xong" and "Nhắc lại sau").
  final String? eventId;
  final int id;
  final DateTime at;
  final String kind;
  final String title;
  final String body;
}

class DayView {
  const DayView({required this.date, required this.events, required this.habits, required this.tasks, required this.conflicts, required this.free, required this.reminders, this.wake, this.sleep, this.template, this.unplaced = const []});
  factory DayView.fromJson(Map<String, dynamic> j) => DayView(
        date: '${j['day'] ?? j['date']}',
        events: [for (final e in (j['events'] as List? ?? const [])) LifeEvent.fromJson((e as Map).cast<String, dynamic>())]..sort((a, b) => a.start.compareTo(b.start)),
        habits: [for (final e in (j['habits'] as List? ?? const [])) LifeHabit.fromJson((e as Map).cast<String, dynamic>())],
        tasks: [for (final e in (j['tasks'] as List? ?? const [])) LifeTask.fromJson((e as Map).cast<String, dynamic>())],
        conflicts: [for (final e in (j['conflicts'] as List? ?? const [])) Conflict.fromJson((e as Map).cast<String, dynamic>())],
        free: [for (final e in (j['free'] as List? ?? const [])) (start: '${(e as Map)['start']}', end: '${e['end']}', minutes: (e['minutes'] as num).toInt())],
        reminders: [for (final e in (j['reminders'] as List? ?? const [])) Reminder.fromJson((e as Map).cast<String, dynamic>())],
        wake: j['wake'] as String?,
        sleep: j['sleep'] as String?,
        template: j['template'] as String?,
        unplaced: [for (final e in (j['unplaced'] as List? ?? const [])) '${(e as Map)['title']}'],
      );
  final String date;
  final List<LifeEvent> events;
  final List<LifeHabit> habits;
  final List<LifeTask> tasks;
  final List<Conflict> conflicts;
  final List<({String start, String end, int minutes})> free;
  final List<Reminder> reminders;
  final String? wake;
  final String? sleep;
  final String? template;
  final List<String> unplaced;

  /// Blocks of this calendar day only (last night's sleep that ends this morning is shown as "Ngủ đến 06:30").
  List<LifeEvent> get today => events;
  int get doneCount => events.where((e) => e.done && e.kind != 'SLEEP').length;
  int get countable => events.where((e) => !e.skipped && e.kind != 'SLEEP' && e.kind != 'MEAL').length;
}

class AgendaItem {
  const AgendaItem({required this.date, this.start, this.end, required this.title, required this.kind, required this.category, required this.important});
  factory AgendaItem.fromJson(Map<String, dynamic> j) => AgendaItem(
        date: '${j['date']}',
        start: j['start'] as String?,
        end: j['end'] as String?,
        title: '${j['title']}',
        kind: '${j['kind'] ?? 'OTHER'}',
        category: '${j['category']}',
        important: j['important'] == true,
      );
  final String date;
  final String? start;
  final String? end;
  final String title;
  final String kind;
  final String category;
  final bool important;
}
