# frozen_string_literal: true

# Database sharding: split one table across several databases by range or by hash.
#
# When a table outgrows one machine (too much data, too many writes), you split its rows across
# several databases, called *shards*. Every row goes to exactly one shard, chosen from one of its
# columns: the *shard key*. How you map key -> shard decides which queries stay cheap.
#
# Reading order:
#   1. DatabaseSharding::RangePartitioner - shard by key ranges: [..., "b"), ["b", "m"), ["m", ...).
#                                           Keeps neighbours together, so range queries touch few shards.
#   2. DatabaseSharding::HashPartitioner  - shard by hash(key) % N. Spreads keys evenly, but neighbours
#                                           end up on different shards, so range queries ask every shard.
#   3. DatabaseSharding::ShardedTable     - stores rows in the shards and counts which shards each
#                                           operation touches, which is the cost that matters.
#
# Terms used below:
#   hot shard       - one shard receiving far more work than the others.
#   scatter-gather  - sending a query to every shard and merging the answers.

require "set"
# Reuse chapter 03's stable hash by requiring it, not copying it.
require_relative "../03-consistent-hashing/consistent_hashing"

module DatabaseSharding
  # Shard i holds keys in [boundaries[i - 1], boundaries[i]). Boundaries must be sorted.
  class RangePartitioner
    attr_reader :boundaries, :shard_count

    def initialize(boundaries)
      raise ArgumentError, "boundaries must be sorted and unique" if boundaries != boundaries.uniq.sort

      @boundaries = boundaries
      @shard_count = boundaries.length + 1
    end

    def shard_for(key)
      @boundaries.bsearch_index { |b| b > key } || @boundaries.length
    end

    def shards_for_range(low, high)
      # Neighbouring keys live together, so a range maps to a short run of shards.
      (shard_for(low)..shard_for(high)).to_a
    end
  end

  class HashPartitioner
    attr_reader :shard_count

    def initialize(shard_count)
      raise ArgumentError, "shard_count must be >= 1, got #{shard_count}" if shard_count < 1

      @shard_count = shard_count
    end

    def shard_for(key)
      ConsistentHashing.stable_hash(key) % @shard_count
    end

    def shards_for_range(_low, _high)
      # Hashing scatters neighbours, so any key in the range could be anywhere: ask everyone.
      (0...@shard_count).to_a
    end
  end

  class ShardedTable
    attr_reader :partitioner, :shard_key, :shards
    attr_accessor :writes_per_shard

    def initialize(partitioner, shard_key)
      @partitioner = partitioner
      @shard_key = shard_key # which column of a row decides its shard
      @shards = Array.new(partitioner.shard_count) { {} }
      @writes_per_shard = Array.new(partitioner.shard_count, 0)
      @primary_keys = Set.new # across ALL shards, to enforce uniqueness
    end

    # Store a NEW row on the shard its shard-key column maps to. Like SQL INSERT, a
    # primary key that already exists is an error.
    def insert(primary_key, row)
      raise KeyError, "row has no shard key column #{@shard_key.inspect}" unless row.key?(@shard_key)

      if @primary_keys.include?(primary_key)
        # Each shard only sees its own keys, so no single shard can catch this. Silently
        # storing it would leave two copies if the shard key changed (old shard, new shard).
        raise ArgumentError, "primary key #{primary_key.inspect} already exists"
      end

      shard = @partitioner.shard_for(row[@shard_key])
      @shards[shard][primary_key] = row
      @primary_keys.add(primary_key)
      @writes_per_shard[shard] += 1
      shard
    end

    # Rows whose shard key equals `value`, and how many shards were asked (always 1).
    def find_by_shard_key(value)
      shard = @shards[@partitioner.shard_for(value)]
      [shard.values.select { |row| row[@shard_key] == value }, 1]
    end

    # Rows with low <= shard key <= high, and how many shards were asked.
    def find_shard_key_range(low, high)
      asked = @partitioner.shards_for_range(low, high)
      rows = asked.flat_map do |index|
        @shards[index].values.select { |row| row[@shard_key].between?(low, high) }
      end
      [rows, asked.length]
    end

    # Any other column: the partitioner can't help, so every shard is asked.
    def find_by_other_column(column, value)
      rows = @shards.flat_map { |shard| shard.values.select { |row| row[column] == value } }
      [rows, @shards.length]
    end
  end
end
