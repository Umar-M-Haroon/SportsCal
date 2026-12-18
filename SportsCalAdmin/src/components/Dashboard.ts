import { HealthMonitor } from './HealthMonitor'
import { LiveGames } from './LiveGames'
import { LiveSources } from './LiveSources'
import { LeagueExplorer } from './LeagueExplorer'
import { DataGaps } from './DataGaps'
import { RedisViewer } from './RedisViewer'
import { TeamsExplorer } from './TeamsExplorer'
import { DebugTools } from './DebugTools'
import { ServerControl } from './ServerControl'
import { Logs } from './Logs'
import { Parity } from './Parity'
import { WorldCupStatus } from './WorldCupStatus'
import { MonetizationFunnel } from './MonetizationFunnel'

declare const __ADMIN_REMOTE__: boolean

/** Tabs that only make sense against a local dev server: they drive the local
 *  Vapor process (Server, Logs), compare local to prod (Parity), or fire debug
 *  pushes (Debug Tools), which against production would reach real devices. */
const LOCAL_ONLY_VIEWS = ['debug', 'server', 'logs', 'parity']

export class Dashboard {
  private currentView: string = ''
  private components: Map<string, any> = new Map()
  private mainContent: HTMLElement

  constructor() {
    this.mainContent = document.getElementById('main-content')!

    // Initialize components
    this.components.set('health', new HealthMonitor())
    this.components.set('live', new LiveGames())
    this.components.set('live-sources', new LiveSources())
    this.components.set('leagues', new LeagueExplorer())
    this.components.set('gaps', new DataGaps())
    this.components.set('redis', new RedisViewer())
    this.components.set('teams', new TeamsExplorer())
    this.components.set('debug', new DebugTools())
    this.components.set('server', new ServerControl())
    this.components.set('logs', new Logs())
    this.components.set('parity', new Parity())
    this.components.set('worldcup', new WorldCupStatus())
    this.components.set('funnel', new MonetizationFunnel())

    const remote = typeof __ADMIN_REMOTE__ !== 'undefined' && __ADMIN_REMOTE__
    if (remote) {
      for (const view of LOCAL_ONLY_VIEWS) {
        this.components.delete(view)
        document.querySelector(`.nav-btn[data-view="${view}"]`)?.remove()
      }
      const badge = document.createElement('span')
      badge.textContent = 'PRODUCTION'
      badge.style.cssText = 'margin-left:12px;padding:2px 8px;border-radius:6px;background:#c0392b;color:#fff;font-size:12px;font-weight:700;letter-spacing:.05em'
      document.querySelector('header h1, h1')?.appendChild(badge)
      document.title = 'PROD · ' + document.title
    }

    this.setupNavigation()
    this.showView(remote ? 'funnel' : 'health')
  }

  private setupNavigation() {
    const navButtons = document.querySelectorAll('.nav-btn')

    navButtons.forEach(button => {
      button.addEventListener('click', (e) => {
        const view = (e.target as HTMLElement).dataset.view
        if (view) {
          this.showView(view)
        }
      })
    })
  }

  private showView(view: string) {
    if (this.currentView === view) return

    // Update active nav button
    document.querySelectorAll('.nav-btn').forEach(btn => {
      if (btn instanceof HTMLElement) {
        btn.classList.toggle('active', btn.dataset.view === view)
      }
    })

    // Stop current component
    const currentComponent = this.components.get(this.currentView)
    if (currentComponent?.stop) {
      currentComponent.stop()
    }

    // Show new component
    this.currentView = view
    const component = this.components.get(view)

    if (component) {
      this.mainContent.innerHTML = ''
      component.render(this.mainContent)
    }
  }
}
