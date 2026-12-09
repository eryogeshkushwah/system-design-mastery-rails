# frozen_string_literal: true

# Consistent hashing with virtual nodes, plus the naive `hash % N` it replaces.
#
# When data is spread over several servers (each slice is a *shard*), every client needs the same
# answer to "which server holds key K?". The obvious rule, `hash(K) % number_of_servers`, gives
# the right answer until you add or remove a server. Then N changes, and almost every key's answer
# changes with it, so almost all your data has to move.
#
# A *hash ring* fixes that. Picture the hash output as a circle. Each server is placed at points
# on it, and a key belongs to the first server point found walking clockwise from the key's own
# position. Adding a server only takes over the arcs just before its points. Everything else stays.
#
# Reading order:
#   1. ConsistentHashing.stable_hash - a hash that gives the same number in every process.
#   2. ConsistentHashing.modulo_node - the naive baseline, for comparison.
#   3. HashRing                      - the ring, its virtual nodes, and replica placement.
#
# Terms used below:
#   virtual node - one of many points a single server occupies on the ring. More points per
#                  server means each one owns many small arcs instead of one big one, so the
#                  load evens out.
#   weight       - lets a bigger server own proportionally more points.

require "digest"

module ConsistentHashing
  module_function

  def stable_hash(text)
    # Not Ruby's built-in String#hash: it is salted with a random seed per process (SipHash),
    # so two app servers would disagree about where a key lives.
    # MD5 is fine here: we need an even spread, not security.
    Digest::MD5.hexdigest(text.encode("UTF-8")).to_i(16)
  end

  # The naive rule: hash the key, take it modulo the number of nodes.
  def modulo_node(key, nodes)
    raise IndexError, "no nodes" if nodes.empty?

    nodes[stable_hash(key) % nodes.length]
  end
end

# Maps keys to nodes so that adding or removing a node moves as few keys as possible.
class HashRing
  attr_reader :vnodes_per_node

  def initialize(vnodes_per_node: 100)
    if vnodes_per_node < 1
      raise ArgumentError, "vnodes_per_node must be >= 1, got #{vnodes_per_node}"
    end

    @vnodes_per_node = vnodes_per_node
    # Two parallel arrays kept sorted by position: @positions[i] is owned by @owners[i].
    # Sorted, so "first point clockwise from here" is a binary search: O(log n).
    @positions = []
    @owners = []
    @weights = {}
  end

  def nodes
    @weights.keys.sort
  end

  def add_node(node, weight: 1)
    raise ArgumentError, "node #{node.inspect} is already on the ring" if @weights.key?(node)
    raise ArgumentError, "weight must be >= 1, got #{weight}" if weight < 1

    @weights[node] = weight
    (@vnodes_per_node * weight).times do |i|
      # Each virtual node is just a different label hashed to a different spot.
      position = ConsistentHashing.stable_hash("#{node}#vnode#{i}")
      index = @positions.bsearch_index { |p| p > position } || @positions.length
      @positions.insert(index, position)
      @owners.insert(index, node)
    end
  end

  def remove_node(node)
    raise KeyError, "node #{node.inspect} is not on the ring" unless @weights.key?(node)

    @weights.delete(node)
    new_positions = []
    new_owners = []
    @positions.each_with_index do |pos, idx|
      next if @owners[idx] == node

      new_positions << pos
      new_owners << @owners[idx]
    end
    @positions = new_positions
    @owners = new_owners
  end

  # The node that owns `key`.
  def node_for(key)
    @owners[first_index(key)]
  end

  # `count` distinct nodes to hold copies of `key`, in order. The first is node_for(key).
  #
  # Keep walking clockwise, skipping points owned by a node already chosen. Without the skip,
  # two neighbouring virtual nodes of the same server could both "hold a copy", and losing
  # that one machine would lose every copy.
  def nodes_for(key, count)
    raise ArgumentError, "replica count must be at least 1" if count < 1
    if count > @weights.size
      raise ArgumentError, "asked for #{count} nodes but the ring has #{@weights.size}"
    end

    chosen = []
    index = first_index(key)
    while chosen.length < count
      owner = @owners[index]
      chosen << owner unless chosen.include?(owner)
      index = (index + 1) % @positions.length
    end
    chosen
  end

  private

  def first_index(key)
    raise IndexError, "the ring is empty" if @positions.empty?

    # bsearch_index finds the first point strictly after the key. Past the last point we
    # wrap around to index 0: that's what makes it a ring rather than a line.
    target = ConsistentHashing.stable_hash(key)
    idx = @positions.bsearch_index { |p| p > target }
    idx.nil? ? 0 : idx
  end
end
