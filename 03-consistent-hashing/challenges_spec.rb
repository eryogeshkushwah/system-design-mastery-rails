# frozen_string_literal: true

# Challenges for chapter 03. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Add the methods to
# ConsistentHashing in consistent_hashing.rb. Hints are in the README's "Challenges" section.
#
# Challenge 1 - Rendezvous hashing.
#   Add ConsistentHashing.rendezvous_node(key, nodes) -> String. Score every node with
#   stable_hash("#{node}:#{key}") and return the node with the highest score. It needs no ring
#   and no virtual nodes, yet adding a node only moves keys TO that node.
#
# Challenge 2 - Jump consistent hash.
#   Add ConsistentHashing.jump_hash(key, buckets) -> Integer, the algorithm from Lamping and
#   Veach (2014). It returns a bucket in 0...buckets, uses no memory, and when buckets grows by
#   one, only about 1/buckets of keys move, all of them to the new bucket. Keys are 64-bit ints.

require_relative "consistent_hashing"

RSpec.describe "Chapter 03 Challenges" do
  let(:keys) { (0...4000).map { |n| "key-#{n}" } }

  describe "Challenge 1: Rendezvous hashing" do
    it "maps the same key to the same node regardless of node order" do
      nodes = %w[a b c]
      expect(ConsistentHashing.rendezvous_node("k", nodes)).to eq(
        ConsistentHashing.rendezvous_node("k", nodes.reverse)
      )
    end

    it "moves keys only to a newly added node" do
      before = keys.each_with_object({}) { |k, h| h[k] = ConsistentHashing.rendezvous_node(k, %w[a b c d]) }
      after = keys.each_with_object({}) { |k, h| h[k] = ConsistentHashing.rendezvous_node(k, %w[a b c d e]) }
      moved = keys.select { |k| before[k] != after[k] }
      expect(moved.all? { |k| after[k] == "e" }).to be(true)
      expect(moved.length.to_f / keys.length).to be_within(0.05).of(1.0 / 5)
    end

    it "spreads keys evenly" do
      counts = keys.map { |k| ConsistentHashing.rendezvous_node(k, %w[a b c d]) }.tally
      expect(counts.values).to all(be_between(800, 1200).exclusive)
    end
  end

  describe "Challenge 2: Jump consistent hash" do
    let(:int_keys) { keys.map { |k| ConsistentHashing.stable_hash(k) & ((1 << 64) - 1) } }

    it "returns a deterministic bucket in range" do
      int_keys.first(200).each do |key|
        bucket = ConsistentHashing.jump_hash(key, 7)
        expect(bucket).to be >= 0
        expect(bucket).to be < 7
        expect(bucket).to eq(ConsistentHashing.jump_hash(key, 7))
      end
    end

    it "moves about 1/N of keys to the new bucket when growing by one" do
      moved = int_keys.select { |k| ConsistentHashing.jump_hash(k, 9) != ConsistentHashing.jump_hash(k, 10) }
      expect(moved.all? { |k| ConsistentHashing.jump_hash(k, 10) == 9 }).to be(true)
      expect(moved.length.to_f / int_keys.length).to be_within(0.03).of(1.0 / 10)
    end

    it "routes everything to bucket 0 when buckets is 1" do
      expect(int_keys.first(100).map { |k| ConsistentHashing.jump_hash(k, 1) }.uniq).to eq([0])
    end
  end
end
