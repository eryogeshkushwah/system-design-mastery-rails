# frozen_string_literal: true

# Specs for lru_cache.rb.

require_relative "../lru_cache"

RSpec.describe LRUCache do
  it "returns what put stored" do
    cache = described_class.new(capacity: 2)
    cache.put("a", 1)
    expect(cache.get("a")).to eq(1)
  end

  it "returns the default on a miss" do
    cache = described_class.new(capacity: 2)
    expect(cache.get("missing")).to be_nil
    expect(cache.get("missing", -1)).to eq(-1)
  end

  it "evicts the least recently used key when full" do
    cache = described_class.new(capacity: 2)
    cache.put("a", 1)
    cache.put("b", 2)
    expect(cache.put("c", 3)).to eq(["a", 1])
    expect(cache).not_to include("a")
  end

  it "protects a key from eviction when read" do
    # This is what makes it LRU and not FIFO: "a" was inserted first but used most recently.
    cache = described_class.new(capacity: 2)
    cache.put("a", 1)
    cache.put("b", 2)
    cache.get("a")
    expect(cache.put("c", 3)).to eq(["b", 2])
    expect(cache).to include("a")
  end

  it "refreshes a key on update and evicts nothing" do
    cache = described_class.new(capacity: 2)
    cache.put("a", 1)
    cache.put("b", 2)
    expect(cache.put("a", 10)).to be_nil
    expect(cache.length).to eq(2)
    expect(cache.put("c", 3)).to eq(["b", 2])
    expect(cache.get("a")).to eq(10)
  end

  it "keeps only the latest key when capacity is one" do
    cache = described_class.new(capacity: 1)
    cache.put("a", 1)
    expect(cache.put("b", 2)).to eq(["a", 1])
    expect(cache.keys).to eq(["b"])
  end

  it "does not change recency on include? checks" do
    cache = described_class.new(capacity: 2)
    cache.put("a", 1)
    cache.put("b", 2)
    expect(cache).to include("a") # must not count as a use
    expect(cache.put("c", 3)).to eq(["a", 1])
  end

  it "counts hits, misses, and hit rate" do
    cache = described_class.new(capacity: 2)
    expect(cache.hit_rate).to eq(0.0) # no lookups yet: no division by zero
    cache.put("a", 1)
    cache.get("a")
    cache.get("a")
    cache.get("b")
    expect([cache.hits, cache.misses]).to eq([2, 1])
    expect(cache.hit_rate).to be_within(1e-9).of(2.0 / 3)
  end

  it "raises ArgumentError on invalid capacity" do
    # 2.5 must raise too: accepted, it would never equal the entry count, so nothing evicts.
    [0, -1, 2.5].each do |capacity|
      expect { described_class.new(capacity: capacity) }.to raise_error(ArgumentError)
    end
  end

  it "matches a brute-force model on random operations" do
    # The property: after any sequence of gets and puts, the cache holds exactly the
    # `capacity` most recently used keys, in recency order. We check it against a slow but
    # obviously-correct model: a plain Array, most recent first.
    rng = Random.new(7)
    cache = described_class.new(capacity: 4)
    model = []
    2000.times do |step|
      key = rng.rand(10)
      if rng.rand < 0.5
        cache.put(key, step)
        model.delete(key)
        model.unshift(key)
        model = model.first(4)
      elsif !cache.get(key).nil?
        model.delete(key)
        model.unshift(key)
      end
      expect(cache.keys).to eq(model)
    end
  end
end
