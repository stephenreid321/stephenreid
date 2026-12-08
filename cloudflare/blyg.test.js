// The tests of our changes to the blyg (blyg/local.js), with Node's own test runner (rake test:worker). They wrap a fake
// of Blygger's Worker, as its worker.js is downloaded, not committed, and needs Cloudflare's runtime
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { withLocalStyles, studioStylesheet } from './blyg/local.js'

const BLYGGER_CSS = '.topbar{background:var(--pencil)}'
const OURS = '.topbar { background: #1e2027; }'

// Blygger's Worker, answering the Studio's stylesheet, a 404 for it when asked to, and HTML for anything else
const blygger = {
  async fetch (request, env) {
    const { pathname, searchParams } = new URL(request.url)
    if (searchParams.has('missing')) return new Response('not found', { status: 404 })
    if (pathname === studioStylesheet(env.MOUNT)) {
      return new Response(BLYGGER_CSS, { headers: { 'content-type': 'text/css; charset=utf-8', 'content-length': String(BLYGGER_CSS.length), etag: '"blygger"', 'cache-control': 'no-cache' } })
    }
    return new Response('<!doctype html><title>blyg</title>', { headers: { 'content-type': 'text/html; charset=utf-8' } })
  },
  async scheduled () { return 'polled' }
}

const worker = withLocalStyles(blygger, OURS)
const get = (path, env = { MOUNT: '' }) => worker.fetch(new Request(`https://blyg.stephenreid.net${path}`), env, {})

test("adds our CSS after the Studio's own, with its headers but for its length and ETag", async () => {
  const response = await get('/studio/app.css')
  assert.equal(await response.text(), `${BLYGGER_CSS}\n${OURS}`)
  assert.equal(response.headers.get('content-type'), 'text/css; charset=utf-8')
  assert.equal(response.headers.get('cache-control'), 'no-cache')
  assert.equal(response.headers.get('content-length'), null)
  assert.equal(response.headers.get('etag'), null)
})

test('finds the Studio below a mount', async () => {
  assert.ok((await (await get('/blyg/studio/app.css', { MOUNT: '/blyg' })).text()).endsWith(OURS))
  assert.ok(!(await (await get('/studio/app.css', { MOUNT: '/blyg' })).text()).includes(OURS))
})

test('leaves every other response as Blygger made it', async () => {
  assert.equal(await (await get('/studio')).text(), '<!doctype html><title>blyg</title>')
  assert.equal(await (await get('/')).text(), '<!doctype html><title>blyg</title>')
  const missing = await get('/studio/app.css?missing')
  assert.equal(missing.status, 404)
  assert.equal(await missing.text(), 'not found')
})

test("keeps Blygger's other handlers, as its cron jobs need scheduled", async () => {
  assert.equal(await worker.scheduled(), 'polled')
})

test('the entry point wraps worker.js with local.css, and still exports PublicHtml, which wrangler.jsonc caches', () => {
  const index = readFileSync(new URL('./blyg/index.js', import.meta.url), 'utf8')
  const config = readFileSync(new URL('./blyg/wrangler.jsonc', import.meta.url), 'utf8')
  assert.match(config, /"main": "index\.js"/)
  assert.match(config, /"PublicHtml"/)
  assert.match(index, /export \{ PublicHtml, makeApp \}/)
  assert.match(index, /export default withLocalStyles\(blygger, css\)/)
  assert.match(index, /import css from '\.\/local\.css'/)
})
