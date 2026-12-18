import { defineConfig } from 'vite'
import { serverControlPlugin } from './server-plugin'

// `npm run dev` talks to a local Vapor server on :8080.
// `npm run prod` points the same dashboard at production: ADMIN_TARGET is the
// prod API and SPORTSCAL_ADMIN_KEY (from ~/.config/sportscal/ops.env) is added
// to every proxied request here, in the local Node process, so the key never
// reaches the browser. /admin is 404'd publicly by Caddy on purpose.
const target = process.env.ADMIN_TARGET ?? 'http://localhost:8080'
const adminKey = process.env.SPORTSCAL_ADMIN_KEY
const remote = target.startsWith('https://')

const keyed = {
  target,
  changeOrigin: true,
  secure: true,
  headers: remote && adminKey ? { 'X-Admin-API-Key': adminKey } : undefined,
}

export default defineConfig({
  plugins: remote ? [] : [serverControlPlugin()],
  define: { __ADMIN_REMOTE__: JSON.stringify(remote) },
  server: {
    port: 3000,
    host: '127.0.0.1',
    proxy: {
      '/v2025': keyed,
      '/api/admin': keyed,
      '/ws': {
        target: target.replace(/^http/, 'ws'),
        ws: true,
        changeOrigin: true,
        headers: keyed.headers,
      },
    },
  },
  base: '/admin/',
  build: {
    outDir: '../SportsCalAPI/SportsCalServer/Public/admin',
    emptyOutDir: true,
  },
})
