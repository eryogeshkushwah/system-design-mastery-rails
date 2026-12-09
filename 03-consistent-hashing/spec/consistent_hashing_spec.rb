# frozen_string_literal: true

# Specs for consistent_hashing.rb.

require_relative "../consistent_hashing"

RSpec.describe ConsistentHashing do
  let(:keys) { (0...5000).map { |n| "key-#{n}" } }

  def ring_with(nodes, vnodes: 100)
    ring = HashRing.new(vnodes_per_node: vnodes)
    nodes.each { |node| ring.add_node(node) }
    ring
  end

  describe ".stable_hash" do
    it "returns the same value on every call" do
      # A fixed value, so a change of hash function (which would remap all data) fails loudly.
      expect(described_class.stable_hash("user:42")).to eq(described_class.stable_hash("user:42"))
      expect(described_class.stable_hash("")).to eq(0xD41D8CD98F00B204E9800998ECF8427E) # MD5 of ""
    end
  end

  describe HashRing do
    it "always maps the same key to the same node" do
      ring = ring_with(%w[a b c])
      expect(Array.new(10) { ring.node_for("k") }).to eq(Array.new(10, ring.node_for("k")))
    end

    it "moves about 1/N of keys when adding a node, and only to the new node" do
      ring = ring_with(%w[a b c d])
      before = keys.each_with_object({}) { |key, h| h[key] = ring.node_for(key) }
      ring.add_node("e")
      moved = keys.select { |key| ring.node_for(key) != before[key] }
      expect(moved.all? { |key| ring.node_for(key) == "e" }).to be(true)
      expect(moved.length.to_f / keys.length).to be_within(0.06).of(1.0 / 5)
    end

    it "shows naive modulo moves most keys for comparison" do
      moved = keys.count do |k|
        ConsistentHashing.modulo_node(k, %w[a b c d]) != ConsistentHashing.modulo_node(k, %w[a b c d e])
      end
      expect(moved.to_f / keys.length).to be > 0.7
    end

    it "moves only a removed node's keys" do
      ring = ring_with(%w[a b c d])
      before = keys.each_with_object({}) { |key, h| h[key] = ring.node_for(key) }
      ring.remove_node("b")
      keys.each do |key|
        if before[key] != "b"
          expect(ring.node_for(key)).to eq(before[key])
        else
          expect(ring.node_for(key)).not_to eq("b")
        end
      end
    end

    it "spreads keys more evenly with more virtual nodes" do
      worst_ratio = lambda do |vnodes|
        ring = ring_with(%w[a b c d e], vnodes: vnodes) # build once, not once per key
        counts = keys.map { |key| ring.node_for(key) }.tally
        counts.values.max.to_f / (keys.length / 5.0)
      end

      expect(worst_ratio.call(200)).to be < worst_ratio.call(1)
      expect(worst_ratio.call(200)).to be < 1.25
    end

    it "gives weighted nodes a proportionally bigger share" do
      ring = described_class.new(vnodes_per_node: 100)
      ring.add_node("small")
      ring.add_node("big", weight: 3)
      counts = keys.map { |key| ring.node_for(key) }.tally
      expect(counts["big"].to_f / keys.length).to be_within(0.08).of(0.75)
    end

    it "picks distinct replica nodes starting with the owner" do
      ring = ring_with(%w[a b c d])
      keys.first(500).each do |key|
        replicas = ring.nodes_for(key, 3)
        expect(replicas.uniq.length).to eq(3)
        expect(replicas[0]).to eq(ring.node_for(key))
      end
    end

    it "rejects a non-positive replica count" do
      ring = ring_with(%w[a b])
      [0, -1].each do |count|
        expect { ring.nodes_for("k", count) }.to raise_error(ArgumentError)
      end
    end

    it "routes everything to a single node" do
      ring = ring_with(["only"], vnodes: 1)
      expect(keys.first(100).map { |key| ring.node_for(key) }.uniq).to eq(["only"])
    end

    it "raises clear errors on invalid state or arguments" do
      expect { described_class.new.node_for("k") }.to raise_error(IndexError)
      ring = ring_with(%w[a b])
      expect { ring.add_node("a") }.to raise_error(ArgumentError)
      expect { ring.remove_node("zzz") }.to raise_error(KeyError)
      expect { ring.nodes_for("k", 3) }.to raise_error(ArgumentError)
      expect { described_class.new(vnodes_per_node: 0) }.to raise_error(ArgumentError)
      expect { ring.add_node("c", weight: 0) }.to raise_error(ArgumentError)
    end
  end
end
