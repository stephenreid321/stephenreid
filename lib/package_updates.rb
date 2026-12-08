require 'open3'

# Updates the dependencies to the newest release out of the cooldown (AGENTS.md's Dependencies), for the pull request
# package-updates.yml opens, and writes a Markdown summary of what it changed. For rake packages:update. Each section by
# name, as the workflow updates the actions in a job of their own:
#
# - gems: bundle lock --update, which keeps to the Gemfile's constraints and its source's cooldown. It installs nothing,
#   so no new gem's code runs
# - frontend: each package in config/frontend_package.json, once each file the site loads from it is at the new
#   version on jsDelivr (and is the package's own, not jsDelivr's minified copy), then hashes them
#   (FrontendIntegrity.update) and, for a new Bootstrap, compiles the stylesheets with it (Stylesheets.build)
# - npm: each exact pin in package.json and cloudflare/package.json to its newest release, then npm update --before a
#   week ago refreshes the lockfile, so the packages' own dependencies move too, as bundle lock --update moves gems'.
#   Only the lockfile (--package-lock-only), so no package is downloaded or its scripts run
# - actions: each action pinned to a commit (uses: owner/repo@sha # v1.2.3), to the commit of its newest release
#
# Ruby isn't updated (.ruby-version, which rvm on Stephen's Mac must install too), nor Dart Sass (lib/stylesheets.rb),
# the blyg (rake blyg:download) or the self-hosted runner: AGENTS.md says how. HOLD keeps a package on a major version
module PackageUpdates
  SECTIONS = %w[gems frontend npm actions].freeze
  # Packages kept on a major version, and why
  HOLD = {
    'iframe-resizer' => 4 # 5 and later are GPL-3.0, or a paid licence
  }.freeze
  # The folders whose package.json npm installs from: the linters' and Wrangler's
  NPM_DIRS = ['.', 'cloudflare'].freeze
  # An action pinned to a commit, with its release as a comment: uses: owner/repo(/path)@sha # v1.2.3
  ACTION_PIN = %r{(uses:\s*)([\w.-]+/[\w.-]+)([^@\s]*)@(\h{40})(\s*#\s*)(\S+)}

  class << self
    def root
      ROOT
    end

    # Updates these sections and adds their summary to the file summary names, or prints it. A new summary starts with
    # what it is
    def update(sections = SECTIONS, summary: nil)
      unknown = sections - SECTIONS
      raise "Unknown sections: #{unknown.join(', ')} (choose from #{SECTIONS.join(', ')})" if unknown.any?

      tables = {}
      tables['Gems'] = update_gems if sections.include?('gems')
      tables['Frontend (jsDelivr)'], skipped = update_frontend if sections.include?('frontend')
      tables['Linters and Wrangler (npm)'], moved = update_npm if sections.include?('npm')
      tables['GitHub Actions'] = update_actions if sections.include?('actions')

      text = summary_of(tables, skipped: skipped || [], moved: moved || 0, intro: !summary || !File.exist?(summary) || File.empty?(summary))
      summary ? File.write(summary, text, mode: 'a') : print(text)
    end

    # The newest of releases ({ version => release time }) out of the cooldown, newer than current, not a prerelease
    # and, if HOLD holds the package, on its major. Out of the cooldown is before the day Cooldown::DAYS days ago began
    # (UTC), as npm update --before reads it, so npm finds each pin it's given
    def newest(name, current, releases, now: Time.now)
      current = version(current) or return
      cutoff = Time.parse("#{Cooldown.before(today: now.utc.to_date)}T00:00:00Z")
      releases.filter_map do |release, released_at|
        v = version(release)
        next unless v && !v.prerelease? && v > current && released_at && Time.parse(released_at.to_s) < cutoff
        next if HOLD[name] && v.segments.first != HOLD[name]

        [release, v]
      end.max_by(&:last)&.first
    end

    # [name, from, to] of each gem bundle lock --update moved
    def update_gems
      log 'Gems'
      lockfile = File.join(root, 'Gemfile.lock')
      before = gem_versions(File.read(lockfile))
      run('bundle', 'lock', '--update')
      changes(before, gem_versions(File.read(lockfile)))
    end

    # [name, from, to] of each package moved, and [name, to, why] of each that couldn't be
    def update_frontend
      log 'Frontend'
      path = File.join(root, 'config', 'frontend_package.json')
      manifest = JSON.parse(File.read(path, encoding: 'UTF-8'))
      urls = cdn_urls
      updated = []
      skipped = []
      manifest['dependencies'].each do |name, current|
        to = newest(name, current, npm_release_times(name)) or next
        log "  #{name} #{current} -> #{to}"
        moved = urls.grep(%r{/npm/#{Regexp.escape(name)}@#{Regexp.escape(current)}/}).map { |url| url.sub("#{name}@#{current}/", "#{name}@#{to}/") }
        missing = moved.filter_map { |url| cdn_problem(url, "#{name}@#{to}/") }
        next skipped << [name, to, missing.join(', ')] if missing.any?

        urls = urls.map { |url| url.sub(%r{/npm/#{Regexp.escape(name)}@#{Regexp.escape(current)}/}, "/npm/#{name}@#{to}/") }
        manifest['dependencies'][name] = to
        updated << [name, current, to]
      end
      return [updated, skipped] if updated.empty?

      File.write(path, "#{JSON.pretty_generate(manifest)}\n")
      quietly { FrontendIntegrity.update(urls) }
      bootstrap = updated.assoc('bootstrap')
      quietly { Stylesheets.build(bootstrap: bootstrap.last) } if bootstrap
      [updated, skipped]
    end

    # [name, from, to] of each pin moved, and how many of the packages' own dependencies npm update moved
    def update_npm
      log 'npm'
      bumped = []
      moved = 0
      NPM_DIRS.each do |dir|
        path = File.join(root, dir, 'package.json')
        manifest = JSON.parse(File.read(path, encoding: 'UTF-8'))
        %w[dependencies devDependencies].each do |key|
          (manifest[key] || {}).each do |name, current|
            to = newest(name, current, npm_release_times(name)) or next
            log "  #{File.join(dir, 'package.json')}: #{name} #{current} -> #{to}"
            manifest[key][name] = to
            bumped << [name, current, to]
          end
        end
        File.write(path, "#{JSON.pretty_generate(manifest)}\n")

        lockfile = File.join(root, dir, 'package-lock.json')
        before = npm_versions(File.read(lockfile, encoding: 'UTF-8'))
        run('npm', 'update', '--package-lock-only', "--before=#{Cooldown.before}", '--ignore-scripts', '--no-audit', '--no-fund', chdir: File.join(root, dir))
        after = npm_versions(File.read(lockfile, encoding: 'UTF-8'))
        moved += (before.keys | after.keys).count { |package| before[package] != after[package] }
      end
      # Less the pins themselves, each once in its lockfile
      [bumped, moved - bumped.size]
    end

    # [action, from, to] of each action moved, in every workflow and composite action
    def update_actions
      log 'GitHub Actions'
      files = Dir[File.join(root, '.github/{workflows/*,actions/*/action}.{yml,yaml}')]
      pins = files.flat_map { |file| File.read(file, encoding: 'UTF-8').scan(ACTION_PIN) }
      updates = pins.group_by { |pin| pin[1] }.filter_map do |repo, its_pins|
        current = its_pins.map(&:last).min_by { |tag| version(tag) || Gem::Version.new('0') }
        releases = github("repos/#{repo}/releases?per_page=100").reject { |release| release['draft'] || release['prerelease'] }
        to = newest(repo, current, releases.to_h { |release| [release['tag_name'], release['published_at']] }) or next
        log "  #{repo} #{current} -> #{to}"
        [repo, current, to, github("repos/#{repo}/commits/#{to}")['sha']]
      end

      files.each do |file|
        content = File.read(file, encoding: 'UTF-8')
        updated = content.gsub(ACTION_PIN) do
          match = Regexp.last_match
          _, _, to, sha = updates.assoc(match[2])
          to ? "#{match[1]}#{match[2]}#{match[3]}@#{sha}#{match[5]}#{to}" : match[0]
        end
        File.write(file, updated) if updated != content
      end
      updates.map { |repo, from, to, _| [repo, from, to] }
    end

    # The Markdown for the pull request: a table of each section that changed, and what couldn't be
    def summary_of(tables, skipped: [], moved: 0, intro: true)
      lines = []
      if intro
        lines << 'Updates the dependencies to the newest releases out of the 7-day cooldown, from `rake packages:update` (`lib/package_updates.rb`).' << ''
        lines << 'Major versions can break things: check their changelogs. To keep a package on its major, add it to `HOLD` in `lib/package_updates.rb` (or, for a gem, give it a constraint in the Gemfile).' << ''
      end
      tables.each do |title, rows|
        next if rows.empty?

        lines << "### #{title}" << '' << '| | From | To |' << '| --- | --- | --- |'
        rows.each { |name, from, to| lines << "| #{name} | #{from} | #{to}#{' **(major)**' if from && to && major?(from, to)} |" }
        lines << ''
        lines << "npm update also moved #{moved} of their own dependencies in the lockfiles." << '' if title.include?('npm') && moved.positive?
      end
      if skipped.any?
        lines << '### Not updated' << ''
        skipped.each { |name, to, why| lines << "- #{name} #{to}: #{why}" }
        lines << ''
      end
      lines.empty? ? '' : "#{lines.join("\n")}\n"
    end

    # Every CDN file the site loads, at the versions it loads now
    def cdn_urls
      FRONTEND_CDN_URLS.call(root).uniq
    end

    private

    def version(string)
      string = string.to_s.delete_prefix('v')
      Gem::Version.new(string) if Gem::Version.correct?(string)
    end

    def major?(from, to)
      version(from)&.segments&.first != version(to)&.segments&.first
    end

    def changes(before, after)
      (before.keys | after.keys).filter_map { |name| [name, before[name], after[name]] if before[name] != after[name] }.sort_by(&:first)
    end

    def gem_versions(lockfile)
      Bundler::LockfileParser.new(lockfile).specs.to_h { |spec| [spec.name, spec.version.to_s] }
    end

    # Each package in a package-lock.json, by its path in node_modules (a package can be in it at more than one version)
    def npm_versions(lockfile)
      JSON.parse(lockfile)['packages'].select { |path, _| path.include?('node_modules/') }.transform_values { |spec| spec['version'] }
    end

    # When each version of an npm package was published
    def npm_release_times(name)
      registry = get_json("#{FrontendIntegrity::NPM_REGISTRY}#{name}")
      registry['time'].slice(*registry['versions'].keys)
    end

    # Why this file of the new version won't do, or nil if it will
    def cdn_problem(url, package_at)
      response = Faraday.get(url)
      file = url.split(package_at).last
      return "#{file} isn't in it" unless response.status == 200

      "#{file} is minified by jsDelivr, not the package's own" if response.body[0, 500].include?('Minified by jsDelivr')
    end

    def github(path)
      token = ENV['GITHUB_TOKEN'] || ENV.fetch('GH_TOKEN', nil)
      get_json("https://api.github.com/#{path}", { 'Accept' => 'application/vnd.github+json', 'Authorization' => ("Bearer #{token}" if token) }.compact)
    end

    def get_json(url, headers = {})
      response = Faraday.get(url, nil, { 'User-Agent' => 'stephenreid-site' }.merge(headers))
      raise "#{url}: #{response.status}" unless response.status == 200

      JSON.parse(response.body)
    end

    def run(*command, chdir: root)
      output, status = Open3.capture2e(*command, chdir: chdir)
      $stderr.print output
      raise "#{command.join(' ')} failed" unless status.success?
    end

    # What the tasks it calls print goes to stderr, with the progress, so stdout is only the summary
    def quietly
      stdout = $stdout
      $stdout = $stderr
      yield
    ensure
      $stdout = stdout
    end

    def log(message)
      warn message
    end
  end
end
