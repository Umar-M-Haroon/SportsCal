# Localization (3.8)

Goal: reach European football fans and cricket fans. Branch `localization`.

## Locales

| Locale | App UI | Store listing draft (`SportsCal/fastlane/metadata/`) |
|---|---|---|
| English (en, source) | ✅ | en-US, en-GB (existing), en-AU, en-CA (new) |
| Spanish (es) | ✅ | es-MX (existing), es-ES (new) |
| French (fr) | ✅ | fr-FR |
| German (de) | ✅ | de-DE |
| Italian (it) | ✅ | it |
| Portuguese (pt-BR) | ✅ | pt-BR, pt-PT (pt-PT falls back to pt-BR in the app UI) |
| Dutch | — (English UI) | nl-NL |
| Hindi | — (English UI) | hi |

The store drafts have not been uploaded. When you push them, check the keywords
against the ASC field limits again and spot-check Apple's names for features
(Live Activities, Focus Filters) in each language.

## Coverage

| Catalog | Keys | Translatable | es | fr | de | it | pt-BR |
|---|---|---|---|---|---|---|---|
| Localizable.xcstrings | 1,791 | 1,703 | 100% | 100% | 100% | 100% | 100% |
| InfoPlist.xcstrings | 3 | 2 | 100% | 100% | 100% | 100% | 100% |

These are 100% of the strings the compiler extracts. 88 keys are format-only (`%@ · %@`,
`#%lld`, single letters, emoji) and are marked `shouldTranslate: false`. 29 model labels
were added by hand as `manual` keys. All translations were machine-drafted with a sports
glossary: plurals use catalog variations, and every value keeps the source's format
specifiers. A native speaker should review them before release, starting with the
paywall, onboarding and Settings.

What extraction cannot see is listed below. Roughly a further 5–10% of visible text is
still English: mostly fragments built by concatenation, enum rawValues, and debug or
alternate-theme screens. That doesn't count server data, which stays English by design.

Some keys still glue on an English plural "s" (`"\(n) game\(n == 1 ? "" : "s")"`),
for example in `EmptyStatePresets`, the F1 title-fight and gap ribbon, and
`PlayoffPictureWidget`. Those Strings are not wrapped in `String(localized:)` yet, so
they stay English. Fix them the way `"%lld stops"` / `"%lld fouls"` were fixed: one
plural key with catalog variations.

The catalog is `SportsCal/Shared/Localizable.xcstrings`. A single catalog is a
member of all four UI targets: the iOS/Mac app, SportsWidgetExtension, the Watch app and
the Watch widgets. Shared files compile into several targets, so each bundle carries the
same table. `SportsCal/Shared/InfoPlist.xcstrings` (app target only) localizes the
Calendar permission prompt and the local-network prompt (dev only).

## Intentionally left in English

- **Server and feed data**: team, player, league, venue and tournament names; ESPN/TSDB
  status text ("Final", "Halftime", "End of 3rd", "Delayed"); play-by-play and
  commentary; injury notes; and push notification bodies. Goal, score, clutch and custom
  alerts are all built on the server (`SportsCalAPI`), so a German user gets English
  pushes. Localizing pushes needs the device locale sent with the APNS registration,
  plus server-side templates. That is a 3.9 candidate.
- **SportsCalModel strings**: the package also builds on Linux for the server, so it has
  no catalog. A few of its labels are hand-added to the app catalog as `manual` keys and
  looked up through `String.appLocalized` (`DateFormatters.swift`): season phases, F1
  session names, soccer alert kinds and custom-alert play types. Other model text stays
  English. That includes `EventSession.shortName` ("Quali", "Sprint Q"), the
  `AlertPlayType.phrase` verbs and `Leagues.leagueName`, which is a proper noun anyway.
- **Siri / App Shortcuts phrases** (`SportsCalShortcuts.swift`). Each locale needs its
  own phrase set, and Apple validates them. Add an `AppShortcuts.xcstrings` once there
  is time to test them with Siri in each language.
- **Enum `rawValue` labels**, which are still verbatim: `WorldCupHubView` filter, the
  `RaceDetailView` tab picker, `SoccerMatchCentreView`/`SoccerPlayerView` result badges
  and the Settings durations picker. Each needs a `displayName` with
  `String(localized:)`. The rawValues are persisted or compared, so don't localize them
  directly.
- **Debug-only and theme-gated UI**: Diagnostics, the Debug* views, and the Modern/Ambient
  screens (Classic is the only theme users see). Their literals are still extracted
  where SwiftUI does it automatically, but nobody translated them on purpose.
- Some accessibility labels are built by string concatenation (e.g. ", serving" in the
  Live Activity). The fragments are localized, but the word order stays English.

## How strings become localizable here

- `Text("literal")`, `Button("…")`, `Label("…", systemImage:)`, `.navigationTitle("…")`
  and similar SwiftUI calls are extracted automatically.
- A `String` that ends up on screen must be created with `String(localized: "…")`. This
  covers computed `displayName`/`title`/`subtitle` properties, component arguments typed
  `String`, ternaries (`cond ? "A" : "B"` inside `Text(…)` resolves to `String`, not
  `LocalizedStringKey`), and notification content built in the app.
- Interpolated strings become format keys (`"\(n) games"` becomes `"%lld games"`). Give
  counted nouns plural variations in the catalog.
- Dates: use `DateFormatters.localized(template:)` or
  `setLocalizedDateFormatFromTemplate`, with `j` for the hour, so 24-hour locales never
  see AM/PM and German gets "Mo., 23. Dez.". Keep fixed `dateFormat` patterns for
  machine formats only (`yyyy-MM-dd` with `en_US_POSIX`).
- Never pass server data through `String(localized:)` or `appLocalized` expecting a
  translation.

## Adding a language

1. Add the code to `knownRegions` in `project.pbxproj`, or use Project ▸ Info ▸
   Localizations in Xcode.
2. Build once in Xcode so the catalog syncs (new keys appear as "New", removed ones as
   "Stale").
3. Translate `Localizable.xcstrings` and `InfoPlist.xcstrings`: in Xcode, or with
   `xcodebuild -exportLocalizations -scheme 'SportsCal (iOS)' -exportLanguage <code>`,
   then send the `.xcloc` to a translator and bring it back with
   `-importLocalizations`. Keep "Scoreline" and "Pro" as they are. Use native sports
   vocabulary: Soccer means fútbol/Fußball/calcio, while "Football" in this app means
   American football.
4. Add `SportsCal/fastlane/metadata/<asc-locale>/` with name (≤30), subtitle (≤30),
   keywords (≤100, comma-separated, no spaces, no words from the name or subtitle),
   promotional_text (≤170) and description.
5. Check the longest screens in that language. See the truncation list below.

## Screens likely to truncate (German is longest)

- Paywall (`SubscriptionSheet`): plan cards, the "BEST VALUE" badge, the CTA button.
- Tab bar and toolbar titles; sport chip filter; Browse section headers and pills.
- Live Activity / Dynamic Island compact labels (`LiveSportActivityWidget`) and small or
  rectangular widgets (`SportsWidget*View`, `TeamFixtureWidget`, `PlayoffPictureWidget`).
- Watch rows and detail (`WatchGameRow`, `WatchRaceDetailView`).
- Settings rows that carry a trailing value ("On"/"Off", durations).
- F1 gap ribbon and race status lines; soccer match-centre stat labels.
