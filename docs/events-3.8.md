# 3.8 In-App Event draft: the college basketball tournament (2027)

**Status:** draft only. Nothing has been created in App Store Connect.

The copy avoids the NCAA's marks ("March Madness", "NCAA", "Final Four", "Selection
Sunday", "Sweet Sixteen", "Elite Eight") and names no teams. The in-app copy is
separate and can say "Final Four" and "Sweet 16", the way scoreboards do. "Selection
Sunday" is left out of the public copy too, to be safe. "Bracket day" stands in for it.

## Dates (from ESPN's 2027 placeholder games, US Eastern)

| Milestone | Date |
|---|---|
| Field announced | Sun Mar 14, 2027 |
| Opening round (12 games; ESPN lists a 76-team field for 2027) | Tue–Wed Mar 16–17 |
| First round | Thu–Fri Mar 18–19 |
| Second round | Sat–Sun Mar 20–21 |
| Regional semifinals / finals | Thu–Sun Mar 25–28 |
| National semifinals | Sat Apr 3 |
| Title game | Mon Apr 5 |

## Event

- **Reference name** (internal, ≤64): `College Hoops Tournament 2027`
- **Badge:** Live Event
- **Event name** (≤30): `College Hoops Tournament` (24)
  - alt: `Tournament Bracket Live` (23)
- **Short description** (≤50): `Live scores and the full bracket, every round` (45)
  - alt: `Follow your team from bracket day to the title` (46)
- **Long description** (≤120):
  `Every tournament game: live scores, the full bracket by region, and your team's path to the title.` (98)
- **Event start:** Sun Mar 14, 2027, 6:00 PM ET (when the field is revealed)
- **Event end:** Tue Apr 6, 2027, 3:00 AM ET (after the title game)
- **Publish (promote) start:** Sun Feb 28, 2027 (the full 14 days of promotion Apple allows before the start)
- **Deep link:** `scoreline://bracket/100`. Before the field is announced it opens the bracket screen's countdown (field date + round schedule).
- **Priority:** Normal (raise to High for the first weekend if the account allows only a few at High)
- **Purpose:** Appropriate for all users, plus attract new users
- **Regions:** all where the app is available (territories unchanged)

## Media notes

- Card: a dark court-floor texture with an empty bracket outline. No team colors or logos, no tournament logo.
- Video (optional): a 15s screen capture of the region picker → tree → Final Four view on iPhone.

## Ship order

The server (`/bracket/100`) must be deployed before 3.8 reaches review, so the deep link works for reviewers.
