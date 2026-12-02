require 'test_config'

class GoodreadsTest < ActiveSupport::TestCase
  BASE = 'https://www.goodreads.com'.freeze
  EXPORT = "#{BASE}/review_porter/export/#{Goodreads::USER_ID}".freeze
  CSV_BODY = "Book Id,Title,Author\n1,A book,Someone\n2,Another,Someone else\n".freeze

  COVER = 'https://m.media-amazon.com/images/S/compressed.photo.goodreads.com/books/1745049244i/10'.freeze

  # Exports, with site/images/books holding the covers of these books and no others. Returns what was printed, the
  # export written, and the covers written, by path
  def export(cookie: '"session=abc"', covers: [])
    written = nil
    covers_written = {}
    exist = File.method(:exist?)
    has_cover = ->(path) { path.start_with?(Goodreads::COVERS_DIR) ? covers.include?(File.basename(path, '.jpg')) : exist.call(path) }
    out = with_env('GOODREADS_COOKIE' => cookie) do
      File.stub(:write, ->(path, body) { written = [path, body] }) do
        File.stub(:binwrite, ->(path, body) { covers_written[path] = body }) do
          File.stub(:exist?, has_cover) do
            Goodreads.stub(:sleep, nil) { capture_io { Goodreads.fetch } }
          end
        end
      end
    end
    [out, written, covers_written]
  end

  # Goodreads answering an export of this CSV at once
  def stub_export(csv, &)
    stub_http do |stub|
      stub.get("#{BASE}/review/import") { [200, {}, '<meta name="csrf-token" content="tok">'] }
      stub.post(EXPORT) { [200, {}, ''] }
      stub.head("#{EXPORT}/goodreads_export.csv") { [200, {}, ''] }
      stub.get("#{EXPORT}/goodreads_export.csv") { [200, {}, csv.dup] }
      yield stub if block_given?
    end
  end

  def book_page(image)
    [200, {}, %(<meta property="og:image" content="#{image}"/>)]
  end

  test 'asks for a new export as the signed-in browser, waits until it is ready, and saves it' do
    heads = in_turn([404, {}, ''], [404, {}, ''], [200, {}, ''])
    started = nil
    stub_http do |stub|
      stub.get("#{BASE}/review/import") { [200, {}, '<meta name="csrf-token" content="tok">'] }
      stub.post(EXPORT) do |env|
        started = env.request_headers
        [200, {}, '']
      end
      stub.head("#{EXPORT}/goodreads_export.csv") { |env| heads.call(env) }
      stub.get("#{EXPORT}/goodreads_export.csv") { [200, {}, CSV_BODY.dup] }
    end

    (out,), (path, body) = export

    assert_equal "Goodreads: 2 books\n", out
    assert_equal Goodreads::EXPORT_PATH, path
    assert_equal CSV_BODY, body
    # The cookie as .env quotes it, without its quotes
    assert_equal ['tok', 'session=abc', Http::BROWSER_USER_AGENT], started.values_at('X-CSRF-Token', 'Cookie', 'User-Agent')
  end

  test 'says to copy a fresh cookie when Goodreads has signed the session out' do
    stub_http { |stub| stub.get("#{BASE}/review/import") { [302, { 'Location' => "#{BASE}/user/sign_in" }, ''] } }

    error = assert_raises(RuntimeError) { export }

    assert_match(/copy a fresh Cookie header into GOODREADS_COOKIE/, error.message)
  end

  test "refuses what isn't the library's CSV, rather than saving it over the last" do
    stub_http do |stub|
      stub.get("#{BASE}/review/import") { [200, {}, '<meta name="csrf-token" content="tok">'] }
      stub.post(EXPORT) { [200, {}, ''] }
      stub.head("#{EXPORT}/goodreads_export.csv") { [200, {}, ''] }
      stub.get("#{EXPORT}/goodreads_export.csv") { [200, {}, '<html>Sign in</html>'] }
    end

    assert_match(/isn't the library CSV/, assert_raises(RuntimeError) { export }.message)
  end

  test 'needs GOODREADS_COOKIE' do
    assert_match(/Set GOODREADS_COOKIE/, assert_raises(RuntimeError) { export(cookie: '') }.message)
  end

  test 'adds the cover of each book read that has none, as wide as the site shows it, and only those' do
    csv = "Book Id,Title,Author,Exclusive Shelf\n10,Shroud,,read\n11,Exit Party,,to-read\n12,Covered,,read\n"
    # Asking for 11's or 12's page would be refused, failing the test
    stub_export(csv) do |stub|
      stub.get("#{BASE}/book/show/10") { book_page("#{COVER}.jpg") }
      stub.get("#{COVER}._SX480_.jpg") { [200, { 'Content-Type' => 'image/jpeg' }, 'jpeg'] }
    end

    (out,), _, covers = export(covers: %w[12])

    assert_equal({ "#{Goodreads::COVERS_DIR}/10.jpg" => 'jpeg' }, covers)
    assert_match(/added the cover of Shroud/, out)
  end

  test "skips a cover it can't add, saying why, and still saves the export" do
    csv = "Book Id,Title,Author,Exclusive Shelf\n10,Shroud,,read\n13,No cover,,read\n"
    stub_export(csv) do |stub|
      stub.get("#{BASE}/book/show/10") { book_page("#{COVER}.jpg") }
      stub.get("#{COVER}._SX480_.jpg") { [503, {}, ''] }
      stub.get("#{BASE}/book/show/13") { book_page('https://s.gr-assets.com/assets/nophoto/book/111x148.png') }
    end

    (out,), (_, body), covers = export

    assert_equal csv, body
    assert_empty covers
    assert_match(/no cover for Shroud \(10\): it didn't download: 503/, out)
    assert_match(/no cover for No cover \(13\): it has none on Goodreads/, out)
  end
end
