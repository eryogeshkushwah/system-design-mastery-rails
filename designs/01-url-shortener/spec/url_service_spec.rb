# frozen_string_literal: true

require_relative "../url_service"

RSpec.describe Designs::URLShortenerDesign do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize
        @now = 0.0
      end

      def call
        @now
      end
    end
  end

  def make_service(routing: "ring", burst: 5, rate: 1.0, servers: 3)
    clock = fake_clock_class.new
    cluster = Designs::URLShortenerDesign::CacheCluster.new(
      Array.new(servers) { |n| "cache-#{n}" },
      100,
      routing: routing
    )
    service = Designs::URLShortenerDesign::URLService.new(
      cluster,
      RandomCodes.new(7, Random.new(1)),
      burst: burst,
      rate_per_second: rate,
      clock: clock
    )
    [service, clock]
  end

  describe "shorten and redirect" do
    it "redirects a short link to its URL" do
      service, = make_service
      code = service.shorten("alice", "https://example.com/a")
      expect(code.length).to eq(7)
      expect(service.redirect("bob", code)).to eq("https://example.com/a")
    end

    it "only allows http(s) links to be shortened" do
      service, = make_service
      expect { service.shorten("alice", "javascript:alert(1)") }.to raise_error(ArgumentError)
      expect(service.length).to eq(0)
    end

    it "serves the second redirect from the cache" do
      service, = make_service
      code = service.shorten("alice", "https://example.com/a")
      service.redirect("bob", code)
      service.redirect("bob", code)
      expect(service.database_reads).to eq(1)
    end

    it "treats an unknown code as a 404 and reads the database every time" do
      service, = make_service
      2.times do
        expect { service.redirect("bob", "nothere") }.to raise_error(KeyError)
      end
      expect(service.database_reads).to eq(2)
    end
  end

  describe "rate limiting" do
    it "refuses a burst past the limit with a retry delay" do
      service, = make_service(burst: 3, rate: 2.0)
      code = service.shorten("alice", "https://example.com/a") # alice's first token
      service.redirect("alice", code)
      service.redirect("alice", code)
      expect { service.redirect("alice", code) }.to raise_error(Designs::URLShortenerDesign::RateLimited) do |err|
        expect(err.retry_after).to be_within(1e-9).of(0.5)
      end
      expect(service.rejected).to eq(1)
    end

    it "never lets a refused request reach the database" do
      service, = make_service(burst: 1)
      expect { service.redirect("scraper", "guess01") }.to raise_error(KeyError)
      expect { service.redirect("scraper", "guess02") }.to raise_error(Designs::URLShortenerDesign::RateLimited)
      expect(service.database_reads).to eq(1)
    end

    it "isolates one client's flood from another client" do
      service, = make_service(burst: 1)
      code = service.shorten("alice", "https://example.com/a")
      expect { service.redirect("alice", code) }.to raise_error(Designs::URLShortenerDesign::RateLimited)
      expect(service.redirect("bob", code)).to eq("https://example.com/a")
    end

    it "refills tokens over time" do
      service, clock = make_service(burst: 1, rate: 1.0)
      code = service.shorten("alice", "https://example.com/a")
      clock.now += 1.0
      expect(service.redirect("alice", code)).to eq("https://example.com/a")
    end

    it "rejects invalid burst at creation" do
      [0, -3].each do |bad_burst|
        expect { make_service(burst: bad_burst) }.to raise_error(ArgumentError)
      end
    end

    it "rejects invalid rate at creation" do
      [0, -1.5].each do |bad_rate|
        expect { make_service(rate: bad_rate) }.to raise_error(ArgumentError)
      end
    end
  end

  describe Designs::URLShortenerDesign::CacheCluster do
    it "validates settings" do
      expect { described_class.new(["a"], 10, routing: "random") }.to raise_error(ArgumentError)
      expect { described_class.new([], 10) }.to raise_error(ArgumentError)
    end

    it "only moves codes to the new server on a hash ring" do
      # The property the design relies on (chapter 03): no code moves between old servers.
      cluster = described_class.new(%w[a b c d], 10, routing: "ring")
      codes = Array.new(2_000) { |n| "code#{n}" }
      before = codes.each_with_object({}) { |code, h| h[code] = cluster.server_for(code) }
      cluster.add_server("e")
      moved = codes.select { |code| cluster.server_for(code) != before[code] }
      expect(moved).not_to be_empty
      expect(moved).to all(satisfy { |code| cluster.server_for(code) == "e" })
    end

    it "moves codes between old servers too under hash % N" do
      cluster = described_class.new(%w[a b c d], 10, routing: "modulo")
      codes = Array.new(2_000) { |n| "code#{n}" }
      before = codes.each_with_object({}) { |code, h| h[code] = cluster.server_for(code) }
      cluster.add_server("e")
      between_old = codes.reject { |c| [before[c], "e"].include?(cluster.server_for(c)) }
      expect(between_old.length).to be > codes.length / 2
    end

    it "fails when adding a server twice and preserves its cache" do
      # Regression test for #28: the duplicate used to empty the server's cache first.
      cluster = described_class.new(%w[a b], 100, routing: "ring") # room for every code: no evictions
      codes = Array.new(20) { |n| "code#{n}" }
      codes.each { |code| cluster.put(code, "url") }
      expect { cluster.add_server("a") }.to raise_error(ArgumentError)
      expect(codes).to all(satisfy { |code| cluster.get(code) == "url" })
    end

    it "sends every lookup to exactly one server" do
      cluster = described_class.new(%w[a b c], 10, routing: "ring")
      30.times { |n| cluster.get("code#{n}") }
      expect(cluster.lookups_per_server.values.sum).to eq(30)
    end
  end
end
