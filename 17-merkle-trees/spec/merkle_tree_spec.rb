# frozen_string_literal: true

# Specs for merkle_tree.rb.

require "digest"
require_relative "../merkle_tree"

RSpec.describe MerkleTrees do
  def data(count)
    Array.new(count) { |n| "item-#{n}".b }
  end

  describe "root calculation" do
    it "follows RFC 6962 for a single leaf" do
      expect(MerkleTrees::MerkleTree.new(["x".b]).root).to eq(Digest::SHA256.digest("\x00x".b))
    end

    it "hashes two leaves as a node" do
      expect(MerkleTrees::MerkleTree.new(["a".b, "b".b]).root).to eq(
        described_class.node_hash(described_class.leaf_hash("a".b), described_class.leaf_hash("b".b))
      )
    end

    it "changes the root on any change or reorder" do
      base = data(10)
      root = MerkleTrees::MerkleTree.new(base).root
      expect(MerkleTrees::MerkleTree.new(base[0, 9] + ["item-X".b]).root).not_to eq(root)
      expect(MerkleTrees::MerkleTree.new(base[1..] + base[0, 1]).root).not_to eq(root)
    end

    it "rejects an empty tree" do
      expect { MerkleTrees::MerkleTree.new([]) }.to raise_error(ArgumentError)
    end

    it "remains independent of the caller's array" do
      original = data(4)
      expected_leaves = original.dup
      tree = MerkleTrees::MerkleTree.new(original)
      expected_root = tree.root

      original[2] = "changed".b

      expect(tree.leaves).to eq(expected_leaves)
      expect(tree.root).to eq(expected_root)
      expect(tree.diff(MerkleTrees::MerkleTree.new(expected_leaves))).to eq([])
    end
  end

  describe "#diff" do
    it "finds exactly the changed leaves" do
      a = data(1000)
      b = a.dup
      [3, 500, 999].each { |index| b[index] = "changed".b }
      expect(MerkleTrees::MerkleTree.new(a).diff(MerkleTrees::MerkleTree.new(b))).to eq([3, 500, 999])
    end

    it "needs only one comparison for identical trees" do
      tree = MerkleTrees::MerkleTree.new(data(1000))
      expect(tree.diff(MerkleTrees::MerkleTree.new(data(1000)))).to eq([])
      expect(tree.comparisons).to eq(1)
    end

    it "costs about two comparisons per level for one difference" do
      a = data(1024)
      b = data(1024)
      b[700] = "changed".b
      tree = MerkleTrees::MerkleTree.new(a)
      tree.diff(MerkleTrees::MerkleTree.new(b))
      expect(tree.comparisons).to be <= (2 * 10 + 1)
    end

    it "rejects comparing trees of different sizes" do
      expect do
        MerkleTrees::MerkleTree.new(data(4)).diff(MerkleTrees::MerkleTree.new(data(5)))
      end.to raise_error(ArgumentError)
    end
  end

  describe "inclusion proofs" do
    it "verifies every leaf for many tree sizes" do
      [1, 2, 3, 5, 7, 8, 13, 100].each do |count|
        leaves = data(count)
        tree = MerkleTrees::MerkleTree.new(leaves)
        count.times do |index|
          expect(described_class.verify(leaves[index], index, count, tree.proof(index), tree.root)).to be(true)
        end
      end
    end

    it "fails for a tampered leaf or wrong index" do
      tree = MerkleTrees::MerkleTree.new(data(16))
      proof = tree.proof(5)
      expect(described_class.verify("item-5!".b, 5, 16, proof, tree.root)).to be(false)
      expect(described_class.verify("item-5".b, 6, 16, proof, tree.root)).to be(false)
    end

    it "fails for an index outside the tree" do
      # Regression for issue #5: the walk used to fall through to the last leaf.
      tree = MerkleTrees::MerkleTree.new(data(5))
      [5, 99, -1].each do |index|
        expect(described_class.verify(data(5)[4], index, 5, tree.proof(4), tree.root)).to be(false)
      end
    end

    it "fails for a padded or shortened proof" do
      tree = MerkleTrees::MerkleTree.new(data(5))
      proof = tree.proof(4)
      expect(described_class.verify(data(5)[4], 4, 5, ["junk".b] + proof, tree.root)).to be(false)
      expect(described_class.verify(data(5)[4], 4, 5, proof[1..], tree.root)).to be(false)
    end

    it "has logarithmic proof length" do
      expect(MerkleTrees::MerkleTree.new(data(1024)).proof(0).length).to eq(10)
    end

    it "raises IndexError for out-of-range proof index" do
      expect { MerkleTrees::MerkleTree.new(data(4)).proof(4) }.to raise_error(IndexError)
    end
  end

  describe "domain separation" do
    it "shows plain hashing lets a forged leaf match a real tree" do
      honest = ["a".b, "b".b]
      forged = [Digest::SHA256.digest("a".b) + Digest::SHA256.digest("b".b)]
      expect(described_class.root_without_domain_separation(honest)).to eq(
        described_class.root_without_domain_separation(forged)
      )
      expect(MerkleTrees::MerkleTree.new(honest).root).not_to eq(MerkleTrees::MerkleTree.new(forged).root)
    end
  end
end
