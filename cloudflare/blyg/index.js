// The blyg's entry point (main in wrangler.jsonc): Blygger Studio's worker.js, as it comes in the release, with our
// changes to it (local.js, local.css, local-icon.svg), which rake blyg:download leaves as they are
import blygger, { PublicHtml, makeApp } from './worker.js'
import css from './local.css'
import icon from './local-icon.svg'
import { withLocalChanges } from './local.js'

// PublicHtml too, as wrangler.jsonc's exports gives it the cache for public pages
export { PublicHtml, makeApp }

// The theme-color is the top bar's background (local.css), as is the icon's
export default withLocalChanges(blygger, { css, icon, themeColor: '#1e2027' })
