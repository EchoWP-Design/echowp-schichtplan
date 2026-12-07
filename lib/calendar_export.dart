// Export der Schichten in einen Kalender auf dem Handy (z. B. das Google-Konto).
//
// Jeder exportierte Termin trägt in der Beschreibung die feste Kennung des Eintrags und des
// Handys, das ihn angelegt hat (`EchoWP-Schichtplan-ID: <entryId> Gerät <geraet>`).
// Zuständig ist ein Handy für die Schichten, die es selbst überträgt: bei „nur meine“ die der
// eigenen Person, bei „ganze Familie“ alle. Für diese Schichten übernimmt es vorhandene Termine,
// egal welches Handy sie angelegt hat (auch ein früheres, neu installiertes oder ausgefallenes),
// hält genau einen passenden (den mit der kleinsten Gerätekennung, so wählen alle Handys gleich)
// und räumt Doppelte und Veraltete weg. Schichten anderer Personen bei „nur meine“ und Termine
// außerhalb des Zeitraums bleiben unangetastet, ebenso Termine ohne Schichtplan-Kennung.
import 'dart:async';
import 'dart:math';

import 'package:device_calendar_plus/device_calendar_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'logic.dart';
import 'models.dart';

const exportMarker = 'EchoWP-Schichtplan-ID: ';
const deviceMarker = 'Gerät ';

/// Zeitraum des Abgleichs: zwei Wochen zurück, vier Monate voraus.
(DateTime, DateTime) exportRange(DateTime today) =>
    (DateTime(today.year, today.month, today.day - 14), DateTime(today.year, today.month, today.day + 120));

/// Ein Termin, wie er im Kalender stehen soll.
@immutable
class PlannedEvent {
  const PlannedEvent({
    required this.key,
    required this.title,
    required this.start,
    required this.end,
    required this.allDay,
    required this.details,
    String? altTitle,
  }) : altTitle = altTitle ?? title;

  final String key;
  final String title;

  /// Titel derselben Schicht in der anderen Export-Art („F“ bzw. „Jan: F“). Ein anderes Handy
  /// mit der anderen Einstellung schreibt diesen Titel; er gilt dann ebenfalls als passend.
  final String altTitle;
  final DateTime start;
  final DateTime end;
  final bool allDay;
  final String details;

  String descriptionFor(String device) => '$details\n\n$exportMarker$key $deviceMarker$device';
}

/// Ein vorhandener, von der App angelegter Termin.
@immutable
class ExistingEvent {
  const ExistingEvent({
    required this.id,
    required this.key,
    this.device = '',
    required this.title,
    required this.start,
    required this.end,
    required this.allDay,
  });

  final String id;
  final String key;

  /// Gerätekennung des Handys, das den Termin angelegt hat ('' = Version vor 1.0.4).
  final String device;
  final String title;
  final DateTime start;
  final DateTime end;
  final bool allDay;

  bool matches(PlannedEvent p) =>
      title == p.title && allDay == p.allDay && start.isAtSameMomentAs(p.start) && end.isAtSameMomentAs(p.end);

  /// Wie [matches], erlaubt aber auch den Titel der anderen Export-Art (für Termine anderer Handys).
  bool matchesEither(PlannedEvent p) =>
      (title == p.title || title == p.altTitle) &&
      allDay == p.allDay &&
      start.isAtSameMomentAs(p.start) &&
      end.isAtSameMomentAs(p.end);
}

/// Kennung aus der Beschreibung lesen, oder null bei fremden Terminen.
String? markerOf(String? description) {
  if (description == null) return null;
  final i = description.lastIndexOf(exportMarker);
  if (i < 0) return null;
  // Nur die Kennung selbst (uid_JJJJMMTT_platz): Google kann die Beschreibung in HTML verpacken.
  final m = _keyRe.firstMatch(description.substring(i + exportMarker.length));
  return m?.group(0);
}

final _keyRe = RegExp(r'[A-Za-z0-9]+_\d{8}_\d');
final _deviceRe = RegExp(deviceMarker + r'([a-z0-9]{8})');

/// Gerätekennung aus der Beschreibung, '' bei Terminen älterer Versionen.
String deviceOf(String? description) {
  if (description == null) return '';
  final i = description.lastIndexOf(exportMarker);
  if (i < 0) return '';
  return _deviceRe.firstMatch(description.substring(i))?.group(1) ?? '';
}

/// Neue zufällige Gerätekennung (8 Zeichen a–z, 0–9).
String newDeviceId([Random? random]) {
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final r = random ?? Random.secure();
  return List.generate(8, (_) => chars[r.nextInt(chars.length)]).join();
}

/// Gewünschte Termine aus den Einträgen. [onlyOwner] = nur diese Person, sonst ganze Familie.
List<PlannedEvent> plannedEvents({
  required Iterable<Entry> entries,
  required Map<String, ShiftType> typesById,
  required Map<String, Member> membersByUid,
  String? onlyOwner,
}) {
  final result = <PlannedEvent>[];
  for (final e in entries) {
    if (onlyOwner != null && e.owner != onlyOwner) continue;
    final type = typesById[e.shiftTypeId];
    final DateTime day;
    try {
      day = parseDateKey(e.date);
    } catch (_) {
      continue;
    }
    if (type == null) continue;
    final who = membersByUid[e.owner]?.name ?? '';
    // Titel = Kürzel (Jans Wunsch), Langname steht in der Beschreibung
    final short = type.code.trim().isEmpty ? type.name : type.code.trim();
    final long = who.isNotEmpty ? '$who: $short' : short;
    final title = onlyOwner == null ? long : short;
    final altTitle = onlyOwner == null ? short : long;
    final DateTime start, end;
    if (type.allDay) {
      start = DateTime(day.year, day.month, day.day);
      end = DateTime(day.year, day.month, day.day + 1);
    } else {
      start = DateTime(day.year, day.month, day.day, 0, type.start);
      end = DateTime(day.year, day.month, day.day + (type.overnight ? 1 : 0), 0, type.end);
    }
    final details = [
      '${type.name} (${type.code}), ${type.timeLabel}',
      if (who.isNotEmpty) who,
      if (e.note.isNotEmpty) e.note,
    ].join('\n');
    result.add(
      PlannedEvent(
        key: e.id,
        title: title,
        altTitle: altTitle,
        start: start,
        end: end,
        allDay: type.allDay,
        details: details,
      ),
    );
  }
  return result;
}

/// Was zu tun ist, damit der Kalender genau [planned] enthält.
class SyncPlan {
  const SyncPlan({required this.create, required this.delete, required this.unchanged});

  final List<PlannedEvent> create;
  final List<String> delete;
  final int unchanged;

  bool get isEmpty => create.isEmpty && delete.isEmpty;
}

final _keyPartsRe = RegExp(r'^(.+)_(\d{8})_\d$');

/// Person (uid) aus der Kennung `uid_JJJJMMTT_platz`, '' wenn unlesbar.
String keyOwner(String key) => _keyPartsRe.firstMatch(key)?.group(1) ?? '';

/// Tag `JJJJMMTT` aus der Kennung, '' wenn unlesbar.
String keyDay(String key) => _keyPartsRe.firstMatch(key)?.group(2) ?? '';

/// Plan für dieses Handy ([device]).
///
/// [onlyOwner] = Export „nur meine“ (uid), null = ganze Familie. [fromKey]/[toKey] (`JJJJ-MM-TT`)
/// begrenzen, welche vorhandenen Termine angefasst werden. Schichten in [protect] (z. B. Einträge,
/// deren Schichtart dieses Handy noch nicht kennt) bleiben unangetastet.
SyncPlan planSync(
  List<PlannedEvent> planned,
  List<ExistingEvent> existing, {
  required String device,
  String? onlyOwner,
  String? fromKey,
  String? toKey,
  Set<String> protect = const {},
}) {
  final from = fromKey?.replaceAll('-', ''), to = toKey?.replaceAll('-', '');
  bool inRange(String key) {
    final d = keyDay(key);
    return d.isNotEmpty && (from == null || d.compareTo(from) >= 0) && (to == null || d.compareTo(to) <= 0);
  }

  final responsible = <String, List<ExistingEvent>>{};
  final delete = <String>[];
  for (final e in existing) {
    if (!inRange(e.key) || protect.contains(e.key)) continue;
    if (e.device.isEmpty) {
      // Aus der Zeit vor 1.0.4, als sich Handys gegenseitig Termine gelöscht haben
      delete.add(e.id);
    } else if (e.device == device || onlyOwner == null || keyOwner(e.key) == onlyOwner) {
      responsible.putIfAbsent(e.key, () => []).add(e);
    }
  }
  final create = <PlannedEvent>[];
  var unchanged = 0;
  final plannedKeys = <String>{};
  for (final p in planned) {
    if (!plannedKeys.add(p.key)) continue;
    final found = responsible.remove(p.key) ?? const <ExistingEvent>[];
    // Unter den passenden den mit der kleinsten Gerätekennung behalten: alle Handys wählen denselben.
    // Eigene Termine müssen genau stimmen (sonst neu schreiben), fremde dürfen den Titel der
    // anderen Export-Art tragen, damit sich „nur meine“ und „ganze Familie“ nicht bekämpfen.
    final matching = found.where((e) => e.device == device ? e.matches(p) : e.matchesEither(p)).toList()
      ..sort((a, b) {
        final d = a.device.compareTo(b.device);
        return d != 0 ? d : a.id.compareTo(b.id);
      });
    final keep = matching.firstOrNull;
    if (keep == null) {
      create.add(p);
    } else {
      unchanged++;
    }
    delete.addAll(found.where((e) => !identical(e, keep)).map((e) => e.id));
  }
  // Übrig: Schichten, die es nicht mehr gibt
  for (final list in responsible.values) {
    delete.addAll(list.map((e) => e.id));
  }
  return SyncPlan(create: create, delete: delete, unchanged: unchanged);
}

/// Einstellungen des Exports (auf dem Handy gespeichert, nicht in der Cloud).
@immutable
class ExportConfig {
  const ExportConfig({required this.calendarId, required this.calendarName, required this.wholeFamily});

  final String calendarId;
  final String calendarName;
  final bool wholeFamily;
}

/// Ergebnis eines Abgleichs für die Anzeige.
@immutable
class ExportResult {
  const ExportResult({
    required this.created,
    required this.deleted,
    required this.unchanged,
    required this.at,
    this.perPerson = const {},
    this.skipped = 0,
  });

  final int created, deleted, unchanged;
  final DateTime at;

  /// Übertragene Schichten je Person (Name → Anzahl).
  final Map<String, int> perPerson;

  /// Einträge ohne bekannte Schichtart (nicht übertragbar).
  final int skipped;

  String get label {
    final t = '${at.hour.toString().padLeft(2, '0')}:${at.minute.toString().padLeft(2, '0')}';
    final total = perPerson.values.fold(0, (a, b) => a + b);
    final people = perPerson.entries.map((e) => '${e.key} ${e.value}').join(', ');
    final changes = created == 0 && deleted == 0 ? 'keine Änderung nötig' : '$created neu, $deleted entfernt';
    final skip = skipped > 0 ? ' $skipped Einträge ohne Schichtart übersprungen.' : '';
    return 'Abgeglichen um $t: $total Schichten im Kalender${people.isEmpty ? '' : ' ($people)'}, $changes.$skip';
  }
}

/// Anzahl je Person, in der Reihenfolge der Mitglieder.
Map<String, int> countPerPerson(List<PlannedEvent> planned, Iterable<Entry> entries, List<Member> members) {
  final ownerByKey = {for (final e in entries) e.id: e.owner};
  final counts = <String, int>{};
  for (final p in planned) {
    final owner = ownerByKey[p.key];
    if (owner != null) counts[owner] = (counts[owner] ?? 0) + 1;
  }
  return {
    for (final m in members)
      if (counts.containsKey(m.uid)) m.name: counts[m.uid]!,
  };
}

class CalendarExport {
  CalendarExport._();

  static final instance = CalendarExport._();

  static const _kId = 'export_calendar_id', _kName = 'export_calendar_name', _kFamily = 'export_family';
  static const _kDevice = 'export_device_id';

  /// Kennung dieses Handys für die exportierten Termine (bleibt bis zur Neuinstallation gleich).
  String _device = '';

  final config = ValueNotifier<ExportConfig?>(null);
  final lastResult = ValueNotifier<ExportResult?>(null);
  final lastError = ValueNotifier<String?>(null);

  DeviceCalendar get _cal => DeviceCalendar.instance;
  bool _loaded = false;
  Future<void>? _running;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final p = await SharedPreferences.getInstance();
      _device = p.getString(_kDevice) ?? '';
      if (_device.isEmpty) {
        _device = newDeviceId();
        await p.setString(_kDevice, _device);
      }
      final id = p.getString(_kId);
      if (id != null && id.isNotEmpty) {
        config.value = ExportConfig(
          calendarId: id,
          calendarName: p.getString(_kName) ?? '',
          wholeFamily: p.getBool(_kFamily) ?? false,
        );
      }
    } catch (e) {
      debugPrint('Export-Einstellungen nicht lesbar: $e');
    }
  }

  Future<void> save(ExportConfig? c) async {
    final p = await SharedPreferences.getInstance();
    if (c == null) {
      await p.remove(_kId);
      await p.remove(_kName);
      await p.remove(_kFamily);
    } else {
      await p.setString(_kId, c.calendarId);
      await p.setString(_kName, c.calendarName);
      await p.setBool(_kFamily, c.wholeFamily);
    }
    config.value = c;
    lastResult.value = null;
    lastError.value = null;
  }

  /// Fragt nach der Kalender-Berechtigung. true = erteilt.
  Future<bool> ensurePermission() async {
    var status = await _cal.hasPermissions();
    if (status != CalendarPermissionStatus.granted) status = await _cal.requestPermissions();
    return status == CalendarPermissionStatus.granted;
  }

  /// Beschreibbare, sichtbare Kalender, Google-Konten zuerst.
  Future<List<Calendar>> writableCalendars() async {
    final list = (await _cal.listCalendars()).where((c) => !c.readOnly && !c.hidden).toList();
    int rank(Calendar c) => (c.accountType ?? '').contains('google') ? 0 : 1;
    list.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : '${a.accountName}${a.name}'.compareTo('${b.accountName}${b.name}');
    });
    return list;
  }

  Future<List<ExistingEvent>> _existing(String calendarId, DateTime from, DateTime to) async {
    final events = await _cal.listEvents(from, to, calendarIds: [calendarId]);
    return [
      for (final e in events)
        if (e.calendarId == calendarId && !e.isRecurring && markerOf(e.description) != null)
          ExistingEvent(
            id: e.eventId,
            key: markerOf(e.description)!,
            device: deviceOf(e.description),
            title: e.title,
            start: e.startDate,
            end: e.endDate,
            allDay: e.isAllDay,
          ),
    ];
  }

  /// Gleicht den gewählten Kalender mit den Einträgen ab. Läuft nie doppelt gleichzeitig.
  /// Jeder Termin wird einzeln geschrieben: Scheitert einer, laufen die übrigen trotzdem weiter.
  Future<void> sync({
    required String uid,
    required List<Member> members,
    required List<ShiftType> types,
    required List<Entry> entries,
    DateTime? now,
  }) async {
    while (_running != null) {
      try {
        await _running!.timeout(const Duration(minutes: 2));
      } on TimeoutException {
        _running = null; // hängender Lauf darf spätere nicht blockieren
      }
    }
    await load();
    final c = config.value;
    if (c == null || _device.isEmpty) return;
    final done = Completer<void>();
    _running = done.future;
    final errors = <String>[];
    try {
      final (from, to) = exportRange(now ?? DateTime.now());
      final fromKey = dateKey(from), toKey = dateKey(to);
      final typesById = {for (final t in types) t.id: t};
      final inRange = entries
          .where((e) => e.date.compareTo(fromKey) >= 0 && e.date.compareTo(toKey) <= 0)
          .where((e) => c.wholeFamily || e.owner == uid)
          .toList();
      final planned = plannedEvents(
        entries: inRange,
        typesById: typesById,
        membersByUid: {for (final m in members) m.uid: m},
        onlyOwner: c.wholeFamily ? null : uid,
      );
      final unknownType = {for (final e in inRange) if (!typesById.containsKey(e.shiftTypeId)) e.id};
      final skipped = unknownType.length;
      SyncPlan makePlan(List<ExistingEvent> existing) => planSync(
            planned,
            existing,
            device: _device,
            onlyOwner: c.wholeFamily ? null : uid,
            fromKey: fromKey,
            toKey: toKey,
            protect: unknownType,
          );
      // Ein Tag Puffer, damit Nachtschichten am Rand mitgezählt werden
      final listTo = to.add(const Duration(days: 2));
      var plan = makePlan(await _existing(c.calendarId, from, listTo));
      final unchanged = plan.unchanged;
      // Erst anlegen, dann löschen: So fehlt nie eine Schicht, falls das Löschen scheitert.
      var created = 0, deleted = 0;
      for (var round = 0; round < 2; round++) {
        for (final p in plan.create) {
          if (await _create(c.calendarId, p, errors)) created++;
        }
        for (final id in plan.delete) {
          if (await _delete(id, errors)) deleted++;
        }
        // Kontrolle: Kalender neu lesen und prüfen, ob jetzt alles da ist
        plan = makePlan(await _existing(c.calendarId, from, listTo));
        if (plan.create.isEmpty) break;
      }
      if (plan.create.isNotEmpty) {
        final sample = plan.create.take(3).map((p) => '${p.title} am ${dateKey(p.start)}').join(', ');
        errors.insert(0, '${plan.create.length} Schichten fehlen nach dem Abgleich im Kalender, z. B. $sample');
      }
      lastResult.value = ExportResult(
        created: created,
        deleted: deleted,
        unchanged: unchanged,
        at: DateTime.now(),
        perPerson: countPerPerson(planned, inRange, members),
        skipped: skipped,
      );
      lastError.value = errors.isEmpty ? null : '${errors.length} Probleme. ${errors.first}';
    } catch (e) {
      lastError.value = 'Kalender-Abgleich fehlgeschlagen: ${_describe(e)}';
    } finally {
      _running = null;
      done.complete();
    }
  }

  Future<bool> _create(String calendarId, PlannedEvent p, List<String> errors) async {
    try {
      await _cal
          .createEvent(
            calendarId: calendarId,
            title: p.title,
            startDate: p.start,
            endDate: p.end,
            isAllDay: p.allDay,
            description: p.descriptionFor(_device),
          )
          .timeout(const Duration(seconds: 20));
      return true;
    } catch (e) {
      errors.add('Anlegen „${p.title}“ am ${dateKey(p.start)}: ${_describe(e)}');
      return false;
    }
  }

  /// Löscht einen Termin. „Nicht gefunden“ zählt als erledigt (schon gelöscht).
  Future<bool> _delete(String id, List<String> errors) async {
    try {
      await _cal.deleteEvent(instanceId: id).timeout(const Duration(seconds: 20));
      return true;
    } on DeviceCalendarException catch (e) {
      if (e.errorCode == DeviceCalendarError.notFound) return true;
      errors.add('Löschen von Termin $id: ${_describe(e)}');
    } catch (e) {
      errors.add('Löschen von Termin $id: ${_describe(e)}');
    }
    return false;
  }

  static String _describe(Object e) {
    if (e is DeviceCalendarException) {
      if (e.errorCode == DeviceCalendarError.permissionDenied) {
        return 'keine Berechtigung für den Kalender (Einstellungen → Apps → Schichtplan → Berechtigungen)';
      }
      return '${e.errorCode.name}: ${e.message}';
    }
    if (e is TimeoutException) return 'keine Antwort vom Kalender (Zeitüberschreitung)';
    return '$e';
  }

  /// Prüfbericht als Text: was dieses Handy plant und was es in den Kalendern vorfindet.
  Future<String> report({
    required String uid,
    required List<Member> members,
    required List<ShiftType> types,
    required List<Entry> entries,
    required String appVersion,
  }) async {
    await load();
    final c = config.value;
    final out = StringBuffer()
      ..writeln('Prüfbericht EchoWP Schichtplan $appVersion')
      ..writeln('Zeit: ${DateTime.now().toString().substring(0, 16)}')
      ..writeln('Gerät: $_device');
    final me = members.where((m) => m.uid == uid).firstOrNull?.name ?? '?';
    out.writeln('Angemeldet als: $me');
    if (c == null) {
      out.writeln('Export: aus');
    } else {
      out
        ..writeln('Export: ${c.wholeFamily ? 'ganze Familie' : 'nur meine'}')
        ..writeln('Kalender: ${c.calendarName} (id ${c.calendarId})');
    }
    final nameOf = {for (final m in members) m.uid: m.name};
    String person(String key) => nameOf[key.substring(0, key.lastIndexOf('_', key.lastIndexOf('_') - 1))] ?? '?';
    final (from, to) = exportRange(DateTime.now());
    final fromKey = dateKey(from), toKey = dateKey(to);
    final typesById = {for (final t in types) t.id: t};
    final inRange = entries.where((e) => e.date.compareTo(fromKey) >= 0 && e.date.compareTo(toKey) <= 0).toList();
    out.writeln('Zeitraum: $fromKey bis $toKey');
    final perOwner = <String, int>{};
    for (final e in inRange) {
      final n = nameOf[e.owner] ?? '?';
      perOwner[n] = (perOwner[n] ?? 0) + 1;
    }
    out.writeln(
      'Schichten im Schichtplan: ${inRange.length} (${perOwner.entries.map((e) => '${e.key} ${e.value}').join(', ')})',
    );
    final noType = inRange.where((e) => !typesById.containsKey(e.shiftTypeId)).length;
    if (noType > 0) out.writeln('davon ohne bekannte Schichtart: $noType');
    if (c != null) {
      final planned = plannedEvents(
        entries: inRange.where((e) => c.wholeFamily || e.owner == uid),
        typesById: typesById,
        membersByUid: {for (final m in members) m.uid: m},
        onlyOwner: c.wholeFamily ? null : uid,
      );
      out.writeln('Soll dieses Handy übertragen: ${planned.length}');
    }
    out.writeln();
    out.writeln('Schichtplan-Termine in den Kalendern dieses Handys:');
    try {
      final cals = await _cal.listCalendars();
      for (final cal in cals) {
        final found = await _existing(cal.id, from, to.add(const Duration(days: 2)));
        if (found.isEmpty && cal.id != c?.calendarId) continue;
        final byDevice = <String, int>{};
        final byPerson = <String, int>{};
        final keys = <String, int>{};
        for (final e in found) {
          final d = e.device.isEmpty ? 'ohne Kennung' : (e.device == _device ? 'dieses Handy' : e.device);
          byDevice[d] = (byDevice[d] ?? 0) + 1;
          final n = person(e.key);
          byPerson[n] = (byPerson[n] ?? 0) + 1;
          keys[e.key] = (keys[e.key] ?? 0) + 1;
        }
        final doubles = keys.values.where((v) => v > 1).length;
        final missing = c != null && cal.id == c.calendarId
            ? inRange
                  .where(
                    (e) =>
                        (c.wholeFamily || e.owner == uid) &&
                        typesById.containsKey(e.shiftTypeId) &&
                        !keys.containsKey(e.id),
                  )
                  .toList()
            : const <Entry>[];
        out
          ..writeln(
            '• ${cal.name} [${cal.accountName ?? '-'}] id ${cal.id}${cal.id == c?.calendarId ? ' ← gewählt' : ''}${cal.readOnly ? ' (nur lesen)' : ''}',
          )
          ..writeln(
            '  Termine: ${found.length}; je Person: ${byPerson.entries.map((e) => '${e.key} ${e.value}').join(', ')}',
          )
          ..writeln('  je Handy: ${byDevice.entries.map((e) => '${e.key} ${e.value}').join(', ')}')
          ..writeln('  doppelt: $doubles');
        if (missing.isNotEmpty) {
          out.writeln(
            '  fehlen: ${missing.length}, z. B. ${missing.take(4).map((e) => '${nameOf[e.owner] ?? '?'} ${e.date}').join(', ')}',
          );
        }
      }
    } catch (e) {
      out.writeln('Kalender nicht lesbar: ${_describe(e)}');
    }
    final r = lastResult.value;
    if (r != null) out.writeln('\nLetzter Abgleich: ${r.label}');
    final err = lastError.value;
    if (err != null) out.writeln('Fehler: $err');
    return out.toString();
  }

  /// Entfernt beim Ausschalten die Termine, für die dieses Handy zuständig ist, im Zeitraum:
  /// eigene und alte ohne Gerätekennung, bei „nur meine“ ([uid] gesetzt, [wholeFamily] aus)
  /// zusätzlich alle Termine der eigenen Person, auch die eines früheren Handys.
  /// Termine anderer Personen von anderen Handys bleiben stehen.
  Future<int> removeAll(String calendarId, {String? uid, bool wholeFamily = true, DateTime? now}) async {
    await load();
    final (from, to) = exportRange(now ?? DateTime.now());
    final fromKey = dateKey(from).replaceAll('-', ''), toKey = dateKey(to).replaceAll('-', '');
    final existing = (await _existing(calendarId, from, to.add(const Duration(days: 2)))).where((e) {
      final d = keyDay(e.key);
      if (d.compareTo(fromKey) < 0 || d.compareTo(toKey) > 0) return false;
      return e.device.isEmpty || e.device == _device || (!wholeFamily && uid != null && keyOwner(e.key) == uid);
    });
    final errors = <String>[];
    var n = 0;
    for (final e in existing) {
      if (await _delete(e.id, errors)) n++;
    }
    if (errors.isNotEmpty) throw StateError('${errors.length} Termine ließen sich nicht löschen. ${errors.first}');
    return n;
  }
}
