# Responding

A directory for the members of Chaveirim, Hatzalah, Shomrim and the fire departments around them. Volunteers use it
on their own phones, often on the way to a call. Two people run it, and both of them may work on it with Claude.

## The rules, for every change

1. **Nobody is ever logged out.** The web address, the storage names on the phone (`kj-first-response-…`, `responding-…`),
   the name of the cache in `docs/sw.js` and the login tables stay as they are. A phone that is logged in never shows the
   login page, not for a moment and not with bad internet.
2. **As simple and neat as it can be.** Only what is needed on a screen, in plain lines. A lot of things are a list with
   one line for each, and the details are inside after a tap. No extra logos, no example text in empty boxes, nothing
   that jumps while someone presses. Things one can do go inside one button ("Add": New person, From another
   organization, Paste list), so the outside stays clean. Before adding something, look for what can go.
3. **Back always goes to the page before.** Every new page, sheet, menu or big picture has its own step for the phone's
   Back button. Sheets also slide down with the finger.
4. **Ask instead of guessing.** Only what a list or a person says is a fact. What is worked out, or where two lists
   disagree, is a short question on that person's page, with its reason, and not shown as a fact till it is answered.
5. **The same name is not the same person.** Lines are put together only when somebody said so, or when the lists say it
   themselves: the same name with the same phone number. When he would have two lines on one list by it, or two numbers in
   Central Hatzalah, it is asked.
6. **Crossed out in a list means he used to be.** It is kept as an old number, never as the number he has now. Each
   organization's own list decides about its numbers. A full list that is sent in is an update of that organization.
   Pasted in the app it goes in right away, without a question: the newest list decides, and what changed is told after it, for a
   moment at the bottom (`listSays`). No Undo stands there or on the page: it is in More, `Undo changes`. A list can be of a whole
   box, with all its areas in it: everybody goes into his own area. What the list itself says about the area is right, whatever
   letters the numbers have, and is never asked. Only what it does not say is asked, all who are alike in one line, and under it
   everybody with his number, his phone and who has that number in the app now.
7. **Central Hatzalah is one agency** with nine areas: Williamsburg, Boro Park, Flatbush, Riverdale, Staten Island,
   Catskills, East Side, West Side and Washington Heights. Nobody has two numbers there at the same time. The same name in two
   areas is two men, or one man who moved: that stays a question, and with a yes he is asked which number he has now. The
   other one is his old number then. Every other Hatzalah is an agency of its own.
8. **Names stay as they were written.** Yiddish is only added next to the English. It is spelled right, or it is a question.
9. **Every option on one organization is on all of them.** A new organization gets its logo and its phone number right away.
   In a fire department the chiefs are on top of the list, and 1 to 6 are its cars: `Monroe Car 1`, not Monroe 1. Who is on
   a list without a number gets it right there.
10. **Pictures:** the profile picture shows only him, head and shoulders, not too close. In his gallery a picture opens in
    full, with everyone who is in it, so the full picture is never thrown away. One good picture, not five that are nearly
    the same. No profile picture until there is a clear one. Faces are read on the phone, no picture is sent anywhere for it.
    Whoever scans his own pictures keeps what was found on his phone: only a picture in which he named somebody goes into
    the app. Over a big picture lies the watermark of who is logged in, light enough not to disturb. One picture at a
    time can be shared from there: it goes out with his light name on it, and it is told like a shared contact.
    What is in the app and can go (the same picture twice, nobody in it but men who are no members, somebody too small
    and far to be told) is shown on one page, `Clean up`, and goes only with a press there, all of it or one at a time, with Undo.
    What was removed is for 90 days in `Removed pictures`, always the last line behind Options on the Pictures page, and one press puts it back.
11. **This repository is public.** No member's name, number, picture or address, and no key or password, in the code, in a
    test, in a commit message or in an issue. The data is on the server, and comes to a phone only after a login.

## How it is built

- `src/app.html` is the whole app: edit only this. `node scripts/build.js` makes `docs/index.html` and `docs/version.json`
  out of it; commit all three together. The build stops when there is Yiddish or member data in the source, when a name is there twice, or a `var` is
  called like a function. Never go around that.
- `docs/` on the branch `main` **is the live app** (GitHub Pages). Phones get it a minute or two after a push.
- `docs/sw.js` keeps the whole page on the phone, so the app opens with bad internet too. It only takes a page that came in
  full: it looks for `window.__kjBooted=true`, which is there once in the source.
- Some wifis block the place the app is on, let it hang, or cut off a big file. Then the same files come from our own server,
  `supabase/functions/app`: with the arrow (`newestBuild`, `newestPage` in the app), and by itself when the app is opened (`ours`,
  `file` in `sw.js`). It hands out only what is in `docs/` and never looks at the data; it is put on the server by hand when it
  changes. Whatever waits for an answer has an end: `rpc`, `getText`, `inTime`, `read`.
- One look everywhere: white cards with one soft shadow (`--shadow`) and no lines around them, `.row` for a line of a list,
  `.role-badge` and `.role-tag` for what someone is. Something new is made of these parts, with the same sizes and colors, in
  light and in dark.
- An organization starts with one card (logo, name, small round buttons, `.head-act`) and one thin line to search with
  (`searchLine`, and `typeLine` where one types right there); what can be chosen is inside the small button at its end
  (`showButton`, `showSheet`). Then comes the list, as high as it can be.
  Nothing is there twice: adding is the + at the bottom, for the organization or the person that is open, and there is no Search at the bottom.
- A box on the home page is only a name: `in` in the record of each organization says in which one it is (`boxOf`), "-" is by itself. A new
  box is made on one page (`renderBoxIn`): its name, a check on everything that goes in, one button; the same page is behind "In it" on Edit
  of a box and in its Add. A finger held on a box or an organization puts it into another box or takes it off (`openMoveSheet`), and Edit has
  it too, the same on all of them. Held and pulled it goes along with the finger, like an app on a phone (`carry`): the others make room,
  over the middle of a box an organization goes in there, over another organization the two get a new box. The order is for everybody:
  `order` in the record of the page (`e|box:*` the home page, `e|box:*Hatzalah` a box), and `inPlace` puts them in it. What is removed gets `gone` in its record and does not show any more (`isGone`, `goneLines`); nothing of it is
  deleted, so Undo and `Undo changes` bring all of it back, and so does adding one with the same name. Who is in another organization too stays
  there with his name, his details and his pictures (`dropOrgs`, `keepWithHim`).
- A search goes with the box it is in (`renderSearch`), the same in every box: first what this box has, the whole number on
  top; under it, a little smaller, what the others have: the organizations that are called so, then who has that very number
  or name, every man once. An organization that is called so is one line with its phone, its people are inside.
  A name that is typed in English finds him when the list has it in Yiddish, from the first letters on, and the other way round
  (`otherWay`, `writtenSo`). When nobody in the box is written so, who may be meant there comes before the others ("Did you mean",
  `addMaybe`: Aron for "ari", Weisz for "weiss"). In the others only a real name counts, the ones of the same box first.
- Someone's page and its Edit are one page (`renderHisPage`): on Edit the same lines stand at the same places, and a tap on one
  changes it or takes it off. What is new about him comes in with Add (`openAddToHim`), a small sheet for each thing (`detailsOf`): the same buttons at the
  same places for everybody, from Add at the bottom and from the last line of his details, which is there on every page of a man and on Edit.
  A line that is only a number of his (KJ EMS) has the same ones, and they are for the line that is he himself (`ownLine`).
  Whoever loses one of his lines (`removeLines`, `newHolder`) stays one man with the others, and no line says that number any more (`keepWithHim`).
- A number that goes to somebody else ("308 is 33 now") is one go with one Undo: Number on his Edit page (`openUnitSheet`, `moveNumbers`).
  His number till now is kept as his old one. Who had the new one gets another number right there, or he is with the past members
  (`a|past-…`): with `line` when nobody knows yet what he is now. Then everything of his waits there, his pictures too
  (`linesWaiting`), it asks "What is he now?", and with the answer it all comes back (`comesBack`).
- A past member has a page like everybody else (`pastEntry`): what was his and his pictures stay with his record (`was`, or `line` as long as
  it is asked what he is now). He is on no list and in no count: `findEntry` knows only who is on a list, `findMan` knows him too. Who is
  only a name at a number gets a record of his own when something is added to him (`pastRecord`).
- A list of a whole box ("All Chavivim" at `Whose list is it?`): `areasIn` knows how the areas of the box are called and which letters
  each has, `divideList` puts every line into its area (the heading over it, its column, the letters of the number, or that he is there
  already), `renderListAsk` asks about the rest (`askMen`: who they are; a tap on one says it for him alone), and `putWhole` saves all of it in one go. How a list calls an area is kept as `also` in
  the record of the organization, so it is asked once.
- Who is in more than one organization: the same name with the same phone number goes together by itself (`surePairs`), right with
  a list that goes in (`tieNew`), and a moment after the questions were counted for what is in the app already (`tieByItself`). It is
  kept as an answer that says `by`, it is told in `Undo changes`, and what was undone there is only asked from then on (`notTied`).
  A name alone is always asked: of the first ones that were answered one in five was two men, in the same place too. What may well be
  him (`likely`: the same phone number, or the same place, `homePlace`) is the list `Same person?` and its number on the home page; the
  same name in another place is one line at the end of it. After a list `Same person?` is there for the ones on that list alone (`openSame`).
- `Undo changes` (More, and at the end of someone's Edit: `renderChanges`) shows what `r_changes` has: `app.overlay_was` and
  `app.photos_was` keep what every record and every picture was before, for 90 days, since Dec 30, 2026. A line of a list is one row
  there (`oneRow`), what was saved in one go is one step (`changeSteps`), and steps about the same men are one line (`changeGroups`).
  What was changed again since then is undone first (`inTheWay`), and a line is only shown when something of its own would be another
  way (`leftOf`). A new kind of record needs its words in `stepSays`. On the way back the page of somebody who is not there any
  more is left out (`leftOut`).
- What he is sure about he takes off that page, so it does not pile up: a line slid away, "All done" at a day, and then
  "Older ones too". Nothing is undone by it. It goes to `Done`, the last line of the page, and comes back from there; in a search
  and on one man's page `Done` is open by itself, so whoever looks for something finds it. The two who run the app have one list
  together, `e|done:*` (`readDone`, `writeDone`): what one of them takes off is off for the other one too. Who may change just some
  of the lists sees only his own changes there, and his `Done` is on his phone only. It is made of the times of what was saved, and
  the ones next to each other become one (`joinDone`), so it stays small. It is never told as a change itself.
- The old numbers stand on his page and in the small box, one line for each (`buildHistoryCard`): the number, that it was his, and
  who has it now; and who had his number before him, with what that one is now.
- An iPhone sometimes goes on as if the keyboard were still there, and then all that stands still on the screen is too high.
  `barsBack` puts it back. Whatever has a field in it and goes off the screen goes with `offPage` (the field lets go of the
  keyboard first), and whatever has to fit over the keyboard asks `whileScreen`.
- There is one microphone, `openTalk`, for every place where one can talk, and one button for it, `micButton`. A second press
  turns it off at once, and so does everything else that closes its sheet. Held, it is like a radio. Nothing else starts one.
- Whatever shows a member as a line or as a round face has him in `_entry`: then he comes up when a finger is held on it
  (`holdOn`), and so do the others when it slides on.
- A finger that rests on a big picture has a magnifying glass over it (`glassOver`). It goes along, from one face to the next, and
  says who each one is (`meant` of `peopleOn`). Whom it is on when the finger goes up is the one he means. Of a picture that is
  close up already the finger moves the picture, as before.
- Something new that people should know about gets one line in `TIPS`: it is circled once on every phone, with a few words.
- `Scan my pictures` (`goHunting`) keeps what it found in IndexedDB `responding-found-v1`, never with the pictures of the app.
  All pictures together have an end, `PICTURE_ROOM`: with a full server nobody could change anything any more.
- `docs/logos/org/` is the book of logos: `book.json` says which place has which logo and phone number (`k` the kind, `n` how the
  place is called, `f` the file, `p` the phone, `s` its small pictures that are in the app, `not` words in a name that make it
  another one of the same place, `late` came into the book later: who took the general logo off before still gets this one). A new Chaveirim, Chavivim, Shomrim, Hatzalah, fire department, ambulance squad (`EMS`) or police
  department (`Police`) gets its logo and phone from there by itself, whether anybody opens it or not (`seekLogos`), and a logo opens big from there.
  What it is says its name or the box it is in ("South Florida" in the box of the Hatzalahs, `bookKind`), also when the place is written
  another way (`nearPlace`) or the letters it is called for short stand next to it ("(HSF)", `noShort`). A box he made gets one too, and with another name it is looked at again (`bookAgain`).
  Without a logo of its own an organization shows the one of the box it is in. Central Hatzalah has its own (the heart with
  the H, `h-central`), for a box with its areas in it too; the Hatzalah box and who has no logo of his own there show the sign that all
  Hatzalahs share (`h-all-general`). One more: a clean `.webp` on white, 720 wide or
  high, and a line in `book.json`. The towns of the county's lists have a small one too, in `docs/logos/` with the same name
  (320, see-through, `AREA_LOGOS`): of a long one only its sign (RPS, Empress), all of it is in the big one. Only the real logo
  goes in, never one with a shop's name on it.
- `docs/face/<number>/` never changes once it is live, phones keep it for good. A changed file goes into a new number.
- `supabase/` is what runs on the server. Data on the server is live for everybody the moment it is changed: look before
  changing it, change it in one transaction, and keep what is replaced. What a line of `app.overlay` was before a
  change is kept for 90 days in `app.overlay_was`, so a mistake can be put right.
- The changes people make are records with a key and a revision (`app.overlay`): `a|` added, `e|` edited, `d|` deleted,
  `p|` profile picture. Older versions of the app read the same records, so a new kind has to be harmless for them.
- The gallery (`renderEveryone`) is one big picture for each organization with its name on it (`albumCard`), and nothing next to it: no rows that slide,
  no numbers, no logos. The best picture is on top and stays that one (`coverFirst`): of the ones that were put in there and the ones with
  three of its men or more (`groupShots`). Without any, the faces of its people. A tap opens all of it (`renderScenes`): that picture, the others
  in squares of one size (`pic-grid`, the faces are not what is cut off: `thumbPic`), then everybody of it in round pictures. What there
  is to do with pictures is behind the small button Options (`pictureOptions`), always the same lines at the same places.
  Whoever is opened there, his pictures are small boxes first, one alone too, and one is big only after a tap (`buildPhotosSection`). On a big one
  stand the ways on (`photo-ways`): `All pictures`, or two fingers together, makes everything small again, and `Contact` goes to his page.
- `photosByKey()` tells whose every picture is, never the picture itself: only `photoBlob(p)` reads one. The small ones for the
  lists are made once and kept in `responding-small-v1`, so they are there with the list. Every store on the phone is opened
  with `phoneStore`. A picture that is changed gets a new id.
- An iPhone gives the app about 5 MB for what it writes down (`localStorage`). Big things go into IndexedDB, and what
  the phone knows of the server is only written together with the changes it belongs to (`saveSync`).

## Before it goes live

- `git pull` first: the other one may have changed something. Only one of the two works on it at a time.
- Try it in a real browser at 390 and 320 pixels wide, on a tablet, in dark mode, with search and with Back. Nothing
  may scroll sideways, and there may be no error in the console.
- Finished and tested: merge it to `main`, look that the new version is live, and say in one or two short lines what is new.
