# frozen_string_literal: true

# Specs for cdn.rb.

require_relative "../cdn"

RSpec.describe CDNEdgeCaching do
  let(:url) { "https://shop.example/p/1?lang=en" }

  def build_origin(max_age: 60, swr: 0.0, change_every: 1000)
    versions = ->(_path, now) { (now / change_every).to_i }
    CDNEdgeCaching::Origin.new(versions, 1000, max_age, stale_while_revalidate: swr)
  end

  describe "cache keys" do
    it "does not split keys on tracking parameters or parameter order" do
      a = described_class.normalized_key("https://s.example/p?b=2&a=1&utm_source=x")
      b = described_class.normalized_key("https://s.example/p?a=1&b=2")
      expect(a).to eq(b)
    end

    it "keeps real parameters distinct" do
      expect(described_class.normalized_key("https://s.example/p?lang=en")).not_to eq(
        described_class.normalized_key("https://s.example/p?lang=fr")
      )
    end

    it "preserves the order of a repeated parameter" do
      # Regression for #41: sorting by [name, value] gave these two the same key, so the edge
      # could serve the "price, then date" page to someone who asked for "date, then price".
      expect(described_class.normalized_key("https://s.example/list?sort=price&sort=date")).not_to eq(
        described_class.normalized_key("https://s.example/list?sort=date&sort=price")
      )
      # Different parameters are still sorted, with each one's values kept in order.
      expect(described_class.normalized_key("https://s.example/p?b=2&a=1&a=3")).to eq(
        described_class.normalized_key("https://s.example/p?a=1&b=2&a=3")
      )
    end

    it "keeps parameters without a value distinct" do
      # Regression test: blank values were dropped, so ?download and the plain URL shared a key.
      expect(described_class.normalized_key("https://s.example/file?download")).not_to eq(
        described_class.normalized_key("https://s.example/file")
      )
    end

    it "keeps every spelling distinct with raw_key" do
      expect(described_class.raw_key("https://s.example/p?a=1&b=2")).not_to eq(
        described_class.raw_key("https://s.example/p?b=2&a=1")
      )
    end
  end

  describe CDNEdgeCaching::Edge do
    it "misses on first request then hits while fresh" do
      edge = described_class.new(build_origin)
      expect([edge.get(url, 0), edge.get(url, 59)]).to eq(%w[MISS HIT])
      expect(edge.origin.requests).to eq(1)
    end

    it "revalidates unchanged content without sending a body" do
      edge = described_class.new(build_origin)
      edge.get(url, 0)
      expect(edge.get(url, 61)).to eq("REVALIDATED")
      expect(edge.origin.bytes_sent).to eq(1000) # only the first, full response
    end

    it "fetches changed content in full" do
      edge = described_class.new(build_origin(change_every: 50))
      edge.get(url, 0)
      expect(edge.get(url, 61)).to eq("MISS")
      expect(edge.origin.bytes_sent).to eq(2000)
    end

    it "sends the body on every refresh without ETags" do
      edge = described_class.new(build_origin, use_etags: false)
      edge.get(url, 0)
      edge.get(url, 61)
      expect(edge.origin.bytes_sent).to eq(2000)
    end

    it "serves immediately during stale-while-revalidate" do
      edge = described_class.new(build_origin(swr: 30))
      edge.get(url, 0)
      expect(edge.get(url, 70)).to eq("STALE")
      expect(edge.get(url, 75)).to eq("HIT") # the background refresh landed
      expect(edge.get(url, 70 + 60 + 31)).to eq("REVALIDATED") # beyond the window
    end

    it "counts both HIT and STALE in hit_rate" do
      edge = described_class.new(build_origin(swr: 30))
      [0, 10, 70].each { |now| edge.get(url, now) }
      expect(edge.hit_rate).to be_within(1e-9).of(2.0 / 3)
      expect(described_class.new(build_origin).hit_rate).to eq(0.0)
    end

    it "gives each edge its own cache" do
      shared = build_origin
      left = described_class.new(shared)
      right = described_class.new(shared)
      left.get(url, 0)
      expect(right.get(url, 1)).to eq("MISS")
      expect(shared.requests).to eq(2)
    end
  end
end
