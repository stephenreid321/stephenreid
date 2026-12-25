This is a static site built with Jekyll and served by GitHub Pages. There's no server and no database.

- `site/` is Jekyll's source: pages, `_layouts`, `_includes` (the markdown the pages show is in `_includes/markdown`), `_data` (YAML) and the assets, which are served at the root (`/images`, `/javascripts`, `/stylesheets`)
- `site/_plugins/site.rb` hands the templates their data, adds the `cdn_tag` and `cdn_dependencies` Liquid tags, and makes the pages that have no template of their own: the courses' notes, the `.txt` exports and the redirects (`REDIRECTS`, plus `/books/<slug>` to Goodreads)
- `lib/` is plain Ruby, loaded by `config/boot.rb` for the rake tasks and the plugin. Templates can't run Ruby, so work anything out there (as `lib/iconomi_pages.rb` does for the ICONOMI pages) and hand the template the result. So too the rake tasks (`tasks/`): each is a line calling `lib/` (`Stylesheets.build`, `FrontendIntegrity.update`, `Blyg.post_from_readwise`), where its code is and is tested

`rake site:serve` serves the site at http://localhost:4000, rebuilding as files change; `rake site:build` builds it into `_site`.

What fetching shares is in `lib/`, set once: `Http` (a browser's headers, Host first, and its user agent), `Substack` (the publication's API, any newsletter's archive and pages, and one connection that retries as Substack needs), `Iconomi` (signed, throttled requests, retried), `Readwise.to_post` (what's to post to Bluesky, Semble and the blyg) and `Cooldown` (below). Retries are `faraday-retry`'s, configured where each client is, not hand-written loops.

## Data

- `data/*.csv` is the site's own data, committed: books, films, courses and speaking engagements. So is `data/iconomi/`, what's been decided by hand about ICONOMI's strategies and assets (`strategies.csv`: status; `assets.csv`: status, colour; `multipliers.csv`: the assets Metastrategy weights up or down, and by how much)
- `data/fetched/` is what the site shows from other sites, as JSON (`lib/fetched.rb`). It isn't committed: `rake data:fetch` fetches it (Substack and ICONOMI need their keys in the environment; `rake data:public` fetches what needs none), and `iconomi-fetch.yml` (`iconomi.json`) and `public-fetch.yml` (`places.json`, `courses.json`) fetch it every three hours on GitHub's runners, each into a cache of its own (`iconomi-`, `public-`), which `site.yml` restores to build from. Except Substack's: its Cloudflare turns away GitHub's runners, so `substack.yml` fetches `substack_notes.json` and `substack_posts.json` on a self-hosted runner on Stephen's Mac (`~/actions-runner-stephenreid`, label `mac`) and saves them to a cache of their own (`substack-`), which `site.yml` restores. Restoring it every three hours keeps GitHub from evicting it after a week unused; if it's gone, the site shows no notes or posts until `substack.yml` next runs. `rake data:substack` here fetches them for a local build
- `data/fetched/substack_surfacer.json` is the last 180 days' posts of every newsletter Stephen subscribes to on Substack, with their likes and free subscribers, and whether he's archived them in Readwise Reader (with `READWISE_ACCESS_TOKEN`), for `/substack/` (`lib/substack_surfacer.rb`, a port of `stephenreid321/substack_surfacer`). With `SUBSTACK_TOKEN` it reads his subscriptions signed in, so those hidden from his profile too; without it, those his profile shows. It's fetched on the same self-hosted runner, by `substack-surfacer.yml`, into a cache of its own (`surfacer-`), which `site.yml` restores. `rake data:substack_surfacer` fetches it here (in under a minute)
- `data/goodreads_library_export.csv` is Goodreads' library export, committed. Goodreads has no API for it any more, so `goodreads.yml` exports it weekly on the same self-hosted runner, as a signed-in browser would (`lib/goodreads.rb`), with the `GOODREADS_COOKIE` secret: the whole Cookie header of a request to goodreads.com from a browser signed in as Stephen. When Goodreads signs that session out, the workflow fails saying so: copy a fresh header into the secret. It then adds the cover of each book read that has none to `site/images/books` (`<book id>.jpg`, 480px wide, from the book's page on Goodreads) and commits them with the CSV; a cover it can't get, it skips, saying why, and tries again next week. Or run `rake data:goodreads` here with it in the environment and commit the CSV and the covers. Covers of books not yet read (those in `data/dandelion_books.csv`, say) are still added by hand
- `rake data:iconomi` fetches every strategy on ICONOMI, unlisted ones too. Its API lists only those it features (`/v1/strategies`), so the tickers come from its site's websocket as well (`Iconomi.strategy_tickers`, undocumented), and from `data/iconomi/strategies.csv`
- Metastrategy's number of assets is the `NUMBER_OF_ASSETS` Actions variable
- Dandelion (`symbiota-coop/dandelion`'s `lib/library.rb` and `app/helpers/library_helpers.rb`) reads `data/goodreads_library_export.csv`, `data/dandelion_books.csv` and `data/films.csv` from master, and their images from `site/images`, for its /books and /films. Keep those paths, or change Dandelion with them

## Workflows

Each is named in the Actions tab for what it does, as `Area: what it does` where it's about another site, so each area's sort together: Build (`site.yml`), Lint (`lint.yml`), Test (`test.yml`), Goodreads: export the library (`goodreads.yml`), ICONOMI: fetch (`iconomi-fetch.yml`), ICONOMI: rebalance Metastrategy (`iconomi-rebalance.yml`), ICONOMI: verify the new strategies and assets (`iconomi-verify.yml`), Places and courses: fetch (`public-fetch.yml`), Readwise: post to Bluesky, Semble and the blyg (`readwise.yml`), Update packages (`package-updates.yml`), Update packages, merge (`package-updates-merge.yml`), Substack: fetch notes and posts (`substack.yml`) and Substack: surface the newsletters' posts (`substack-surfacer.yml`). Quote such a name in the YAML, as its colon would otherwise break it. (Dependency Graph is GitHub's own, and can't be renamed.)

What they share is in composite actions in `.github/actions`, used as `$/.github/actions/<name>`, so it's set once:

- `setup-ruby`: Ruby at the version in `.ruby-version`, which the Gemfile reads too, with the gems. On GitHub's runners with `ruby/setup-ruby`; on the self-hosted runner on Stephen's Mac, rvm's Ruby of that version, so when you bump `.ruby-version`, `rvm install` it on the Mac too (and bump `ruby/setup-ruby` to a release that knows it)
- `fetched`: restores or saves a cache of `data/fetched` (`iconomi`, `public`, `substack`, `surfacer`). Each cache's files are named there, and only there, as a cache restores only with the paths it was saved with
- `rebuild-site`: runs `site.yml`
- `commit`: commits files as github-actions[bot], pushes, and runs a workflow, as a push with `GITHUB_TOKEN` runs none

- `site.yml` builds the site and deploys it to Pages, on each push to master and when a workflow that fetches data has saved or committed it. It fetches nothing itself, so it stays quick: it restores what `iconomi-fetch.yml`, `public-fetch.yml`, `substack.yml` and `substack-surfacer.yml` last saved to the Actions cache, builds, and deploys
- `iconomi-fetch.yml` fetches from ICONOMI (`rake data:iconomi`) into the `iconomi-` cache, keeps the issue about new ICONOMI strategies and assets, and rebuilds the site (every three hours)
- `public-fetch.yml` fetches the places and the courses' notes (`rake data:public`) into the `public-` cache, and rebuilds the site if they've changed (every three hours)
- `iconomi-rebalance.yml` rebalances Metastrategy on ICONOMI, what Heroku's scheduler did: Fridays at 17:00 Central European time, when the `ICONOMI_REBALANCE` variable is `true` (by hand, whatever it says)
- `iconomi-verify.yml` marks strategies and assets with no status as verified and commits that, as the old admin page's Verify did, then runs `iconomi-fetch.yml`, which closes the issue and rebuilds the site (by hand)
- `readwise.yml` posts the links archived in Readwise in the last week to Bluesky (`rake bluesky:post`), skipping those already there, adds them to Semble (`rake semble:post`, `lib/semble.rb`) as `network.cosmik.card` records on the same Bluesky account, which Semble reads from the firehose, skipping those already among its cards, and publishes them to the blyg (`rake blyg:post`), only those archived after the newest already on it, so none lands above a later one. Each is a job of its own (every three hours)
- `package-updates.yml` updates the dependencies to the newest releases out of the cooldown and opens a pull request (Dependencies) (each night)
- `package-updates-merge.yml` rebase-merges that pull request once `test.yml` and `lint.yml` pass on it, while the `PACKAGE_UPDATES_AUTO_MERGE` variable is `true` (Dependencies)
- `lint.yml` runs the linters (`script/lint`) on each push and pull request. It doesn't hold up a deploy: `site.yml` builds and deploys whatever it says
- `test.yml` runs the tests (`rake test`) on each push and pull request. Nor does it hold up a deploy
- None has a GitHub schedule (`on: schedule`), which GitHub treats as best-effort: when it's busy it starts runs hours late or not at all. A Cloudflare Worker (`cloudflare/worker.js`, its cron in `cloudflare/wrangler.jsonc`) starts each scheduled run on time with `workflow_dispatch`, by the clock in Stockholm: `substack.yml`, `substack-surfacer.yml`, `readwise.yml`, `iconomi-fetch.yml` and `public-fetch.yml` every three hours, `package-updates.yml` each night at 02:00, `goodreads.yml` on Mondays at 06:00, and `iconomi-rebalance.yml` on Fridays at 17:00 (with `scheduled`, so only while `ICONOMI_REBALANCE` is `true`). It wakes on the hour, and all that's due then starts together. To change when something runs, change `RUNS` in `worker.js` and deploy it from `cloudflare/`: `npm ci`, then `npx wrangler deploy`. It's on Stephen's own Cloudflare account (`account_id` in `wrangler.jsonc`), so Wrangler must be signed in to that (`npx wrangler login`; `npx wrangler whoami` says who it's signed in as). A `CLOUDFLARE_API_TOKEN` in the environment wins over that login, and the one in Stephen's shell is for another account, so its deploys fail with "Authentication error": deploy with `env -u CLOUDFLARE_API_TOKEN npx wrangler deploy`. Its `GITHUB_TOKEN` secret (`npx wrangler secret put GITHUB_TOKEN`) is a fine-grained token for this repo with Actions: Read and write. When it expires, nothing scheduled runs and the Worker's invocations fail in Cloudflare's dashboard: make a new one and put it in the secret

## The blyg

Stephen's blyg, at https://blyg.stephenreid.net/ (Blygger in the footer), is [Blygger Studio](https://github.com/blygger/blygger-studio), the reference client of the [Blygger protocol](https://github.com/blygger/blygger-spec): a Cloudflare Worker of its own, with a D1 database (`blyg-stephenreid`) and an R2 bucket (`blyg-stephenreid-media`), on Stephen's Cloudflare account. It isn't part of the Jekyll site: Stephen writes in its Studio (`/studio`), and it serves its public pages, feed and manifest itself.

It's installed from the release download, not from source, so there's nothing of Blygger's to merge. `cloudflare/blyg/wrangler.jsonc` is its deployment config and `cloudflare/blyg/release.json` the release, with its archive's hash. `rake blyg:download` (`lib/blygger_release.rb`) downloads that release, checks it against the release's `SHA256SUMS` and the pinned hash, and extracts `worker.js`, `migrations/` and `normalize-import-dates.mjs` into `cloudflare/blyg`, where they're ignored. Run Wrangler from `cloudflare/blyg`, where `npx wrangler` is `cloudflare/`'s, pinned (`npm ci` there first), and with `env -u CLOUDFLARE_API_TOKEN`, as above.

Our changes to it are kept apart from Blygger's `worker.js`, so an upgrade leaves them as they are: the Worker's entry point (`main`) is our `cloudflare/blyg/index.js`, which re-exports `worker.js` (`PublicHtml` too, which `wrangler.jsonc` caches) and wraps its `fetch` with `local.js`, which adds `local.css` after the Studio's own stylesheet (`/studio/app.css`), so its rules win over Blygger's of the same specificity (the top bar's colour, say), serves `local-icon.svg` as the Studio's icon, and adds a script after the Studio's own (`/studio/app.js`) that keeps it as the favicon, and the top bar's colour as the browser's `theme-color`, when the Studio sets them to the theme's accent. Change the Studio's look there, never in `worker.js`. If a release renames a class, its rule stops matching and the Studio looks as Blygger made it. `cloudflare/blyg.test.js` tests the wrapper, against a fake of Blygger's Worker

To upgrade it, to the newest release at least 7 days old (they come out several times a day): read the changelog's **Migrations:** lines since ours, `rake blyg:download VERSION=x.y.z` (which refuses a release under a week old and pins the new hash), then from `cloudflare/blyg`:

```bash
env -u CLOUDFLARE_API_TOKEN npx wrangler d1 migrations apply DB --remote
env -u CLOUDFLARE_API_TOKEN node normalize-import-dates.mjs --remote
env -u CLOUDFLARE_API_TOKEN npx wrangler deploy
```

and commit `release.json`. `rake blyg:post` publishes to it with its owner API, as `BLYG_ACCESS_TOKEN` (`lib/blyg.rb`), a token made in its Studio under More → Client access: REST API, with `owner:draft` and `owner:publish`. It expires after 30 days, and then `readwise.yml`'s blyg job fails: make a new one and put it in the secret (`gh secret set BLYG_ACCESS_TOKEN`) and `.env`. The Worker's secrets are `OWNER_PASSWORD`, the Studio's password, and `COOKIE_SECRET`, at least 32 random bytes (`env -u CLOUDFLARE_API_TOKEN npx wrangler secret put <name>`); AI keys are optional (see Blygger's README)

## Tests

`rake test` runs them all: the Ruby tests (`test/**/*_test.rb`, Minitest, in one process, in about a second) and the Cloudflare Workers' (`cloudflare/*.test.js`, Node's own test runner: the scheduler's and our changes to the blyg's). `rake test:<path>` runs one file, by its path in `test/` without `_test.rb` (`rake test:iconomi/strategy`); `bundle exec ruby -I test test/iconomi/strategy_test.rb -n /fee/` runs the tests in it whose names match.

- `test/test_config.rb` boots `lib/` and loads `test/setup`; helpers every test uses are in `test/helpers/test_helpers.rb`, and those the files on a subject share in a module of their own there (`IconomiHelpers`, `ReadwiseHelpers`). A test file is in a folder per area (`test/iconomi/`, `test/substack/`), with a class named for its area and subject (`IconomiStrategyTest`), as they all load into one process
- Tests reach nothing outside (`test/setup/outside_services.rb`): every Faraday request goes through Faraday's test adapter, which answers only what the test stubbed with `stub_http` and refuses anything else, and ICONOMI's websocket is refused unless the test fakes it with `stub_websocket`. faraday-retry's waits are recorded (`OutsideServices.retry_waits`), not slept. Stub what's outside (the HTTP), never what's under test, and make the fake able to say no: a 429, a 5xx, a refusal
- `with_fetched` runs a test with `data/fetched` holding what it gives and nothing else, and `fetched_after` returns what was written there; `with_env` sets environment variables for the block; `stub_websocket` fakes ICONOMI's websocket. Tests test `lib/`, not the rake tasks that call it
- `test/lint_test.rb` checks the rules here that no linter does: every CDN file has its hash and templates load them with `cdn_tag`, every version is exact and iframe-resizer is on 4, every disable says why, every file in `data/fetched` is in a cache that `site.yml` restores, and every one code reads is one it writes, code says whose today it means (`Time.zone.today`, Stockholm's, or `Time.now.utc.to_date`), never the machine's `Date.today`, this file names every workflow, none has a GitHub schedule, Dandelion's paths are where it reads them, each rake task is a line calling `lib/` and no test runs one, tests use the shared helpers and `refute`, and `script/lint` runs each linter and fails on an offense. `script/lint` runs it, as CI's lint job does, so `rake test` leaves it out; `rake test:lint` runs it alone
- Make sure a test can fail: break what it checks, in memory rather than in the file, and see it fail (`bundle exec ruby -I test -e "require './test/iconomi/strategy_test'; Strategy.prepend(Module.new { def calculate_score = 0 })"`)
- Never weaken a test to make it pass: if the code is wrong, fix the code

## Committing

Commit only the changes you made: stage your files by name rather than with `git add -A` or `git commit -a`.

`script/lint` runs our linters, each on the files of its kind: RuboCop (with rubocop-minitest), ESLint, Stylelint on the Sass (`stylelint.config.mjs`: only rules that catch mistakes, and no named colours outside the themes), zizmor and actionlint (`.github/actionlint.yaml`, with ShellCheck on each `run:` block) on `.github`, ShellCheck on `.githooks`, and `test/lint_test.rb`, the rules here that no linter checks, which runs whenever a file it reads changes. CI's lint job (`.github/workflows/lint.yml`) runs it too, so it is the one place their commands and flags are set: change a linter's flags or add a linter there, not in the workflow. Run it on the files you added or changed, and fix what it reports, and run the tests (`rake test`):

```bash
script/lint <files>
```

If a linter's config is among them (`.rubocop.yml`, `eslint.config.mjs`, `stylelint.config.mjs`, `.github/actionlint.yaml`, `package.json`), it runs that linter on everything, as CI does; `script/lint --all` runs them all, and `--only <linter>` just one. Run `npm ci` first if `node_modules` is missing, and install uv (https://docs.astral.sh/uv/) if `uvx` is: zizmor, actionlint and ShellCheck run with it, each at the version `script/lint` pins.

Disable a check only where its rule genuinely doesn't apply, and say why after the rule, as `test/lint_test.rb` checks: `# rubocop:disable Cop/Name -- reason`, `// eslint-disable-next-line rule -- reason`, `/* stylelint-disable-next-line rule -- reason */`, `# zizmor: ignore[audit] -- reason`, `# shellcheck disable=SC2086 # reason`. actionlint has no disable comments: add an `ignore` pattern to `.github/actionlint.yaml`, saying why.

The pre-commit hook (`.githooks/pre-commit`) runs `script/lint --staged`, which lints the staged version of each staged file. Git runs it once `core.hooksPath` is `.githooks`: run `git config core.hooksPath .githooks` once in each checkout. Never skip it with `--no-verify`.

## Stylesheets

The site has two themes, `dark` and `light` (`?stylesheet=light`), each `site/stylesheets/<theme>.scss`: the theme's Bootstrap variables, then `_settings.scss` (variables both share), Bootstrap, and `_core.scss` (styles both share). Style with Bootstrap variables where one exists, rather than overriding its classes. Never edit the compiled `dark.css` and `light.css`: change the Sass and run `rake stylesheets:build` (needs Node), which compiles both with Dart Sass and Bootstrap at the version in `config/frontend_package.json`, so the CSS and Bootstrap's JavaScript always match. Commit the compiled CSS with its source.

Markup uses Bootstrap 5: `data-bs-*` attributes, `ms-*`/`me-*`, `text-start`/`text-end`, `text-bg-*` badges and `visually-hidden`.

## Dependencies

Cooldown: never use a gem or JS package version released less than 7 days ago. This guards against supply-chain attacks on freshly published versions. What installs or pins a dependency (`lib/stylesheets.rb`, `lib/frontend_integrity.rb` and `lib/blygger_release.rb`, for the rake tasks) checks it with `Cooldown` (`lib/cooldown.rb`), so it's set once there. If a version that was just released can't be found, that's why: wait until it's a week old rather than removing or shortening the cooldown.

Each night `package-updates.yml` runs `rake packages:update` (`lib/package_updates.rb`), which updates the gems (`bundle lock --update`), the CDN files in `config/frontend_package.json` (with their hashes, and the stylesheets for a new Bootstrap), the exact pins in `package.json` and `cloudflare/package.json` (then `npm update --package-lock-only --before=<a week ago>`, which moves their own dependencies in the lockfiles) and the actions' pins to their newest releases out of the cooldown, and opens (or refreshes) a pull request from the `package-updates` branch, which runs the tests and linters. While the `PACKAGE_UPDATES_AUTO_MERGE` Actions variable is `true`, `package-updates-merge.yml` rebase-merges that pull request once all its checks pass, with nobody reviewing it, and the site deploys with it. It leaves one with a failing check, or with commits the nightly workflow didn't make, for someone to merge, and comments on it mentioning Stephen if a check or the merge fails, whatever the variable says; unset the variable, or set it to anything else, to merge them all by hand. To keep a package on a major version, add it to `HOLD` there (or give a gem a constraint in the Gemfile). It pushes with the `PACKAGE_UPDATES_TOKEN` secret, a fine-grained token for this repo with Contents, Pull requests and Workflows: Read and write; when it expires, its publish job fails: make a new one and put it in the secret. It leaves Ruby, Dart Sass, the blyg and the self-hosted runner to be updated by hand, as below

- `rake stylesheets:build` installs Bootstrap and Dart Sass with `npm install --before` set to 7 days ago, and pins Dart Sass's version
- Gems: the Gemfile's source has `cooldown: 7`, so Bundler (4 or later) enforces it
- GitHub Actions are pinned to a commit of a release at least 7 days old, with the release as a comment (zizmor's `unpinned-uses`). zizmor's own version is in `script/lint`, and uv's in `.github/workflows/lint.yml`
- The self-hosted runner on Stephen's Mac (`~/actions-runner-stephenreid`) is configured with `--disableupdate`, so it doesn't update itself to each release the day it's out. GitHub wants such a runner updated within 30 days of a new release, or it may stop sending it jobs: `substack.yml`'s runs then wait, and the site keeps the notes and posts last saved. So when a new release of `actions/runner` is out, update it by hand to the newest release at least 7 days old (`config.sh` registered it, and an update keeps that):

  ```bash
  V=2.338.2  # the release, at least 7 days old
  F=actions-runner-osx-arm64-$V.tar.gz
  cd ~/actions-runner-stephenreid
  curl -sSLo $F https://github.com/actions/runner/releases/download/v$V/$F
  # Compare with the osx-arm64 SHA in the release's notes before going on
  gh api repos/actions/runner/releases/tags/v$V --jq .body | grep -o '<!-- BEGIN SHA osx-arm64 -->[0-9a-f]*'
  shasum -a 256 $F
  ./svc.sh stop && tar xzf $F && rm $F && ./svc.sh start
  ./bin/Runner.Listener --version
  ```
- `cloudflare/package.json` is only Wrangler, pinned, installed from its `package-lock.json` (`npm ci`) like the root's. Its install scripts (esbuild's, workerd's) are left unapproved: `wrangler deploy` doesn't need them
- The root `package.json` is only linters (ESLint, `eslint.config.mjs`; Stylelint and postcss-scss, `stylelint.config.mjs`). It installs from `package-lock.json` (`npm ci`): pin exact versions, and when adding or bumping one run `npm install --before=<the date a week ago>` so its own dependencies are a week old too
- The packages the site loads from jsDelivr have their versions in `config/frontend_package.json`, and only there: nothing installs them, `config/frontend_dependencies.rb` reads them. `FRONTEND_DEPENDENCIES` there lists the packages every page loads and their files; a page that needs one of its own loads it with `{% cdn_tag 'package', 'path/file.js' %}`. Load a file the package ships: jsDelivr minifies a `.min` file a package lacks on the fly, and that output can change
- `cdn_tag` (`site/_plugins/site.rb`) writes the file's hash from `config/frontend_integrity.json` as its `integrity` attribute, so the browser refuses a file that's changed since we chose it. After adding or bumping a CDN file, run `rake frontend:integrity`, which hashes each file that has no hash yet and drops those nothing loads any more. It keeps the hashes it has rather than trusting the CDN again, and refuses a version of an npm package released less than 7 days ago
- iframe-resizer stays on 4 (4.4.5 is MIT): 5 and later are GPL-3.0, or a paid licence

Ruby gems:

@Gemfile

Frontend dependencies:

@config/frontend_dependencies.rb
@config/frontend_package.json
