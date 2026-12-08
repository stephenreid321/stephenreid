// The blyg's entry point (main in wrangler.jsonc): Blygger Studio's worker.js, as it comes in the release, with our
// changes to it (local.js, local.css), which rake blyg:download leaves as they are
import blygger, { PublicHtml, makeApp } from './worker.js'
import css from './local.css'
import { withLocalStyles } from './local.js'

// PublicHtml too, as wrangler.jsonc's exports gives it the cache for public pages
export { PublicHtml, makeApp }

export default withLocalStyles(blygger, css)
