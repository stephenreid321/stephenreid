# Stephen's library export from Goodreads, into data/goodreads_library_export.csv. Goodreads has no API for it any more,
# so this does what its Export Library button does (https://www.goodreads.com/review/import), signed in with the Cookie
# header of a signed-in browser (GOODREADS_COOKIE): asks for a new export, waits for it, and downloads it. Then it adds
# the cover of each book read that has none yet to site/images/books, from the book's page, which needs no signing in
module Goodreads
  BASE_URL = 'https://www.goodreads.com'.freeze
  USER_ID = '55629816'.freeze
  EXPORT_PATH = "#{ROOT}/data/goodreads_library_export.csv".freeze
  # How long to wait for Goodreads to make the export, and how often to look
  WAIT = 5.minutes
  POLL = 5.seconds
  COVERS_DIR = "#{ROOT}/site/images/books".freeze
  # The widest the site shows a cover. Goodreads keeps them on Amazon's image server, which resizes one when its URL
  # asks (._SX480_ before .jpg), so it comes this wide rather than as large as it was uploaded
  COVER_WIDTH = 480

  # A cover that couldn't be added, as the book has none on Goodreads or it didn't download
  class CoverError < StandardError; end

  class << self
    def fetch
      csv = export
      File.write(EXPORT_PATH, csv)
      books = CSV.parse(csv, headers: true)
      puts "Goodreads: #{books.count} books"
      add_covers(books)
    end

    private

    # The cover of each book read that has none in site/images/books. One that can't be added is skipped, saying why,
    # so the export is still committed, and tried again next time
    def add_covers(books)
      books.each do |book|
        path = "#{COVERS_DIR}/#{book['Book Id']}.jpg"
        next unless book['Exclusive Shelf'] == 'read' && !File.exist?(path)

        File.binwrite(path, cover(book['Book Id']))
        puts "Goodreads: added the cover of #{book['Title']}"
      rescue CoverError, Faraday::Error => e
        puts "Goodreads: no cover for #{book['Title']} (#{book['Book Id']}): #{e.message}"
      end
    end

    # The cover of the book, COVER_WIDTH wide, as a JPEG, from the og:image of its page
    def cover(book_id)
      page = Faraday.get("#{BASE_URL}/book/show/#{book_id}", nil, Http.browser_headers(BASE_URL))
      raise CoverError, "its page didn't load: #{page.status}" unless page.success?

      url = Nokogiri::HTML(page.body).at('meta[property="og:image"]')&.[]('content')
      # Without a cover, it's Goodreads' picture of no cover
      raise CoverError, "it has none on Goodreads: #{url.inspect}" unless url&.match?(%r{/compressed\.photo\.goodreads\.com/.+\.jpg\z})

      image = Faraday.get(url.sub(/\.jpg\z/, "._SX#{COVER_WIDTH}_.jpg"))
      raise CoverError, "it didn't download: #{image.status}" unless image.success? && image.headers['Content-Type'] == 'image/jpeg'

      image.body
    end

    def export
      http = client
      http.headers['X-CSRF-Token'] = csrf_token(http)
      response = http.post("/review_porter/export/#{USER_ID}")
      raise "Goodreads didn't start the export: #{response.status}" unless response.success?

      # Goodreads drops the last export once asked for a new one, so the file is there again when the new one's ready
      deadline = WAIT.from_now
      until http.head(csv_path).success?
        raise "Goodreads' export wasn't ready after #{WAIT.inspect}" if Time.now > deadline

        sleep POLL
      end

      response = http.get(csv_path)
      raise "Goodreads' export didn't download: #{response.status}" unless response.success?

      csv = response.body.force_encoding('UTF-8')
      raise "Goodreads' export isn't the library CSV: #{csv[0, 100].inspect}" unless csv.start_with?('Book Id,Title,Author')

      csv
    end

    def csv_path
      "/review_porter/export/#{USER_ID}/goodreads_export.csv"
    end

    # The import page's CSRF token, which the export's POST needs. Signed out, Goodreads sends the page to sign in instead
    def csrf_token(http)
      response = http.get('/review/import')
      raise 'Goodreads signed us out: copy a fresh Cookie header into GOODREADS_COOKIE' unless response.success?

      Nokogiri::HTML(response.body).at('meta[name="csrf-token"]')&.[]('content') or
        raise "Goodreads' import page has no CSRF token"
    end

    def client
      raise 'Set GOODREADS_COOKIE to the Cookie header of a signed-in browser' if ENV['GOODREADS_COOKIE'].blank?

      Faraday.new(BASE_URL) do |conn|
        # As .env quotes it, if it's been copied from there with its quotes
        conn.headers['Cookie'] = ENV['GOODREADS_COOKIE'].strip.delete_prefix('"').delete_suffix('"')
        conn.headers['User-Agent'] = Http::BROWSER_USER_AGENT
        conn.headers['X-Requested-With'] = 'XMLHttpRequest'
      end
    end
  end
end
