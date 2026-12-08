// The tests of our changes to the blyg (blyg/local.js), with Node's own test runner (rake test:worker). They wrap a fake
// of Blygger's Worker, as its worker.js is downloaded, not committed, and needs Cloudflare's runtime
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { runInNewContext } from 'node:vm'
import { withLocalChanges, studioPath } from './blyg/local.js'

const BLYGGER = {
  '/app.css': ['.topbar{background:var(--pencil)}', 'text/css; charset=utf-8'],
  '/app.js': ['"use strict";(()=>{window.started=true})();', 'text/javascript; charset=utf-8'],
  '/icon.svg': ['<svg>blygger</svg>', 'image/svg+xml']
}
const CSS = '.topbar { background: #1e2027; }'
const ICON = '<svg>ours</svg>'
const THEME_COLOR = '#1e2027'

// Blygger's Worker, answering the Studio's files, a 404 when asked to, and HTML for anything else
const blygger = {
  async fetch (request, env) {
    const { pathname, searchParams } = new URL(request.url)
    if (searchParams.has('missing')) return new Response('not found', { status: 404 })
    const file = BLYGGER[pathname.slice(studioPath(env.MOUNT).length)]
    if (file && pathname.startsWith(studioPath(env.MOUNT))) {
      return new Response(file[0], { headers: { 'content-type': file[1], 'content-length': String(file[0].length), etag: '"blygger"', 'cache-control': 'no-cache' } })
    }
    return new Response('<!doctype html><title>blyg</title>', { headers: { 'content-type': 'text/html; charset=utf-8' } })
  },
  async scheduled () { return 'polled' }
}

const worker = withLocalChanges(blygger, { css: CSS, icon: ICON, themeColor: THEME_COLOR })
const get = (path, env = { MOUNT: '' }) => worker.fetch(new Request(`https://blyg.stephenreid.net${path}`), env, {})

// The Studio's page, as far as the script sees it: its favicon and theme-color, and an observer of their changes
function page () {
  const observers = []
  const link = { type: 'image/svg+xml', href: '/studio/icon.svg', getAttribute (name) { return this[name] } }
  const meta = { content: '#b16dc6', getAttribute (name) { return this[name] }, setAttribute (name, value) { this[name] = value } }
  const document = { head: {}, querySelector: (selector) => ({ 'link[rel="icon"]': link, 'meta[name="theme-color"]': meta })[selector] }
  class MutationObserver {
    constructor (callback) { observers.push(callback) }
    observe (target, options) { assert.equal(target, document.head); assert.ok(options.subtree) }
  }
  // Blygger's script applying a theme: the favicon and theme-color in its accent, then the observers told
  const applyTheme = () => {
    link.href = 'data:image/svg+xml,accent'
    meta.setAttribute('content', '#b16dc6')
    observers.forEach((callback) => callback([]))
  }
  return { context: { document, MutationObserver, window: {}, encodeURIComponent }, link, meta, applyTheme }
}

test("adds our CSS after the Studio's own, with its headers but for its length and ETag", async () => {
  const response = await get('/studio/app.css')
  assert.equal(await response.text(), `${BLYGGER['/app.css'][0]}\n${CSS}`)
  assert.equal(response.headers.get('content-type'), 'text/css; charset=utf-8')
  assert.equal(response.headers.get('cache-control'), 'no-cache')
  assert.equal(response.headers.get('content-length'), null)
  assert.equal(response.headers.get('etag'), null)
})

test('serves our icon as the Studio\'s', async () => {
  const response = await get('/studio/icon.svg')
  assert.equal(await response.text(), ICON)
  assert.equal(response.headers.get('content-type'), 'image/svg+xml')
  assert.equal(response.headers.get('etag'), null)
})

test("after the Studio's script, keeps our favicon and theme-color each time it sets its own", async () => {
  const script = await (await get('/studio/app.js')).text()
  assert.ok(script.startsWith(BLYGGER['/app.js'][0]))

  const { context, link, meta, applyTheme } = page()
  runInNewContext(script, context)
  assert.ok(context.window.started)
  const ours = `data:image/svg+xml,${encodeURIComponent(ICON)}`
  assert.equal(link.href, ours)
  assert.equal(meta.content, THEME_COLOR)

  applyTheme()
  assert.equal(link.href, ours)
  assert.equal(meta.content, THEME_COLOR)
})

test('finds the Studio below a mount', async () => {
  assert.ok((await (await get('/blyg/studio/app.css', { MOUNT: '/blyg' })).text()).endsWith(CSS))
  assert.equal(await (await get('/blyg/studio/icon.svg', { MOUNT: '/blyg' })).text(), ICON)
  assert.ok(!(await (await get('/studio/app.css', { MOUNT: '/blyg' })).text()).includes(CSS))
})

test('leaves every other response as Blygger made it', async () => {
  assert.equal(await (await get('/studio')).text(), '<!doctype html><title>blyg</title>')
  assert.equal(await (await get('/')).text(), '<!doctype html><title>blyg</title>')
  assert.equal(await (await get('/app.css')).text(), '<!doctype html><title>blyg</title>')
  const missing = await get('/studio/app.css?missing')
  assert.equal(missing.status, 404)
  assert.equal(await missing.text(), 'not found')
})

test("keeps Blygger's other handlers, as its cron jobs need scheduled", async () => {
  assert.equal(await worker.scheduled(), 'polled')
})

test('the entry point wraps worker.js with our files, and still exports PublicHtml, which wrangler.jsonc caches', () => {
  const index = readFileSync(new URL('./blyg/index.js', import.meta.url), 'utf8')
  const config = readFileSync(new URL('./blyg/wrangler.jsonc', import.meta.url), 'utf8')
  assert.match(config, /"main": "index\.js"/)
  assert.match(config, /"PublicHtml"/)
  assert.match(index, /export \{ PublicHtml, makeApp \}/)
  assert.match(index, /export default withLocalChanges\(blygger, \{ css, icon, themeColor: '#[0-9a-f]{6}' \}\)/)
  assert.match(index, /import css from '\.\/local\.css'/)
  assert.match(index, /import icon from '\.\/local-icon\.svg'/)
})
