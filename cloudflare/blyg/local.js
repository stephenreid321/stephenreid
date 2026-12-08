// What we change in Blygger Studio, kept apart from its worker.js, which rake blyg:download replaces with each release.
// index.js wraps Blygger's Worker with withLocalChanges, so an upgrade leaves our changes as they are

// The Studio, below the mount (MOUNT, "" at the subdomain's root)
export const studioPath = (mount = '') => `${mount}/studio`

// Run in the browser, after the Studio's own script, which sets the favicon (link rel="icon") and the theme-color to
// the theme's accent whenever it applies a theme: put ours back each time it does. Sent as its source, so it uses
// only what a browser has
export function keepIcon (icon, themeColor) {
  const { document, MutationObserver } = globalThis
  const href = `data:image/svg+xml,${encodeURIComponent(icon)}`
  const keep = () => {
    const link = document.querySelector('link[rel="icon"]')
    if (link && link.getAttribute('href') !== href) {
      link.type = 'image/svg+xml'
      link.href = href
    }
    const meta = document.querySelector('meta[name="theme-color"]')
    if (meta && meta.getAttribute('content') !== themeColor) meta.setAttribute('content', themeColor)
  }
  new MutationObserver(keep).observe(document.head, { subtree: true, childList: true, attributes: true, attributeFilter: ['href', 'content'] })
  keep()
}

// Blygger's Worker (its default export), with our changes to the Studio: css after its stylesheet, so a rule of ours
// wins over one of its own with the same specificity; icon (an SVG) as its favicon, and themeColor as the browser's
// colour for it. Everything else it answers as it was
export function withLocalChanges (blygger, { css, icon, themeColor }) {
  const add = {
    '/app.css': `\n${css}`,
    '/app.js': `\n;(${keepIcon})(${JSON.stringify(icon)}, ${JSON.stringify(themeColor)});\n`
  }
  return {
    ...blygger,
    async fetch (request, env, ctx) {
      const response = await blygger.fetch(request, env, ctx)
      const path = new URL(request.url).pathname
      const studio = studioPath(env.MOUNT)
      if (!response.ok || !path.startsWith(`${studio}/`)) return response

      const file = path.slice(studio.length)
      if (file !== '/icon.svg' && !(file in add)) return response
      const body = file === '/icon.svg' ? icon : `${await response.text()}${add[file]}`

      // Its length and ETag were Blygger's file's alone
      const headers = new Headers(response.headers)
      headers.delete('content-length')
      headers.delete('etag')
      return new Response(body, { status: response.status, statusText: response.statusText, headers })
    }
  }
}
