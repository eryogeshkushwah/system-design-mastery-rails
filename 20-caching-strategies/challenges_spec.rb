# frozen_string_literal: true

# Challenges for chapter 20. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit caching.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Negative caching.
#   Requests for keys that don't exist go to the database every time, which attackers can use
#   to bypass your cache entirely. Give CachingStrategies::CacheAside an optional cache_misses:
#   keyword argument (default false). When true, remember that a key is missing, so repeat
#   lookups don't touch the database. A later set() for that key must still work.
#
# Challenge 2 - Stale-while-revalidate.
#   Add a fourth CachingStrategies.simulate_hot_key mode, "stale-while-revalidate": after
#   expiry, keep serving the old value (nobody waits) while exactly ONE request triggers a
#   background recompute.

require_relative "caching"

RSpec.describe "Chapter 20 Challenges" do
  describe "Challenge 1: Negative caching" do
    it "hits the database only once on repeated misses" do
      cache = CachingStrategies::CacheAside.new(CachingStrategies::Database.new, cache_misses: true)
      100.times { expect(cache.get("does-not-exist")).to be_nil }
      expect(cache.db.reads).to eq(1)
    end

    it "replaces a remembered miss when written" do
      cache = CachingStrategies::CacheAside.new(CachingStrategies::Database.new, cache_misses: true)
      cache.get("k")
      cache.set("k", "now it exists")
      expect(cache.get("k")).to eq("now it exists")
    end

    it "is off by default" do
      cache = CachingStrategies::CacheAside.new(CachingStrategies::Database.new)
      3.times { cache.get("missing") }
      expect(cache.db.reads).to eq(3)
    end
  end

  describe "Challenge 2: Stale-while-revalidate" do
    it "performs one load and nobody waits" do
      rng = Random.new(1)
      now = 0.0
      arrivals = []
      while now < 20
        draw = rng.rand
        draw = 1.0 if draw.zero?
        now += -Math.log(draw) / 200
        arrivals << now
      end
      result = CachingStrategies.simulate_hot_key(
        arrivals, 10.0, 0.2, "stale-while-revalidate", Random.new(1)
      )
      expect([result.db_loads, result.waited]).to eq([1, 0])
    end
  end
end
