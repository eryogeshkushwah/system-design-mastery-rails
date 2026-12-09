# frozen_string_literal: true

# Specs for url_shortener.rb.

require_relative "../url_shortener"

RSpec.describe URLShortener do
  describe "base62 encoding and decoding" do
    it "handles known values" do
      expect(described_class.encode_base62(0)).to eq("0")
      expect(described_class.encode_base62(61)).to eq("Z")
      expect(described_class.encode_base62(62)).to eq("10")
    end

    it "round-trips many numbers" do
      rng = Random.new(1)
      numbers = [0, 1, 61, 62, 3843, 3844] + Array.new(500) { rng.rand(10**15) }
      numbers.each do |number|
        expect(described_class.decode_base62(described_class.encode_base62(number))).to eq(number)
      end
    end

    it "raises ArgumentError on invalid input" do
      expect { described_class.encode_base62(-1) }.to raise_error(ArgumentError)
      expect { described_class.decode_base62("ab-c") }.to raise_error(ArgumentError)
    end

    it "raises ArgumentError on empty base62 code" do
      expect { described_class.decode_base62("") }.to raise_error(ArgumentError, /cannot be empty/)
    end
  end

  describe "shortening and resolving" do
    it "resolves a short code back to its URL" do
      shortener = described_class.new(SequentialCodes.new)
      code = shortener.shorten("https://example.com/page")
      expect(shortener.resolve(code)).to eq("https://example.com/page")
    end

    it "raises KeyError for an unknown code" do
      expect { described_class.new(SequentialCodes.new).resolve("nope") }.to raise_error(KeyError)
    end

    it "refuses non-http(s) URLs" do
      shortener = described_class.new(SequentialCodes.new)
      ["javascript:alert(1)", "data:text/html,hi", "ftp://x", ""].each do |url|
        expect { shortener.shorten(url) }.to raise_error(ArgumentError)
      end
    end

    it "generates sequential codes in order without repeating" do
      shortener = described_class.new(SequentialCodes.new)
      codes = Array.new(200) { |n| shortener.shorten("https://e.com/#{n}") }
      expect(codes.first(3)).to eq(%w[1 2 3])
      expect(codes.uniq.length).to eq(200)
    end

    it "generates fixed-length random codes without repeating" do
      shortener = described_class.new(RandomCodes.new(7, Random.new(3)))
      codes = Array.new(2000) { |n| shortener.shorten("https://e.com/#{n}") }
      expect(codes).to all(satisfy { |c| c.length == 7 })
      expect(codes.uniq.length).to eq(2000)
    end

    it "retries on collision instead of overwriting" do
      # A 1-character code space has 62 slots: filling all of them forces collisions.
      codes = RandomCodes.new(1, Random.new(5))
      shortener = described_class.new(codes)
      urls = (0...62).each_with_object({}) do |n, h|
        url = "https://e.com/#{n}"
        h[shortener.shorten(url)] = url
      end
      expect(urls.size).to eq(62)
      expect(codes.collisions).to be > 0
      urls.each do |code, url|
        expect(shortener.resolve(code)).to eq(url)
      end
    end

    it "raises IndexError when the code space is full" do
      shortener = described_class.new(RandomCodes.new(1, Random.new(1)))
      62.times { |i| shortener.shorten("https://example.com/#{i}") }
      expect do
        shortener.shorten("https://example.com/62")
      end.to raise_error(IndexError, /all 62 codes of length 1 are taken/)
    end

    it "ignores unrelated keys when checking code-space capacity" do
      codes = RandomCodes.new(1, Random.new(1))
      taken = (0...100).each_with_object({}) { |i, h| h["extra-#{i}"] = "https://example.com/#{i}" }
      code = codes.next_code(taken)
      expect(code.length).to eq(1)
      expect(taken).not_to have_key(code)
    end

    it "serves repeat lookups from the cache" do
      shortener = described_class.new(SequentialCodes.new, cache_capacity: 10)
      code = shortener.shorten("https://example.com")
      5.times { shortener.resolve(code) }
      expect(shortener.store_reads).to eq(1)
      expect(shortener.cache_hit_rate).to be_within(1e-9).of(4.0 / 5)
    end
  end
end
