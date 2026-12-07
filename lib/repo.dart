// Zugriff auf Cloud Firestore. Alle Handys lesen und schreiben dieselben Dokumente.
//
// Aufbau:
//   config/app                        {founders: [uid, …]}  nur in der Firebase-Konsole pflegbar
//   users/{uid}                       {familyId}
//   invites/{code}                    {familyId, createdBy, expiresAt}  (expiresAt = ms seit 1970)
//   families/{fid}                    {name, createdBy, inviteCode, inviteExpires}
//   families/{fid}/members/{uid}      {name, color, inviteCode?, joinedAt}
//   families/{fid}/shiftTypes/{id}    ShiftType
//   families/{fid}/entries/{entryId}  Entry  (entryId = uid_JJJJMMTT_platz)
import 'package:cloud_firestore/cloud_firestore.dart';

import 'logic.dart';
import 'models.dart';

class Repo {
  Repo(this.db, this.uid);

  final FirebaseFirestore db;
  final String uid;

  DocumentReference<Map<String, dynamic>> get _userDoc => db.collection('users').doc(uid);
  DocumentReference<Map<String, dynamic>> _family(String fid) => db.collection('families').doc(fid);

  /// Familie des Nutzers. Nur vom Server bestätigte Stände zählen: Sonst meldet der lokale
  /// Zwischenspeicher die Familie schon, bevor der Server die Mitgliedschaft kennt, und die
  /// folgenden Abfragen scheitern an den Zugriffsregeln (permission-denied).
  Stream<String?> familyId() => _userDoc
      .snapshots(includeMetadataChanges: true)
      .where((s) => !s.metadata.hasPendingWrites)
      .map((s) => s.data()?['familyId'] as String?)
      .distinct();

  Stream<Family?> family(String fid) =>
      _family(fid).snapshots().map((s) => s.exists ? Family.fromMap(s.id, s.data()!) : null);

  Stream<List<Member>> members(String fid) => _family(fid).collection('members').snapshots().map((q) {
        final list = q.docs.map((d) => Member.fromMap(d.id, d.data())).toList();
        list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        return list;
      });

  Stream<List<ShiftType>> shiftTypes(String fid) => _family(fid).collection('shiftTypes').snapshots().map((q) {
        final list = q.docs.map((d) => ShiftType.fromMap(d.id, d.data())).toList();
        list.sort((a, b) => a.order != b.order ? a.order.compareTo(b.order) : a.name.compareTo(b.name));
        return list;
      });

  /// Einträge aller Personen von `from` bis `to` (jeweils `JJJJ-MM-TT`, einschließlich).
  Stream<List<Entry>> entries(String fid, String from, String to) => _family(fid)
      .collection('entries')
      .where('date', isGreaterThanOrEqualTo: from)
      .where('date', isLessThanOrEqualTo: to)
      .snapshots()
      .map((q) => q.docs.map((d) => Entry.fromMap(d.id, d.data())).toList());

  /// Wie [entries], aber nur vom Server bestätigte, vollständige Stände. Für den Kalender-Export:
  /// Der lokale Zwischenspeicher enthält oft nur die zuletzt angesehenen Tage; ein Abgleich
  /// damit würde alle anderen Termine im Kalender löschen.
  Stream<List<Entry>> entriesConfirmed(String fid, String from, String to) => _family(fid)
      .collection('entries')
      .where('date', isGreaterThanOrEqualTo: from)
      .where('date', isLessThanOrEqualTo: to)
      .snapshots(includeMetadataChanges: true)
      .where((q) => !q.metadata.isFromCache && !q.metadata.hasPendingWrites)
      .map((q) => q.docs.map((d) => Entry.fromMap(d.id, d.data())).toList());

  /// Legt eine neue Familie an. Das dürfen nur Konten, die in der Firebase-Konsole unter
  /// `config/app` → `founders` eingetragen sind; sonst [StateError].
  Future<void> createFamily({required String familyName, required String memberName, DateTime? now}) async {
    final famRef = db.collection('families').doc();
    final code = newInviteCode();
    final expires = (now ?? DateTime.now()).add(inviteValidity).millisecondsSinceEpoch;
    final batch = db.batch();
    batch.set(famRef, {
      'name': familyName,
      'createdBy': uid,
      'inviteCode': code,
      'inviteExpires': expires,
      'createdAt': FieldValue.serverTimestamp(),
    });
    batch.set(famRef.collection('members').doc(uid), {
      'name': memberName,
      'color': memberPalette.first.toARGB32(),
      'joinedAt': FieldValue.serverTimestamp(),
    });
    batch.set(db.collection('invites').doc(code), {'familyId': famRef.id, 'createdBy': uid, 'expiresAt': expires});
    batch.set(_userDoc, {'familyId': famRef.id});
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') {
        throw StateError('Neue Familien sind gesperrt. Lass dir von deiner Familie einen Einladungscode geben.');
      }
      rethrow;
    }
  }

  /// Tritt per Einladungscode bei. Wirft [StateError], wenn der Code unbekannt oder abgelaufen ist.
  Future<void> joinFamily({required String code, required String memberName}) async {
    final normalized = normalizeInviteCode(code);
    const unknown = 'Diesen Einladungscode gibt es nicht oder er ist abgelaufen. Lass dir einen neuen geben.';
    if (normalized.length != inviteLength) throw StateError(unknown);
    final DocumentSnapshot<Map<String, dynamic>> invite;
    try {
      invite = await db.collection('invites').doc(normalized).get(const GetOptions(source: Source.server));
    } on FirebaseException catch (e) {
      // Unbekannte und abgelaufene Codes lassen die Zugriffsregeln gar nicht erst lesen
      if (e.code == 'permission-denied' || e.code == 'not-found') throw StateError(unknown);
      rethrow;
    }
    final fid = invite.data()?['familyId'] as String?;
    if (!invite.exists || fid == null) throw StateError(unknown);
    final color = memberPalette[uid.hashCode.abs() % memberPalette.length].toARGB32();
    final batch = db.batch();
    batch.set(_family(fid).collection('members').doc(uid), {
      'name': memberName,
      'color': color,
      'inviteCode': normalized,
      'joinedAt': FieldValue.serverTimestamp(),
    });
    batch.set(_userDoc, {'familyId': fid});
    try {
      await batch.commit();
    } on FirebaseException catch (e) {
      if (e.code == 'permission-denied') throw StateError(unknown);
      rethrow;
    }
  }

  /// Neuer Einladungscode für [inviteValidity]; der bisherige wird gelöscht und gilt nicht mehr.
  Future<String> newInvite(String fid, {String oldCode = '', DateTime? now}) async {
    final code = newInviteCode();
    final expires = (now ?? DateTime.now()).add(inviteValidity).millisecondsSinceEpoch;
    final batch = db.batch();
    if (oldCode.isNotEmpty && oldCode != code) batch.delete(db.collection('invites').doc(oldCode));
    batch.set(db.collection('invites').doc(code), {'familyId': fid, 'createdBy': uid, 'expiresAt': expires});
    batch.update(_family(fid), {'inviteCode': code, 'inviteExpires': expires});
    await batch.commit();
    return code;
  }

  /// Einladungscode zurückziehen: Danach kann niemand mehr beitreten.
  Future<void> revokeInvite(String fid, String code) async {
    final batch = db.batch();
    if (code.isNotEmpty) batch.delete(db.collection('invites').doc(code));
    batch.update(_family(fid), {'inviteCode': '', 'inviteExpires': 0});
    await batch.commit();
  }

  /// Entfernt ein Mitglied aus der Familie (nur für die Person, die die Familie angelegt hat).
  Future<void> removeMember(String fid, String memberUid) => _family(fid).collection('members').doc(memberUid).delete();

  /// Selbst austreten (z. B. nachdem man entfernt wurde): danach Anlegen oder Beitreten wie beim ersten Start.
  Future<void> leaveFamily(String fid) async {
    final batch = db.batch();
    batch.delete(_family(fid).collection('members').doc(uid));
    batch.set(_userDoc, {'familyId': null});
    await batch.commit();
  }

  Future<void> updateMe(String fid, {required String name, required int color}) =>
      _family(fid).collection('members').doc(uid).set({'name': name, 'color': color}, SetOptions(merge: true));

  Future<void> saveShiftType(String fid, ShiftType type) {
    final col = _family(fid).collection('shiftTypes');
    final ref = type.id.isEmpty ? col.doc() : col.doc(type.id);
    return ref.set(type.copyWith(id: ref.id).toMap());
  }

  Future<void> setEntry(String fid, DateTime day, int slot, String shiftTypeId) {
    final id = entryId(uid, day, slot);
    final entry = Entry(id: id, owner: uid, date: dateKey(day), slot: slot, shiftTypeId: shiftTypeId);
    return _family(fid).collection('entries').doc(id).set(entry.toMap());
  }

  Future<void> deleteEntry(String fid, String id) => _family(fid).collection('entries').doc(id).delete();
}
