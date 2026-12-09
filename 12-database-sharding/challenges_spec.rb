# frozen_string_literal: true

# Challenges for chapter 12. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit sharding.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Split a hot range.
#   Add DatabaseSharding::RangePartitioner#split(at_key): insert a new boundary, so the range
#   containing at_key becomes two shards. Then add DatabaseSharding::ShardedTable#split(at_key)
#   that splits the partitioner AND moves the rows that now belong to the new shard. Every row
#   must stay findable.
#
# Challenge 2 - A global secondary index.
#   Add DatabaseSharding::ShardedTable#add_index(column), maintained by insert(), and
#   find_by_index(column, value) -> [rows, shards_asked] that asks only the shards that
#   actually hold matching rows, instead of all of them.

require_relative "sharding"

RSpec.describe "Chapter 12 Challenges" do
  def build_table
    rows = DatabaseSharding::ShardedTable.new(
      DatabaseSharding::RangePartitioner.new(["k00100"]), "id"
    )
    200.times do |n|
      rows.insert(format("k%05d", n), { "id" => format("k%05d", n), "customer" => "c#{n % 50}" })
    end
    rows
  end

  describe "Challenge 1: Split a hot range" do
    it "adds a shard and keeps every row findable" do
      rows = build_table
      rows.split("k00150")
      expect(rows.partitioner.shard_count).to eq(3)
      expect(rows.shards.length).to eq(3)
      [0, 99, 100, 149, 150, 199].each do |n|
        found, asked = rows.find_by_shard_key(format("k%05d", n))
        expect([found.length, asked]).to eq([1, 1])
      end
    end

    it "moves rows to the new shard" do
      rows = build_table
      rows.split("k00150")
      expect(rows.shards.map(&:length)).to eq([100, 50, 50])
    end
  end

  describe "Challenge 2: A global secondary index" do
    it "asks only shards with matching rows" do
      rows = DatabaseSharding::ShardedTable.new(DatabaseSharding::HashPartitioner.new(8), "id")
      rows.add_index("customer")
      400.times do |n|
        rows.insert("o#{n}", { "id" => "o#{n}", "customer" => n < 3 ? "big" : "c#{n}" })
      end
      found, asked = rows.find_by_index("customer", "big")
      expect(found.length).to eq(3)
      expect(asked).to be <= 3 # a scatter-gather would ask all 8
    end
  end
end
