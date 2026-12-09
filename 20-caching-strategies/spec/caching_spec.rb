# frozen_string_literal: true

# Specs for caching.rb.

require_relative "../caching"

RSpec.describe CachingStrategies do
  def db_with(**data)
    database = CachingStrategies::Database.new
    database.data = data.transform_keys(&:to_s)
    database
  end

  describe CachingStrategies::CacheAside do
    it "loads a miss from the database once" do
      cache = described_class.new(db_with(a: "1"))
      expect([cache.get("a"), cache.get("a")]).to eq(%w[1 1])
      expect([cache.db.reads, cache.hits, cache.misses]).to eq([1, 1, 1])
    end

    it "deletes the cached copy on write" do
      cache = described_class.new(db_with(a: "1"))
      cache.get("a")
      cache.set("a", "2")
      expect(cache.cache).not_to have_key("a")
      expect(cache.get("a")).to eq("2") # reloaded, never stale
    end

    it "does not cache missing keys" do
      cache = described_class.new(db_with)
      expect(cache.get("nope")).to be_nil
      expect(cache.cache).not_to have_key("nope")
    end

    it "starts hit_rate at zero" do
      expect(described_class.new(db_with).hit_rate).to eq(0.0)
    end
  end

  describe CachingStrategies::WriteThrough do
    it "updates both database and cache on write" do
      cache = described_class.new(db_with)
      cache.set("a", "1")
      expect([cache.db.data["a"], cache.cache["a"]]).to eq(%w[1 1])
      expect(cache.get("a")).to eq("1")
      expect(cache.db.reads).to eq(0)
    end
  end

  describe CachingStrategies::WriteBack do
    it "sends writes to the database only on flush" do
      cache = described_class.new(db_with)
      cache.set("a", "1")
      expect(cache.db.data).not_to have_key("a")
      expect(cache.flush).to eq(1)
      expect(cache.db.data["a"]).to eq("1")
    end

    it "coalesces repeated writes to one key into one database write" do
      cache = described_class.new(db_with)
      10.times { |n| cache.set("a", n.to_s) }
      cache.flush
      expect([cache.db.writes, cache.db.data["a"]]).to eq([1, "9"])
    end

    it "loses unflushed writes on crash" do
      cache = described_class.new(db_with)
      cache.set("a", "1")
      cache.flush
      cache.set("b", "2")
      cache.set("c", "3")
      expect(cache.crash).to eq(2)
      expect(cache.db.data).to eq("a" => "1")
    end
  end

  describe ".simulate_hot_key" do
    def arrivals(seed = 1)
      rng = Random.new(seed)
      now = 0.0
      out = []
      while now < 20
        draw = rng.rand
        draw = 1.0 if draw.zero?
        now += -Math.log(draw) / 200
        out << now
      end
      out
    end

    it "causes naive stampede roughly equal to rate times recompute time" do
      result = described_class.simulate_hot_key(arrivals, 10.0, 0.2, "naive", Random.new(1))
      expect(result.db_loads).to be_within(15).of(40)
    end

    it "lets single-flight load once while others wait" do
      result = described_class.simulate_hot_key(arrivals, 10.0, 0.2, "single-flight", Random.new(1))
      expect(result.db_loads).to eq(1)
      expect(result.waited).to be > 10
    end

    it "uses xfetch to refresh before expiry so almost nobody waits" do
      20.times do |seed|
        result = described_class.simulate_hot_key(arrivals(seed), 10.0, 0.2, "xfetch", Random.new(seed))
        expect(result.waited).to be <= 3
        expect(result.early_by).to be > 0
      end
    end

    it "survives a random draw of exactly zero" do
      # Regression for issue #21: rand can return 0.0, and Math.log(0.0) is -Infinity.
      zero_rng = Class.new(Random) do
        def rand(*)
          0.0
        end
      end.new

      result = described_class.simulate_hot_key([1.0, 2.0], 10.0, 1.0, "xfetch", zero_rng)
      expect(result.db_loads).to eq(0) # a zero draw gives no head start
    end

    it "does nothing before expiry without xfetch" do
      result = described_class.simulate_hot_key([1.0, 2.0, 3.0], 10.0, 0.2, "naive", Random.new(1))
      expect([result.db_loads, result.waited]).to eq([0, 0])
    end

    it "raises ArgumentError on non-positive recompute" do
      [0.0, -1.0].each do |recompute|
        expect do
          described_class.simulate_hot_key([], 10.0, recompute, "xfetch", Random.new(1))
        end.to raise_error(ArgumentError)
      end
    end

    it "raises ArgumentError on non-positive beta" do
      [0.0, -1.0].each do |beta|
        expect do
          described_class.simulate_hot_key([], 10.0, 1.0, "xfetch", Random.new(1), beta: beta)
        end.to raise_error(ArgumentError)
      end
    end

    it "raises ArgumentError on unknown mode" do
      expect do
        described_class.simulate_hot_key([], 1.0, 0.1, "magic", Random.new(1))
      end.to raise_error(ArgumentError)
    end
  end
end
