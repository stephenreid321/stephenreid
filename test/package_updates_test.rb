require 'test_config'

# lib/package_updates.rb (rake packages:update, package-updates.yml): the dependencies, updated to the newest releases
# out of the cooldown
class PackageUpdatesTest < ActiveSupport::TestCase
  REGISTRY = FrontendIntegrity::NPM_REGISTRY
  CDN = 'https://cdn.jsdelivr.net/npm'.freeze

  # Runs the block with the repo a temporary folder holding these files, by path
  def in_root(files)
    Dir.mktmpdir do |root|
      files.each do |path, content|
        FileUtils.mkdir_p(File.dirname(File.join(root, path)))
        File.write(File.join(root, path), content)
      end
      PackageUpdates.stub(:root, root) { yield root }
    end
  end

  # npm's registry: each package's versions, by how many days ago each was published
  def registry(packages)
    packages.to_h do |name, versions|
      times = versions.transform_values { |days| days.days.ago.utc.iso8601 }
      ["#{REGISTRY}#{name}", json('versions' => times.transform_values { {} }, 'time' => times.merge('created' => 1.year.ago.utc.iso8601))]
    end
  end

  # What a command run would leave behind: the block gets the command and its folder, and the commands are kept
  def fake_run(commands, &effect)
    lambda do |*command, chdir: nil|
      commands << [command, chdir]
      effect&.call(command, chdir)
    end
  end

  # What the block returns, with what it prints kept out of the test's output
  def quietly
    result = nil
    capture_io { result = yield }
    result
  end

  def lockfile(gems)
    "GEM\n  remote: https://rubygems.org/\n  specs:\n#{gems.map { |name, v| "    #{name} (#{v})\n" }.join}\nPLATFORMS\n  ruby\n\n" \
      "DEPENDENCIES\n#{gems.keys.map { |name| "  #{name}\n" }.join}"
  end

  def npm_lockfile(packages)
    JSON.pretty_generate('lockfileVersion' => 3, 'packages' => { '' => {} }.merge(packages.to_h { |name, v| ["node_modules/#{name}", { 'version' => v }] }))
  end

  test 'picks the newest release out of the cooldown, newer than the current, and on the major HOLD keeps it to' do
    releases = { '1.0.0' => 60.days.ago, '1.2.0' => 20.days.ago, '1.3.0-beta.1' => 10.days.ago, '1.4.0' => 3.days.ago, 'v2.0.0' => 8.days.ago }

    assert_equal 'v2.0.0', PackageUpdates.newest('pkg', '1.0.0', releases)
    assert_equal '1.2.0', PackageUpdates.newest('pkg', '1.0.0', releases.except('v2.0.0'))
    assert_nil PackageUpdates.newest('pkg', '1.2.0', releases.except('v2.0.0'))
    assert_nil PackageUpdates.newest('pkg', '^1.0.0', releases), 'only an exact pin is moved'
    assert_equal '4.5.0', PackageUpdates.newest('iframe-resizer', '4.4.5', { '4.5.0' => 30.days.ago, '5.0.0' => 30.days.ago })
    # As npm update --before reads it: before the day 7 days ago began, in UTC
    now = Time.utc(2026, 12, 8, 18)

    assert_equal '1.1.0', PackageUpdates.newest('pkg', '1.0.0', { '1.1.0' => Time.utc(2026, 11, 30, 23, 59), '1.2.0' => Time.utc(2026, 12, 1, 0, 1) }, now: now)
  end

  test 'moves the gems with bundle lock --update, and says which moved' do
    commands = []
    in_root('Gemfile.lock' => lockfile('rake' => '13.0.0', 'csv' => '3.3.0', 'gone' => '1.0.0')) do |root|
      run = fake_run(commands) { File.write(File.join(root, 'Gemfile.lock'), lockfile('rake' => '13.1.0', 'csv' => '3.3.0', 'new' => '0.1.0')) }
      rows = PackageUpdates.stub(:run, run) { quietly { PackageUpdates.update_gems } }

      assert_equal [['gone', '1.0.0', nil], ['new', nil, '0.1.0'], ['rake', '13.0.0', '13.1.0']], rows
    end

    assert_equal [%w[bundle lock --update]], commands.map(&:first)
  end

  test "moves each npm pin to its newest release out of the cooldown, then the lockfiles' other packages, installing nothing" do
    commands = []
    stub_http { |stub| registry('eslint' => { '10.14.0' => 60, '10.15.0' => 10, '10.16.0' => 2 }, 'wrangler' => { '4.160.0' => 30 }).each { |url, answer| stub.get(url) { answer } } }
    files = { 'package.json' => JSON.generate('devDependencies' => { 'eslint' => '10.14.0' }),
              'package-lock.json' => npm_lockfile('eslint' => '10.14.0', 'acorn' => '8.0.0', 'nested/node_modules/acorn' => '7.0.0'),
              'cloudflare/package.json' => JSON.generate('devDependencies' => { 'wrangler' => '4.160.0' }),
              'cloudflare/package-lock.json' => npm_lockfile('wrangler' => '4.160.0') }
    in_root(files) do |root|
      run = fake_run(commands) do |_, dir|
        next unless dir == File.join(root, '.')

        File.write(File.join(dir, 'package-lock.json'), npm_lockfile('eslint' => '10.15.0', 'acorn' => '8.1.0', 'nested/node_modules/acorn' => '7.0.0'))
      end
      rows, moved = PackageUpdates.stub(:run, run) { quietly { PackageUpdates.update_npm } }

      assert_equal [%w[eslint 10.14.0 10.15.0]], rows
      assert_equal 1, moved
      assert_equal({ 'devDependencies' => { 'eslint' => '10.15.0' } }, JSON.parse(File.read(File.join(root, 'package.json'))))
      assert_equal({ 'devDependencies' => { 'wrangler' => '4.160.0' } }, JSON.parse(File.read(File.join(root, 'cloudflare/package.json'))))
    end

    assert_equal(2, commands.count { |command, _| command.take(2) == %w[npm update] })
    commands.map(&:first).each do |command|
      ['--package-lock-only', "--before=#{Cooldown.before}", '--ignore-scripts'].each { |flag| assert_includes command, flag }
    end
  end

  test "moves each CDN package whose files are on jsDelivr at the new version, hashes them, and skips one whose aren't" do
    urls = ["#{CDN}/chart.js@4.6.1/dist/chart.umd.min.js", "#{CDN}/jquery@4.0.0/dist/jquery.min.js", "#{CDN}/iframe-resizer@4.4.5/js/iframeResizer.min.js",
            "#{CDN}/masonry-layout@4.2.2/dist/masonry.pkgd.min.js", 'https://example.com/widget.js']
    stub_http do |stub|
      registry('chart.js' => { '4.6.1' => 90, '4.7.0' => 30, '4.8.0' => 2 }, 'jquery' => { '4.0.0' => 90, '4.1.0' => 30 },
               'iframe-resizer' => { '4.4.5' => 90, '5.0.0' => 30 }, 'masonry-layout' => { '4.2.2' => 90, '4.3.0' => 30 }).each { |url, answer| stub.get(url) { answer } }
      stub.get("#{CDN}/chart.js@4.7.0/dist/chart.umd.min.js") { [200, {}, 'chart'] }
      stub.get("#{CDN}/jquery@4.1.0/dist/jquery.min.js") { [404, {}, ''] }
      stub.get("#{CDN}/masonry-layout@4.3.0/dist/masonry.pkgd.min.js") { [200, {}, "/**\n * Minified by jsDelivr using Terser.\n */\nmasonry"] }
    end
    hashed = nil
    manifest = { 'chart.js' => '4.6.1', 'iframe-resizer' => '4.4.5', 'jquery' => '4.0.0', 'masonry-layout' => '4.2.2' }
    in_root('config/frontend_package.json' => JSON.generate('dependencies' => manifest)) do |root|
      updated, skipped = PackageUpdates.stub(:cdn_urls, urls) do
        FrontendIntegrity.stub(:update, ->(new_urls) { hashed = new_urls }) { quietly { PackageUpdates.update_frontend } }
      end

      assert_equal [['chart.js', '4.6.1', '4.7.0']], updated
      assert_equal [['jquery', '4.1.0', "dist/jquery.min.js isn't in it"], ['masonry-layout', '4.3.0', "dist/masonry.pkgd.min.js is minified by jsDelivr, not the package's own"]], skipped
      assert_equal manifest.merge('chart.js' => '4.7.0'), JSON.parse(File.read(File.join(root, 'config/frontend_package.json')))['dependencies']
    end

    assert_equal ["#{CDN}/chart.js@4.7.0/dist/chart.umd.min.js"] + urls.drop(1), hashed
  end

  test 'compiles the stylesheets with a new Bootstrap, and only then' do
    url = "#{CDN}/bootstrap@5.3.8/dist/js/bootstrap.bundle.min.js"
    stub_http do |stub|
      registry('bootstrap' => { '5.3.8' => 90, '5.3.9' => 30 }).each { |registry_url, answer| stub.get(registry_url) { answer } }
      stub.get("#{CDN}/bootstrap@5.3.9/dist/js/bootstrap.bundle.min.js") { [200, {}, 'bootstrap'] }
    end
    built = []
    in_root('config/frontend_package.json' => JSON.generate('dependencies' => { 'bootstrap' => '5.3.8' })) do
      PackageUpdates.stub(:cdn_urls, [url]) do
        FrontendIntegrity.stub(:update, nil) do
          Stylesheets.stub(:build, ->(bootstrap:) { built << bootstrap }) { capture_io { PackageUpdates.update_frontend } }
        end
      end
    end

    assert_equal ['5.3.9'], built
  end

  test "moves each action's pin, in every workflow and composite action, to its newest release's commit" do
    old_sha = 'a' * 40
    new_sha = 'b' * 40
    stub_http do |stub|
      stub.get('https://api.github.com/repos/actions/checkout/releases?per_page=100') do
        json([{ 'tag_name' => 'v7.1.0', 'published_at' => 20.days.ago.utc.iso8601 }, { 'tag_name' => 'v8.0.0', 'published_at' => 1.day.ago.utc.iso8601 },
              { 'tag_name' => 'v7.2.0', 'published_at' => 10.days.ago.utc.iso8601, 'prerelease' => true }])
      end
      stub.get('https://api.github.com/repos/actions/checkout/commits/v7.1.0') { json('sha' => new_sha) }
      stub.get('https://api.github.com/repos/actions/cache/releases?per_page=100') { json([{ 'tag_name' => 'v6.1.0', 'published_at' => 60.days.ago.utc.iso8601 }]) }
    end
    files = { '.github/workflows/a.yml' => "steps:\n- uses: actions/checkout@#{old_sha} # v7.0.1\n- uses: $/.github/actions/x\n",
              '.github/actions/x/action.yml' => "steps:\n- uses: actions/checkout@#{old_sha} # v7.0.0\n- uses: actions/cache/restore@#{old_sha} # v6.1.0\n" }
    in_root(files) do |root|
      rows = quietly { PackageUpdates.update_actions }

      assert_equal [%w[actions/checkout v7.0.0 v7.1.0]], rows
      assert_equal "steps:\n- uses: actions/checkout@#{new_sha} # v7.1.0\n- uses: $/.github/actions/x\n", File.read(File.join(root, '.github/workflows/a.yml'))
      assert_equal "steps:\n- uses: actions/checkout@#{new_sha} # v7.1.0\n- uses: actions/cache/restore@#{old_sha} # v6.1.0\n", File.read(File.join(root, '.github/actions/x/action.yml'))
    end
  end

  test 'sums up each section that changed for the pull request, marking major versions, and what it skipped' do
    summary = PackageUpdates.summary_of({ 'Gems' => [%w[rake 13.0.0 14.0.0], ['csv', nil, '3.3.0']], 'Frontend (jsDelivr)' => [], 'Linters and Wrangler (npm)' => [%w[eslint 10.14.0 10.15.0]] },
                                        skipped: [['jquery', '4.1.0', "dist/jquery.min.js isn't in it"]], moved: 3, intro: false)

    assert_equal <<~MARKDOWN, summary
      ### Gems

      | | From | To |
      | --- | --- | --- |
      | rake | 13.0.0 | 14.0.0 **(major)** |
      | csv |  | 3.3.0 |

      ### Linters and Wrangler (npm)

      | | From | To |
      | --- | --- | --- |
      | eslint | 10.14.0 | 10.15.0 |

      npm update also moved 3 of their own dependencies in the lockfiles.

      ### Not updated

      - jquery 4.1.0: dist/jquery.min.js isn't in it

    MARKDOWN
    assert_match(/\AUpdates the dependencies/, PackageUpdates.summary_of({}, intro: true))
  end

  test 'adds to a summary, saying what it is only when it starts one, and refuses a section it has not' do
    Dir.mktmpdir do |dir|
      summary = File.join(dir, 'summary.md')
      PackageUpdates.stub(:update_actions, [%w[actions/checkout v7.0.0 v7.1.0]]) do
        2.times { PackageUpdates.update(%w[actions], summary: summary) }
      end

      assert_equal 1, File.read(summary).scan('Updates the dependencies').size
      assert_equal 2, File.read(summary).scan('| actions/checkout | v7.0.0 | v7.1.0 |').size
    end

    error = assert_raises(RuntimeError) { PackageUpdates.update(%w[gems ruby]) }

    assert_match(/Unknown sections: ruby/, error.message)
  end
end
