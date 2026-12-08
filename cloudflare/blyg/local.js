// What we change in Blygger Studio, kept apart from its worker.js, which rake blyg:download replaces with each release.
// index.js wraps Blygger's Worker with withLocalStyles, so an upgrade leaves our changes as they are

// The Studio's stylesheet, below the mount (MOUNT, "" at the subdomain's root). Our CSS goes after Blygger's, so a rule of
// ours wins over one of its own with the same specificity
export const studioStylesheet = (mount = '') => `${mount}/studio/app.css`

// Blygger's Worker (its default export), with css after the Studio's stylesheet. Everything else it answers as it was
export function withLocalStyles (blygger, css) {
  return {
    ...blygger,
    async fetch (request, env, ctx) {
      const response = await blygger.fetch(request, env, ctx)
      if (!response.ok || new URL(request.url).pathname !== studioStylesheet(env.MOUNT)) return response

      // Its length and ETag were Blygger's stylesheet's alone
      const headers = new Headers(response.headers)
      headers.delete('content-length')
      headers.delete('etag')
      return new Response(`${await response.text()}\n${css}`, { status: response.status, statusText: response.statusText, headers })
    }
  }
}
