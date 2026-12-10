# Growth push — Dec 10, 2026

Approved directions: ratings, the iPhone listing, in-app events, fantasy outreach, leaning into the Mac. Apple Search Ads is out. Social adds X and Mastodon.

## Where things stand (pulled today)

- **New downloads, Dec 6–8:** 15 first-time (Mac 11, iPhone 4). 13 came from App Store search.
- **Last 30 days, App Store installs:** 84 new installs; 76 finished onboarding; 46 picked a favorite team; 27 allowed notifications; 6 added a widget; 4 started a Live Activity.
- **Retention:** day-1 is about 30% and day-7 about 10% (week of Nov 23: 41 installs, 13 back on day 1, 4 on day 7).
- **Ratings:** 7 total (US 7, all other countries 0). The rating prompt fired 9 times in 30 days, but the count hasn't moved.
- **Promotional text:** every language on iOS and Mac **still advertises the Black Friday sale**, which ended Dec 1.
- **Keywords:** "fantasy" and "injury" don't appear anywhere.
- **iPhone screenshots:** the new 8-shot set is live and looks good, but nothing shows fantasy, injuries or themes.
- **Mac screenshots:** weak. They're small and dim on black, and 4 of the 5 show the same Denmark–Norway match. They have no fantasy and nothing to tell them apart.
- **In-app events:** Christmas Day, NFL Playoffs and Super Bowl are approved, and the CFP Playoff Rounds event is live. The CFP Title Game event is still a draft. There is no fantasy event.
- **Custom product pages:** 4 are live (College Football, F1, NFL, Soccer). There's no fantasy page.

## 1. Fix now (live within minutes, no App Review)

**Promotional text, replacing the Black Friday text.** iOS and Mac use the same text.

- en (all English locales, plus hr, fr-FR and pt-BR, which carried English before), 166 characters:
  > New: fantasy football, live. See who's booming and busting every week, scored your way. Pro brings in your Sleeper or ESPN league. Plus injury reports for every team.
- es-MX, 166 characters:
  > Nuevo: fantasy football en vivo. Mira quién brilla y quién decepciona cada semana, con tus puntos. Con Pro, importa tu liga de Sleeper o ESPN. Y reportes de lesiones.

## 2. In-app event: fantasy playoffs (needs App Review, about a day)

- **Name** (30 chars max): Fantasy Playoffs, Live
- **Short description** (50 chars max): Every point for your lineup, as it happens
- **Long description:** Your fantasy playoffs are here. Watch your lineup score in real time, see who's booming and busting across every game, and bring in your Sleeper or ESPN league.
- **Badge:** Live Event. **Dates:** Dec 17 – Jan 4 (fantasy playoffs are weeks 15–17).
- **Card art:** done, at `SportsCal/fastlane/events/fantasy-playoffs-card.png` (brown football, "Your fantasy playoffs, live.").
- **Still needed:** the tall image for the event page, which should be a real fantasy screen. I'll capture it from the simulator using the demo league.
- **For 3.6:** add a `scoreline://fantasy` link so tapping the event opens Fantasy directly.
- **Also:** submit the CFP Title Game draft. Its art is already made.

## 3. Listing changes for 3.6 (keywords and screenshots change only with a new version)

**Keywords:** drop the off-season `wnba` and `indycar`, and add `fantasy` and `injury`.
- iOS en-US (97/100): `nfl,nba,mlb,nhl,f1,ncaa,college,cfp,bowl,soccer,premier,mls,widget,calendar,nascar,fantasy,injury`
- Mac en-US (98/100): `nfl,nba,mlb,nhl,f1,ncaa,college,soccer,fixtures,scoreboard,menu bar,calendar,nascar,fantasy,injury`
- Other apps' trademarks (Sleeper, ESPN) stay out of the keywords.

**iPhone screenshots:**
- Add a fantasy shot ("Your fantasy team, live") in slot 2 and an injuries shot.
- Move "College football, ranked" later, since its season ends in January.

**Mac screenshots:**
- Redo all five with the same style as the iPhone set: color gradient, big captions, and the app filling the frame.
- Show different sports, the menu bar, fantasy and injuries.
- The Mac is now the bigger source of new users, so this is the cheapest win.

**Fantasy custom product page:** use it as the landing page for social and Reddit links.

## 4. Ratings (code, for 3.6)

- The prompt only asks people who follow a team, which is about 55% of installs. Nobody else is ever asked.
- Add more happy moments:
  - a Live Activity that just ended,
  - a 5th game opened,
  - a fantasy week where the user's team scored well.
- Check that the Mac actually reaches the prompt.
- The "Rate Scoreline" row in Settings already exists.
- Apple forbids custom review prompts and asking "are you enjoying it?" first, so everything stays on the system prompt.

## 5. Fantasy outreach and the Mac

- **r/macapps:** the best fit, because developer posts are welcome with the right flair. Draft below.
- **r/iosapps** and **r/apple** (their weekly app thread).
- **r/fantasyfootball:** check the self-promotion rules first. Most fantasy subreddits only allow apps in their stickied threads.

**r/macapps draft:**
> **Scoreline: live scores in your menu bar, now with fantasy football** [Developer]
> I make Scoreline, a native Mac app for live sports. The menu bar shows live games and your teams at a glance, the window shows every league side by side, and any game opens in its own window. 3.5 adds live fantasy football (studs and stinkers each week, plus Sleeper/ESPN import), and an injury report for the NBA, NFL, NHL and MLB. Free, with a Pro tier for custom alerts and themes. Happy to take feature requests.

## 6. X (Twitter) and Mastodon

**One-off posts** around the 3.5 launch and the fantasy playoffs, each with a share-card image and a link to the fantasy product page.

**Automatic posts from data the server already has** (biggest long-term upside):
- **Sunday and Monday nights:** the week's fantasy booms and busts (top 5 / bottom 5 by points), as an image card.
- **Daily:** injury news for big names, using the same data as Spotlight and Siri.
- **Game days:** a "Tonight" card with that day's games for each league.
- Each post links to the app or the matching web page on sportscal.app.

**How to build it:**
- A server job that renders the share card and posts it.
- Mastodon's API is free and simple. X needs an API plan, so check current pricing before building that side.
- Start with posts that wait for your approval each day, then switch to fully automatic once the format works.

**Accounts:** use dedicated Scoreline accounts. Copy follows the in-app event rules: no team names in promoted copy. Player names in data posts are fine.

## What I need from you

1. OK to replace the promotional text now (section 1).
2. OK to submit the fantasy playoffs event once the tall image is captured, and the CFP Title Game draft (section 2).
3. Should the keyword and screenshot changes go into the 3.6 version the other session is preparing (section 3)?
4. Do Scoreline X and Mastodon accounts already exist, and should I build the automatic posting job?
