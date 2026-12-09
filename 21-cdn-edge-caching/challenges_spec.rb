# frozen_string_literal: true

# Challenges for chapter 21. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit cdn.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Purge.
#   You shipped a typo to a product page and the CDN will keep serving it for 60 s. Add
#   CDNEdgeCaching::Edge#purge(url) (remove that page's entry) and
#   CDNEdgeCaching::Edge#purge_prefix(path_prefix) (remove every entry whose path starts with it).
#   The next request must go to the origin.
#
# Challenge 2 - s-maxage.
#   RFC 9111: s-maxage applies only to shared caches (like a CDN edge) and overrides max-age
#   for them. Give CDNEdgeCaching::Origin an optional s_maxage: keyword argument (default nil).
#   When set, edges use it instead of max_age to decide freshness, so the edge can cache for 5
#   minutes while browsers cache for 10 seconds.

require_relative "cdn"

RSpec.describe "Chapter 21 Challenges" do
  let(:base) { "https://shop.example" }

  describe "Challenge 1: Purge" do
    let(:edge) do
      origin = CDNEdgeCaching::Origin.new(->(_path, _now) { 1 }, 1000, 60)
      e = CDNEdgeCaching::Edge.new(origin)
      %w[/product/1 /product/2 /blog/1].each { |path| e.get("#{base}#{path}?a=1", 0) }
      e
    end

    it "fetches a purged page again" do
      edge.purge("#{base}/product/1?a=1")
      expect(edge.get("#{base}/product/1?a=1", 1)).to eq("MISS")
      expect(edge.get("#{base}/product/2?a=1", 1)).to eq("HIT")
    end

    it "clears a whole section on prefix purge" do
      edge.purge_prefix("/product/")
      expect(edge.get("#{base}/product/2?a=1", 1)).to eq("MISS")
      expect(edge.get("#{base}/blog/1?a=1", 1)).to eq("HIT")
    end
  end

  describe "Challenge 2: Shared max-age (s-maxage)" do
    it "uses s_maxage on edges when set" do
      origin = CDNEdgeCaching::Origin.new(->(_path, _now) { 1 }, 1000, 10, s_maxage: 300)
      edge = CDNEdgeCaching::Edge.new(origin)
      edge.get("#{base}/p?a=1", 0)
      expect(edge.get("#{base}/p?a=1", 200)).to eq("HIT")
    end

    it "falls back to max_age when s_maxage is nil" do
      origin = CDNEdgeCaching::Origin.new(->(_path, _now) { 1 }, 1000, 10)
      edge = CDNEdgeCaching::Edge.new(origin)
      edge.get("#{base}/p?a=1", 0)
      expect(edge.get("#{base}/p?a=1", 200)).not_to eq("HIT")
    end
  end
end
