# frozen_string_literal: true

# Challenges for chapter 17. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit merkle_tree.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Cheap updates.
#   Add MerkleTrees::MerkleTree#update(index, data): replace one leaf and recompute only what
#   changed. Only the cached range hashes that CONTAIN that leaf are stale; drop just those,
#   keep the rest. The new root must equal a freshly built tree's root.
#
# Challenge 2 - Build from a hash.
#   Add MerkleTrees::MerkleTree.from_hash(data, buckets) -> MerkleTree: put each key in bucket
#   sha256(key) % buckets (first 4 bytes, big-endian), and make each leaf the bucket's sorted
#   "key=value" lines. Two replicas built this way can be diffed bucket by bucket.

require_relative "merkle_tree"

RSpec.describe "Chapter 17 Challenges" do
  describe "Challenge 1: Cheap updates" do
    it "matches a freshly built tree after an update" do
      leaves = Array.new(100) { |n| "leaf-#{n}".b }
      tree = MerkleTrees::MerkleTree.new(leaves.dup)
      tree.root # fill the cache
      tree.update(42, "changed".b)
      leaves[42] = "changed".b
      expect(tree.root).to eq(MerkleTrees::MerkleTree.new(leaves).root)
    end

    it "keeps unrelated cached hashes" do
      tree = MerkleTrees::MerkleTree.new(Array.new(1024) { |n| "leaf-#{n}".b })
      tree.root
      cached = tree.instance_variable_get(:@cache).length
      tree.update(0, "changed".b)
      expect(tree.instance_variable_get(:@cache).length).to be >= (cached - 11) # only the path is dropped
    end
  end

  describe "Challenge 2: Build from a hash" do
    it "finds the bucket of a changed key via diff" do
      data = (0...1000).each_with_object({}) { |n, h| h["user:#{n}"] = "v#{n}" }
      other = data.merge("user:7" => "stale")
      left = MerkleTrees::MerkleTree.from_hash(data, 64)
      right = MerkleTrees::MerkleTree.from_hash(other, 64)
      changed = left.diff(right)
      expect(changed.length).to eq(1)
      expect(left.leaves[changed[0]]).not_to eq(right.leaves[changed[0]])
      expect(left.leaves[changed[0]]).to include("user:7=".b)
    end

    it "gives equal roots for equal data regardless of insertion order" do
      data = (0...100).each_with_object({}) { |n, h| h["k#{n}"] = "v" }
      reversed = data.to_a.reverse.to_h
      expect(MerkleTrees::MerkleTree.from_hash(data, 16).root).to eq(
        MerkleTrees::MerkleTree.from_hash(reversed, 16).root
      )
    end
  end
end
