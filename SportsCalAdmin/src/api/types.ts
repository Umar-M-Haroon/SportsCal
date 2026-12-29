// TypeScript types mirroring Swift models

export interface Game {
  idLiveScore?: string
  idEvent?: string
  idLeague?: string
  idHomeTeam?: string
  idAwayTeam?: string
  strHomeTeam: string
  strAwayTeam: string
  strHomeTeamBadge?: string
  strAwayTeamBadge?: string
  intHomeScore?: string
  intAwayScore?: string
  strStatus?: string
  strProgress?: string
  strTimestamp?: string
  lastPlay?: string
  isCompleted?: boolean
  isoDate?: string
  strSport?: string
  strLeague?: string
  aggregateScore?: string
  legDisplay?: string
}

export interface LiveEvent {
  events: Game[]
}

export interface LiveScore {
  nba?: LiveEvent
  mlb?: LiveEvent
  soccer?: LiveEvent
  nfl?: LiveEvent
  /** College football (idLeague 102) — split out of `nfl` on the wire. */
  ncaaf?: LiveEvent
  nhl?: LiveEvent
  golf?: LiveEvent
  tennis?: LiveEvent
  racing?: LiveEvent
  /** Racing series other than F1 (NASCAR, IndyCar, IMSA, WEC) — split out of `racing` on the wire. */
  motorsport?: LiveEvent
  /** Cricket — ESPN-only, its own key on the wire (older apps never see it). */
  cricket?: LiveEvent
}

export interface Team {
  idTeam?: string
  strTeam?: string
  strTeamShort?: string
  strAlternate?: string
  strTeamBadge?: string
}

export enum Leagues {
  English_Premier_League = 4328,
  English_League_Championship = 4329,
  German_Bundesliga = 4331,
  Serie_A = 4332,
  Ligue_1 = 4334,
  La_Liga = 4335,
  Eredivisie = 4337,
  MLS = 4346,
  Liga_MX = 4350,
  A_League = 4356,
  FIFA_World_Cup = 4429,
  UEFA_Champions_League = 4480,
  UEFA_Europa_League = 4481,
  FA_Cup = 4482,
  Copa_del_Rey = 4483,
  Coupe_De_France = 4484,
  DFB_Pokal = 4485,
  UEFA_Nations_League = 4490,
  Copa_America = 4499,
  UEFA_Conference_League = 5071,
  Womens_World_Cup = 4565,
  NFL = 4391,
  NBA = 4387,
  NHL = 4380,
  MLB = 4424,
  PGA = 4425,
  ATP = 4464,
  WTA = 4517,
  Formula1 = 4370,
  NASCARCup = 4393,
  IndyCar = 4373,
  IMSA = 4488,
  WEC = 4413,
  CricketTests = 4844,
  CricketODIs = 4801,
  CricketT20Is = 4979,
  WomensCricketInternationals = 8201,
  IPL = 4460,
  BigBash = 4461,
  PSL = 5067,
  SA20 = 5532,
  TheHundred = 5177,
  CPL = 5176,
  MLC = 5401,
  ILT20 = 5490,
  WBBL = 8202,
  TheHundredWomen = 5668,
  SheffieldShield = 5530,
  CountyChampionship = 4458
}

export const CricketLeagues: ReadonlySet<number> = new Set([
  Leagues.CricketTests, Leagues.CricketODIs, Leagues.CricketT20Is, Leagues.WomensCricketInternationals,
  Leagues.IPL, Leagues.BigBash, Leagues.PSL, Leagues.SA20, Leagues.TheHundred, Leagues.CPL, Leagues.MLC,
  Leagues.ILT20, Leagues.WBBL, Leagues.TheHundredWomen, Leagues.SheffieldShield, Leagues.CountyChampionship
])

export const LeagueNames: Record<Leagues, string> = {
  [Leagues.English_Premier_League]: 'English Premier League',
  [Leagues.English_League_Championship]: 'English Championship',
  [Leagues.German_Bundesliga]: 'Bundesliga',
  [Leagues.Serie_A]: 'Serie A',
  [Leagues.Ligue_1]: 'Ligue 1',
  [Leagues.La_Liga]: 'La Liga',
  [Leagues.Eredivisie]: 'Eredivisie',
  [Leagues.MLS]: 'MLS',
  [Leagues.Liga_MX]: 'Liga MX',
  [Leagues.A_League]: 'A-League',
  [Leagues.FIFA_World_Cup]: 'FIFA World Cup',
  [Leagues.UEFA_Champions_League]: 'UEFA Champions League',
  [Leagues.UEFA_Europa_League]: 'UEFA Europa League',
  [Leagues.FA_Cup]: 'FA Cup',
  [Leagues.Copa_del_Rey]: 'Copa Del Rey',
  [Leagues.Coupe_De_France]: 'Coupe De France',
  [Leagues.DFB_Pokal]: 'DFB Pokal',
  [Leagues.UEFA_Nations_League]: 'UEFA Nations League',
  [Leagues.Copa_America]: 'Copa America',
  [Leagues.UEFA_Conference_League]: 'UEFA Conference League',
  [Leagues.NFL]: 'NFL',
  [Leagues.MLB]: 'MLB',
  [Leagues.NHL]: 'NHL',
  [Leagues.NBA]: 'NBA',
  [Leagues.Womens_World_Cup]: "FIFA Women's World Cup",
  [Leagues.PGA]: 'PGA Tour',
  [Leagues.ATP]: 'ATP Tour',
  [Leagues.WTA]: 'WTA Tour',
  [Leagues.Formula1]: 'Formula 1',
  [Leagues.NASCARCup]: 'NASCAR Cup Series',
  [Leagues.IndyCar]: 'IndyCar Series',
  [Leagues.IMSA]: 'IMSA WeatherTech',
  [Leagues.WEC]: 'FIA WEC',
  [Leagues.CricketTests]: 'Test Cricket',
  [Leagues.CricketODIs]: 'One-Day Internationals',
  [Leagues.CricketT20Is]: 'T20 Internationals',
  [Leagues.WomensCricketInternationals]: "Women's Internationals",
  [Leagues.IPL]: 'Indian Premier League',
  [Leagues.BigBash]: 'Big Bash League',
  [Leagues.PSL]: 'Pakistan Super League',
  [Leagues.SA20]: 'SA20',
  [Leagues.TheHundred]: 'The Hundred',
  [Leagues.CPL]: 'Caribbean Premier League',
  [Leagues.MLC]: 'Major League Cricket',
  [Leagues.ILT20]: 'ILT20',
  [Leagues.WBBL]: "Women's Big Bash League",
  [Leagues.TheHundredWomen]: 'The Hundred (Women)',
  [Leagues.SheffieldShield]: 'Sheffield Shield',
  [Leagues.CountyChampionship]: 'County Championship'
}

// Admin-specific types

export interface RedisHealth {
  connected: boolean
  keyCount?: number
  memory?: string
}

export interface JobStatus {
  name: string
  schedule: string
  /** ISO-8601 time of the job's last recorded success (JobHeartbeat). */
  lastRun?: string
  /** 'ok' | 'stale' | 'unknown' (no heartbeat yet) | 'untracked' (job records none) */
  status: string
  /** Staleness budget in seconds; absent for untracked jobs. */
  maxAgeSeconds?: number
}

export interface HealthResponse {
  status: string
  redis: RedisHealth
  jobs: JobStatus[]
  timestamp: string
}

export interface RedisKeyInfo {
  key: string
  type: string
  size?: number
  ttl?: number
}

export interface RedisKeysResponse {
  keys: RedisKeyInfo[]
  total: number
}

export interface RedisKeyContentResponse {
  key: string
  type: string
  value: string
  ttl?: number
}

export interface LeagueAnalysis {
  league: string
  leagueId: number
  sport: string
  totalGames: number
  gamesWithoutBadges: number
  gamesWithoutScores: number
  gamesWithoutTimestamps: number
  completeness: number
}

export interface GapSummary {
  totalLeagues: number
  totalGames: number
  overallCompleteness: number
  leaguesWithIssues: number
}

export interface DataGapsResponse {
  leagues: LeagueAnalysis[]
  summary: GapSummary
  timestamp: string
}

export interface LeagueStatsResponse {
  league: string
  leagueId: number
  sport: string
  totalGames: number
  liveGames: number
  completedGames: number
  upcomingGames: number
  teams: string[]
}

export interface InvalidateResponse {
  success: boolean
  message: string
}

export interface RefreshResponse {
  success: boolean
  message: string
  keysRefreshed: string[]
}

export interface TriggerJobResponse {
  success: boolean
  message: string
  jobName: string
}

export interface ForceRefreshResponse {
  success: boolean
  message: string
  keysCleared: string[]
  gamesLoaded: Record<string, number>
}

export type SportType = 'basketball' | 'soccer' | 'hockey' | 'football' | 'baseball' | 'golf' | 'tennis' | 'racing' | 'cricket'

// /api/admin/telemetry — mirrors AdminController.TelemetryResponse.
export interface ActiveUserCounts {
  dau: number
  wau: number
  mau: number
}

export interface ActiveUsers {
  /** App users: every platform except the Apple Watch (it has its own install ID). */
  total: ActiveUserCounts
  /** Every platform, `watchos` included. */
  byPlatform: Record<string, ActiveUserCounts>
  /** epochDay → app DAU over the requested window */
  daily: Record<string, number>
  /** epochDay → Apple Watch DAU over the requested window. Absent on older servers. */
  watchDaily?: Record<string, number>
}

export interface TelemetryResponse {
  /** Legacy key shape: server events + pre-channel client events. event → day → count */
  counters: Record<string, Record<string, number>>
  /** channel → event → day → count */
  channels: Record<string, Record<string, Record<string, number>>>
  /** channel → event → "field=value" → day → count */
  dimensions: Record<string, Record<string, Record<string, Record<string, number>>>>
  /** channel (+ "all") → active users from app_active HLLs */
  activeUsers: Record<string, ActiveUsers>
  /** channel (+ "all") → event → unique installs over windowDays */
  uniqueInstalls: Record<string, Record<string, number>>
  /** channel (+ "all") → weekly install cohorts, newest first. Absent on older servers. */
  retention?: Record<string, RetentionWeek[]>
  /** channel (+ "all", never "unknown") → install weeks split by team pick (`seg`), newest first. Absent on older servers. */
  segmentRetention?: Record<string, SegmentRetentionWeek[]>
  /** channel (+ "all") → seg → app_active depth. Absent on older servers. */
  segmentActivity?: Record<string, Record<string, SegmentActivity>>
  /** seg values in display order ("team", "league") */
  segments?: string[]
  /** Install-once activation events in funnel order (counts live in uniqueInstalls). */
  activationFunnel?: string[]
  /** channel (+ "all") → feature → unique installs that opened it (trailing 7 / 30 days). Absent on older servers. */
  featureReach?: Record<string, Record<string, FeatureReach>>
  /** feature_opened features in display order */
  reachFeatures?: string[]
  windowDays: number
  today: number
}

export interface FeatureReach {
  d7: number
  d30: number
}

/** One Monday-aligned install week of the retention table. */
export interface RetentionWeek {
  /** epochDay of the week's Monday */
  weekStart: number
  installs: number
  /** "d1" | "d7" | "d14" | "d30" → installs active exactly N days after install; a mark no day has reached is absent */
  retained: Record<string, number>
  /** same keys → true once every install day in the week has passed day N */
  complete: Record<string, boolean>
}

/** One install week split by `seg` (follows a team / leagues only, at ping time). */
export interface SegmentRetentionWeek {
  weekStart: number
  /** seg → that segment's cohort + day-N counts */
  segments: Record<string, RetentionWeek>
  /** installs in at least one segment cohort (union) */
  segmented: number
  /** installs in both cohorts (changed segment, e.g. followed a team after day 0) */
  both: number
}

export interface ActiveDays {
  /** unique installs active at least once in the window */
  installs: number
  /** sum of daily uniques: install-days of use */
  activeDays: number
}

/** app_active depth for one segment; week/month are the last 7 / 28 complete UTC days. */
export interface SegmentActivity {
  /** epochDay → DAU with this seg over windowDays */
  daily: Record<string, number>
  week: ActiveDays
  month: ActiveDays
}
