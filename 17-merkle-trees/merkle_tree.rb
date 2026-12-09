# frozen_string_literal: true

# Merkle trees: one hash that summarises a whole dataset, and lets you find what changed.
#
# Two replicas each hold 100,000 keys. Are they identical? Sending all 100,000 values to compare
# is slow. A *Merkle tree* hashes the data in small groups (leaves), then hashes pairs of hashes,
# and so on up to one *root* hash. Equal roots mean equal data. Different roots: compare the two
# children, then only descend into the half that differs, and you find the changes by exchanging
# a handful of hashes.
#
# Reading order:
#   1. MerkleTrees.leaf_hash, node_hash - the two hash rules (deliberately different; see below).
#   2. MerkleTrees::MerkleTree          - root, find differences with another tree, inclusion proofs.
#   3. MerkleTrees.verify               - check a proof using only the root, leaf and a few hashes.
#
# Terms used below:
#   inclusion proof   - the sibling hashes along the path from one leaf to the root. With them,
#                       anyone holding just the root can check that the leaf is in the tree.
#   domain separation - leaves and inner nodes are hashed with different prefixes (0x00, 0x01),
#                       so an inner node can never be passed off as a leaf.
# This follows the tree shape and hashing of RFC 6962 (Certificate Transparency).

require "digest"

module MerkleTrees
  module_function

  def leaf_hash(data)
    Digest::SHA256.digest("\x00".b + data.b)
  end

  def node_hash(left, right)
    Digest::SHA256.digest("\x01".b + left.b + right.b)
  end

  # The largest power of two smaller than count: where RFC 6962 splits a range.
  def split_count(count)
    split = 1
    split *= 2 while split * 2 < count
    split
  end

  # Binary Merkle tree following RFC 6962 range splitting and domain separation.
  class MerkleTree
    attr_reader :leaves, :comparisons

    def initialize(leaves)
      raise ArgumentError, "a Merkle tree needs at least one leaf" if leaves.empty?

      # Keep cached hashes consistent if the caller later edits their input array.
      @leaves = leaves.dup
      @cache = {}
      @comparisons = 0 # hash comparisons made by the last diff
    end

    def root
      hash_range(0, @leaves.length)
    end

    # Indexes of leaves that differ, found by descending only into unequal subtrees.
    def diff(other)
      raise ArgumentError, "both trees must cover the same leaf ranges" if @leaves.length != other.leaves.length

      @comparisons = 0
      found = []

      walk = lambda do |start_idx, end_idx|
        @comparisons += 1
        return if hash_range(start_idx, end_idx) == other.hash_range(start_idx, end_idx) # identical below here

        if end_idx - start_idx == 1
          found << start_idx
          return
        end

        middle = start_idx + MerkleTrees.split_count(end_idx - start_idx)
        walk.call(start_idx, middle)
        walk.call(middle, end_idx)
      end

      walk.call(0, @leaves.length)
      found
    end

    # Sibling hashes from leaf `index` up to the root, bottom first.
    def proof(index)
      raise IndexError, "leaf #{index} out of range" unless index >= 0 && index < @leaves.length

      path = []
      collect = lambda do |start_idx, end_idx|
        return if end_idx - start_idx == 1

        middle = start_idx + MerkleTrees.split_count(end_idx - start_idx)
        if index < middle
          collect.call(start_idx, middle)
          path << hash_range(middle, end_idx)
        else
          collect.call(middle, end_idx)
          path << hash_range(start_idx, middle)
        end
      end

      collect.call(0, @leaves.length)
      path
    end

    protected

    # Hash of leaves[start_idx...end_idx], memoised so each range is computed once.
    def hash_range(start_idx, end_idx)
      @cache[[start_idx, end_idx]] ||= if end_idx - start_idx == 1
                                         MerkleTrees.leaf_hash(@leaves[start_idx])
                                       else
                                         middle = start_idx + MerkleTrees.split_count(end_idx - start_idx)
                                         MerkleTrees.node_hash(
                                           hash_range(start_idx, middle),
                                           hash_range(middle, end_idx)
                                         )
                                       end
    end
  end

  # Recompute the root from one leaf and its proof. Needs no other data.
  def verify(leaf, index, leaf_count, path, root)
    return false unless index >= 0 && index < leaf_count # past the end would check last leaf instead

    climb = lambda do |start_idx, end_idx, remaining|
      if end_idx - start_idx == 1
        # Extra hashes would be ignored, so a padded proof would still pass. A proof
        # must be exactly the path for this index in a tree of this size.
        raise ArgumentError, "proof too long for this tree" unless remaining.empty?

        return leaf_hash(leaf)
      end
      raise IndexError, "proof too short for this tree" if remaining.empty?

      middle = start_idx + split_count(end_idx - start_idx)
      sibling = remaining[-1] # the top-most sibling is last
      rest = remaining[0...-1]
      if index < middle
        node_hash(climb.call(start_idx, middle, rest), sibling)
      else
        node_hash(sibling, climb.call(middle, end_idx, rest))
      end
    end

    climb.call(0, leaf_count, path) == root
  rescue IndexError, ArgumentError
    false # proof too short (IndexError) or too long (ArgumentError) for this tree
  end

  # THE BUG, kept for the demo: hash leaves and inner nodes the same way (plain SHA-256).
  #
  # Then an inner node, which is just the bytes left_hash + right_hash, is indistinguishable
  # from a leaf whose data happens to be those 64 bytes. Two different datasets get one root.
  def root_without_domain_separation(leaves)
    plain = lambda do |start_idx, end_idx|
      return Digest::SHA256.digest(leaves[start_idx].b) if end_idx - start_idx == 1

      middle = start_idx + split_count(end_idx - start_idx)
      Digest::SHA256.digest(plain.call(start_idx, middle) + plain.call(middle, end_idx))
    end

    plain.call(0, leaves.length)
  end
end
