# frozen_string_literal: true

# Specs for sharding.rb.

require_relative "../sharding"

RSpec.describe DatabaseSharding do
  def key(n)
    format("k%05d", n)
  end

  describe DatabaseSharding::RangePartitioner do
    let(:ranges) { described_class.new(%w[b m]) }

    it "maps keys to the range they fall in" do
      expect(%w[a b c m z].map { |k| ranges.shard_for(k) }).to eq([0, 1, 1, 2, 2])
    end

    it "touches only overlapping shards on a range query" do
      expect(ranges.shards_for_range("c", "d")).to eq([1])
      expect(ranges.shards_for_range("a", "n")).to eq([0, 1, 2])
    end

    it "sends all increasing keys to the last shard" do
      part = described_class.new([key(100), key(200)])
      expect((300...400).map { |n| part.shard_for(key(n)) }.uniq).to eq([2])
    end

    it "requires boundaries to be sorted and unique" do
      [%w[m b], %w[b b]].each do |bad|
        expect { described_class.new(bad) }.to raise_error(ArgumentError)
      end
    end
  end

  describe DatabaseSharding::HashPartitioner do
    it "spreads increasing keys evenly" do
      hashed = described_class.new(4)
      counts = Array.new(4, 0)
      4000.times { |n| counts[hashed.shard_for(key(n))] += 1 }
      expect(counts).to all(be_between(800, 1200).exclusive)
    end

    it "asks every shard on a range query" do
      expect(described_class.new(4).shards_for_range("a", "b")).to eq([0, 1, 2, 3])
    end

    it "raises ArgumentError for non-positive shard count" do
      expect { described_class.new(0) }.to raise_error(ArgumentError)
    end
  end

  describe DatabaseSharding::ShardedTable do
    def build_table(partitioner, shard_key)
      table = described_class.new(partitioner, shard_key)
      200.times do |n|
        table.insert(key(n), { "id" => key(n), "customer" => "c#{n % 7}" })
      end
      table
    end

    it "stores every row exactly once" do
      table = build_table(DatabaseSharding::HashPartitioner.new(3), "id")
      expect(table.shards.sum(&:length)).to eq(200)
    end

    it "asks one shard when looking up by shard key" do
      table = build_table(DatabaseSharding::HashPartitioner.new(3), "customer")
      rows, asked = table.find_by_shard_key("c3")
      expect([rows.length, asked]).to eq([29, 1])
    end

    it "returns the same rows for range queries under range or hash partitioning" do
      by_range = build_table(DatabaseSharding::RangePartitioner.new([key(100)]), "id")
      by_hash = build_table(DatabaseSharding::HashPartitioner.new(2), "id")
      rows_r, asked_r = by_range.find_shard_key_range(key(10), key(19))
      rows_h, asked_h = by_hash.find_shard_key_range(key(10), key(19))
      expect(rows_r.map { |r| r["id"] }.sort).to eq(rows_h.map { |r| r["id"] }.sort)
      expect([rows_r.length, asked_r, asked_h]).to eq([10, 1, 2])
    end

    it "asks every shard when querying other columns" do
      table = build_table(DatabaseSharding::HashPartitioner.new(3), "id")
      rows, asked = table.find_by_other_column("customer", "c0")
      expect([rows.length, asked]).to eq([29, 3])
    end

    it "rejects a row without the shard key" do
      table = described_class.new(DatabaseSharding::HashPartitioner.new(2), "customer")
      expect { table.insert("x", { "id" => "x" }) }.to raise_error(KeyError)
    end

    it "rejects a duplicate primary key even on another shard" do
      # Regression: re-inserting with a changed shard key used to keep both copies.
      table = described_class.new(DatabaseSharding::RangePartitioner.new(["m"]), "city")
      table.insert("u1", { "city" => "berlin", "name" => "ann" })
      expect { table.insert("u1", { "city" => "paris", "name" => "ann" }) }.to raise_error(ArgumentError)
      expect(table.find_by_other_column("name", "ann")).to eq(
        [[{ "city" => "berlin", "name" => "ann" }], 2]
      )
    end
  end
end
