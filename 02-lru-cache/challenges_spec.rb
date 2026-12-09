# frozen_string_literal: true

# Challenges for chapter 02. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Make them pass by editing
# lru_cache.rb. Hints are in the README's "Challenges" section.
#
# Challenge 1 - Time to live (TTL).
#   Give LRUCache two optional keyword arguments: ttl: (seconds, default nil = never expire) and
#   clock: (a callable returning the time, default monotonic clock). An entry older than ttl
#   must behave as missing: get returns the default and counts a miss, include? returns false.
#   Updating a key with put restarts its clock.
#
# Challenge 2 - Resize.
#   Add resize(new_capacity) -> array of evicted [key, value] pairs. Shrinking evicts the least
#   recently used entries, oldest first. Growing evicts nothing. Capacity below 1 raises
#   ArgumentError.

require_relative "lru_cache"

RSpec.describe "Chapter 02 Challenges" do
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

  describe "Challenge 1: Time to live (TTL)" do
    let(:clock) { fake_clock_class.new }
    let(:cache) { LRUCache.new(capacity: 3, ttl: 10, clock: clock) }

    it "returns fresh entries" do
      cache.put("a", 1)
      clock.now = 9.9
      expect(cache.get("a")).to eq(1)
    end

    it "treats expired entries as missing" do
      cache.put("a", 1)
      clock.now = 10.0
      expect(cache.get("a")).to be_nil
      expect(cache).not_to include("a")
      expect(cache.misses).to eq(1)
    end

    it "restarts the clock on put" do
      cache.put("a", 1)
      clock.now = 8.0
      cache.put("a", 2)
      clock.now = 15.0
      expect(cache.get("a")).to eq(2)
    end

    it "never expires when ttl is nil" do
      no_ttl = LRUCache.new(capacity: 2, clock: clock)
      no_ttl.put("a", 1)
      clock.now = 10**9
      expect(no_ttl.get("a")).to eq(1)
    end
  end

  describe "Challenge 2: Resize" do
    it "evicts least recently used first when shrinking" do
      cache = LRUCache.new(capacity: 4)
      %w[a b c d].each { |key| cache.put(key, key.upcase) }
      cache.get("a") # a is now most recent; b is the oldest
      expect(cache.resize(2)).to eq([%w[b B], %w[c C]])
      expect(cache.keys).to eq(%w[a d])
    end

    it "evicts nothing when growing and increases capacity" do
      cache = LRUCache.new(capacity: 1)
      cache.put("a", 1)
      expect(cache.resize(3)).to eq([])
      cache.put("b", 2)
      cache.put("c", 3)
      expect(cache.length).to eq(3)
    end

    it "raises ArgumentError when resizing below 1" do
      expect { LRUCache.new(capacity: 2).resize(0) }.to raise_error(ArgumentError)
    end
  end
end
