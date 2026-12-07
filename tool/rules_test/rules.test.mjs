// Prüft firestore.rules im lokalen Firestore-Emulator (kein Zugriff auf das echte Projekt).
// Lokal: npm ci && npx firebase emulators:exec --only firestore --project demo-schichtplan "node rules.test.mjs ../../firestore.rules"
import { initializeTestEnvironment, assertSucceeds, assertFails } from '@firebase/rules-unit-testing';
import { doc, getDoc, setDoc, updateDoc, deleteDoc, writeBatch, collection, getDocs, serverTimestamp } from 'firebase/firestore';
import fs from 'node:fs';

const env = await initializeTestEnvironment({
  projectId: 'demo-schichtplan',
  firestore: { rules: fs.readFileSync(process.argv[2], 'utf8'), host: '127.0.0.1', port: 8080 },
});
let pass = 0, fail = 0;
async function t(name, p) {
  try { await p; pass++; console.log('ok  ', name); } catch (e) { fail++; console.log('FAIL', name, '\n     ', e.message.split('\n')[0]); }
}
const H = 3600e3, now = Date.now();
// Ausgangslage wie heute: Familie f1 mit altem 6-stelligem Code ohne Ablauf
await env.withSecurityRulesDisabled(async (c) => {
  const db = c.firestore();
  await setDoc(doc(db, 'families/f1'), { name: 'Familie', createdBy: 'jan', inviteCode: 'ABC23D', createdAt: 1 });
  for (const u of ['jan', 'lukas']) {
    await setDoc(doc(db, `families/f1/members/${u}`), { name: u, color: 1, joinedAt: 1 });
    await setDoc(doc(db, `users/${u}`), { familyId: 'f1' });
  }
  await setDoc(doc(db, 'invites/ABC23D'), { familyId: 'f1' });
  await setDoc(doc(db, 'families/f1/entries/jan_20261209_1'), { owner: 'jan', date: '2026-12-09', slot: 1, shiftTypeId: 't', note: '' });
  await setDoc(doc(db, 'families/f2'), { name: 'Andere', createdBy: 'other', inviteCode: '' });
  await setDoc(doc(db, 'families/f2/members/other'), { name: 'o', color: 1 });
  await setDoc(doc(db, 'config/app'), { founders: ['gruender'] });
});
const as = (u) => env.authenticatedContext(u).firestore();
const anon = env.unauthenticatedContext().firestore();
const jan = as('jan'), lukas = as('lukas'), fremd = as('fremd'), neu = as('neu'), gruender = as('gruender');

console.log('-- Bestehende Familie arbeitet wie bisher');
await t('Jan liest Familie, Mitglieder, Einträge', Promise.all([getDoc(doc(jan, 'families/f1')), getDocs(collection(jan, 'families/f1/members')), getDocs(collection(jan, 'families/f1/entries'))].map(assertSucceeds)));
await t('Jan ändert Name und Farbe', assertSucceeds(setDoc(doc(jan, 'families/f1/members/jan'), { name: 'Jan', color: 5 }, { merge: true })));
await t('Jan trägt Schicht ein', assertSucceeds(setDoc(doc(jan, 'families/f1/entries/jan_20261210_1'), { owner: 'jan', date: '2026-12-10', slot: 1, shiftTypeId: 't', note: '' })));
await t('Lukas kann Jans Eintrag nicht löschen', assertFails(deleteDoc(doc(lukas, 'families/f1/entries/jan_20261209_1'))));

console.log('-- Fremde ohne Mitgliedschaft');
await t('ohne Anmeldung: nichts lesbar', assertFails(getDoc(doc(anon, 'families/f1'))));
await t('Fremder liest Familie nicht', assertFails(getDoc(doc(fremd, 'families/f1'))));
await t('Fremder listet Einladungen nicht', assertFails(getDocs(collection(fremd, 'invites'))));
await t('Fremder listet Familien nicht', assertFails(getDocs(collection(fremd, 'families'))));
await t('alter Code ohne Ablauf ist tot', assertFails(getDoc(doc(fremd, 'invites/ABC23D'))));
await t('Beitritt mit altem Code scheitert', assertFails((() => { const b = writeBatch(fremd); b.set(doc(fremd, 'families/f1/members/fremd'), { name: 'x', color: 1, inviteCode: 'ABC23D', joinedAt: serverTimestamp() }); b.set(doc(fremd, 'users/fremd'), { familyId: 'f1' }); return b.commit(); })()));
await t('Fremder legt keine Familie an', assertFails(setDoc(doc(fremd, 'families/fx'), { name: 'Spam', createdBy: 'fremd', inviteCode: '' })));
await t('Fremder legt kein users-Dokument mit Daten an', assertFails(setDoc(doc(fremd, 'users/fremd'), { familyId: 'f1' })));
await t('Fremder legt kein users-Dokument mit Zusatzfeldern an', assertFails(setDoc(doc(fremd, 'users/fremd'), { familyId: null, muell: 'x'.repeat(1000) })));
await t('Fremder legt keine Einladung für fremde Familie an', assertFails(setDoc(doc(fremd, 'invites/ABCDEFGH'), { familyId: 'f1', createdBy: 'fremd', expiresAt: now + H })));
await t('Fremder legt kein config an', assertFails(setDoc(doc(fremd, 'config/app'), { founders: ['fremd'] })));
await t('Fremder ändert die Familie nicht', assertFails(updateDoc(doc(fremd, 'families/f1'), { inviteCode: 'ABCDEFGH', inviteExpires: now + H })));
await t('Fremder trägt sich nicht als Gründer ein', assertFails(setDoc(doc(fremd, 'families/f1/members/fremd'), { name: 'x', color: 1, joinedAt: 1 })));

console.log('-- Neuer Einladungscode, Beitritt, Ablauf');
await t('Jan erzeugt neuen Code (alter wird gelöscht)', assertSucceeds((() => { const b = writeBatch(jan); b.delete(doc(jan, 'invites/ABC23D')); b.set(doc(jan, 'invites/ABCDEFGH'), { familyId: 'f1', createdBy: 'jan', expiresAt: now + 48 * H }); b.update(doc(jan, 'families/f1'), { inviteCode: 'ABCDEFGH', inviteExpires: now + 48 * H }); return b.commit(); })()));
await t('Löschen eines nicht vorhandenen alten Codes stört nicht', assertSucceeds((() => { const b = writeBatch(jan); b.delete(doc(jan, 'invites/ZZZZZZZZ')); b.set(doc(jan, 'invites/BBBBBBBB'), { familyId: 'f1', createdBy: 'jan', expiresAt: now + 48 * H }); b.update(doc(jan, 'families/f1'), { inviteCode: 'BBBBBBBB', inviteExpires: now + 48 * H }); return b.commit(); })()));
await t('Code länger als 7 Tage gültig: abgelehnt', assertFails(setDoc(doc(jan, 'invites/CCCCCCCC'), { familyId: 'f1', createdBy: 'jan', expiresAt: now + 8 * 24 * H })));
await t('Code mit 6 Zeichen: abgelehnt', assertFails(setDoc(doc(jan, 'invites/CCCCCC'), { familyId: 'f1', createdBy: 'jan', expiresAt: now + H })));
await t('Code im Namen eines anderen: abgelehnt', assertFails(setDoc(doc(jan, 'invites/CCCCCCCD'), { familyId: 'f1', createdBy: 'lukas', expiresAt: now + H })));
await t('Code für fremde Familie: abgelehnt', assertFails(setDoc(doc(jan, 'invites/CCCCCCCE'), { familyId: 'f2', createdBy: 'jan', expiresAt: now + H })));
await t('Jan kann createdBy nicht ändern', assertFails(updateDoc(doc(jan, 'families/f1'), { createdBy: 'lukas' })));
await t('Einladung lässt sich nicht nachträglich verlängern', assertFails(updateDoc(doc(jan, 'invites/BBBBBBBB'), { expiresAt: now + 100 * H })));
await t('Neue Person liest gültigen Code', assertSucceeds(getDoc(doc(neu, 'invites/BBBBBBBB'))));
await t('Neue Person tritt bei', assertSucceeds((() => { const b = writeBatch(neu); b.set(doc(neu, 'families/f1/members/neu'), { name: 'Neu', color: 1, inviteCode: 'BBBBBBBB', joinedAt: serverTimestamp() }); b.set(doc(neu, 'users/neu'), { familyId: 'f1' }); return b.commit(); })()));
await t('Neue Person sieht jetzt die Familie', assertSucceeds(getDoc(doc(neu, 'families/f1'))));
await t('Mit Code für f1 nicht in f2 eintreten', assertFails(setDoc(doc(fremd, 'families/f2/members/fremd'), { name: 'x', color: 1, inviteCode: 'BBBBBBBB', joinedAt: 1 })));
await env.withSecurityRulesDisabled(async (c) => { await setDoc(doc(c.firestore(), 'invites/DDDDDDDD'), { familyId: 'f1', createdBy: 'jan', expiresAt: now - 1000 }); });
await t('abgelaufener Code nicht lesbar', assertFails(getDoc(doc(fremd, 'invites/DDDDDDDD'))));
await t('Beitritt mit abgelaufenem Code scheitert', assertFails(setDoc(doc(fremd, 'families/f1/members/fremd'), { name: 'x', color: 1, inviteCode: 'DDDDDDDD', joinedAt: 1 })));
await t('Code zurückziehen', assertSucceeds((() => { const b = writeBatch(lukas); b.delete(doc(lukas, 'invites/BBBBBBBB')); b.update(doc(lukas, 'families/f1'), { inviteCode: '', inviteExpires: 0 }); return b.commit(); })()));
await t('zurückgezogener Code nicht lesbar', assertFails(getDoc(doc(fremd, 'invites/BBBBBBBB'))));

console.log('-- Mitglieder entfernen und austreten');
await t('Lukas (nicht Gründer) kann Neu nicht entfernen', assertFails(deleteDoc(doc(lukas, 'families/f1/members/neu'))));
await t('Jan (Gründer) entfernt Neu', assertSucceeds(deleteDoc(doc(jan, 'families/f1/members/neu'))));
await t('Entfernte Person liest nichts mehr', assertFails(getDocs(collection(neu, 'families/f1/entries'))));
await t('Entfernte Person kann sich nicht selbst wieder eintragen', assertFails(setDoc(doc(neu, 'families/f1/members/neu'), { name: 'x', color: 1, joinedAt: 1 })));
await t('Entfernte Person kann austreten (users → null)', assertSucceeds((() => { const b = writeBatch(neu); b.delete(doc(neu, 'families/f1/members/neu')); b.set(doc(neu, 'users/neu'), { familyId: null }); return b.commit(); })()));
await t('Lukas kann sein Mitglied nicht umbenennen in fremde Felder', assertFails(setDoc(doc(lukas, 'families/f1/members/lukas'), { name: 'L', color: 1, inviteCode: 'X' }, { merge: true })));

console.log('-- Neue Familie nur für freigeschaltete Konten');
const famBatch = (db, uid, fid, code) => { const b = writeBatch(db); b.set(doc(db, `families/${fid}`), { name: 'Neu', createdBy: uid, inviteCode: code, inviteExpires: now + 48 * H, createdAt: serverTimestamp() }); b.set(doc(db, `families/${fid}/members/${uid}`), { name: 'G', color: 1, joinedAt: serverTimestamp() }); b.set(doc(db, `invites/${code}`), { familyId: fid, createdBy: uid, expiresAt: now + 48 * H }); b.set(doc(db, `users/${uid}`), { familyId: fid }); return b.commit(); };
await t('Gründer aus config/app legt Familie an', assertSucceeds(famBatch(gruender, 'gruender', 'f9', 'EEEEEEEE')));
await t('anderer Nutzer kann das nicht', assertFails(famBatch(fremd, 'fremd', 'f8', 'FFFFFFFF')));

console.log(`\n${pass} bestanden, ${fail} fehlgeschlagen`);
await env.cleanup();
process.exit(fail ? 1 : 0);
