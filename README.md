# Responding

Directory app (Hatzalah, FD, Shomrim, Orange County agencies).

- `src/app.html` — the app (edit this).
- `docs/index.html` — the published app, made by `node scripts/build.js` (strips code comments).
- `docs/face` — the face reader. It runs on the phone; no picture is sent anywhere for it. `5/faces.js` is what the app uses; the big files it needs are in `2`. Where they come from: `2/LICENSE.txt`; the two models were made with `scripts/make-faces.py`. Files in a numbered folder never change (phones keep them for good): a changed one goes into a new number.
- `supabase/schema.sql` — server: login (admin codes, one phone per login), shared edits and photos.
  Member data is stored on the server and downloads only after login; it is not in this repository.
- `supabase/006_tell.sql` and `supabase/functions/tell` — one person is told, as a notification on his phone, when somebody shares a contact or there is a login to check.
- Hebrew letters: Frank Ruhl Libre (SIL Open Font License 1.1), embedded in `src/app.html`.
