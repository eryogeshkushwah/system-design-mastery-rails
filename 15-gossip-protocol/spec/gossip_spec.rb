# frozen_string_literal: true

# Specs for gossip.rb.

require "set"
require_relative "../gossip"

RSpec.describe GossipProtocol do
  describe GossipProtocol::Node do
    it "keeps higher versions and ignores lower ones" do
      node = described_class.new(0, view: { "k" => [2, "new"] })
      node.merge({ "k" => [1, "old"] }, 5)
      expect(node.view["k"]).to eq([2, "new"])
      node.merge({ "k" => [3, "newer"] }, 5)
      expect(node.view["k"]).to eq([3, "newer"])
    end

    it "breaks version ties the same way regardless of arrival order" do
      [[[1, "A"], [1, "B"]], [[1, "B"], [1, "A"]]].each do |first, second|
        node = described_class.new(0, view: { "k" => first })
        node.merge({ "k" => second }, 5)
        expect(node.view["k"]).to eq([1, "B"])
      end
    end

    it "records when a peer was heard on a rising heartbeat" do
      node = described_class.new(0)
      node.merge({ "hb:4" => [7, ""] }, 12)
      expect(node.last_heard[4]).to eq(12)
    end
  end

  describe "spread" do
    it "delivers an update to every live node" do
      cluster = GossipProtocol::Cluster.new(200, Random.new(1), heartbeats: false)
      cluster.set(0, "k", "v")
      expect(cluster.rounds_until_all_know("k", "v")).not_to be_nil
      expect(cluster.knows("k", "v")).to eq(200)
    end

    it "grows rounds slowly with cluster size" do
      rounds = lambda do |size|
        cluster = GossipProtocol::Cluster.new(size, Random.new(size), heartbeats: false)
        cluster.set(0, "k", "v")
        cluster.rounds_until_all_know("k", "v")
      end

      # 100x more nodes should need only a few more rounds, nowhere near 100x.
      expect(rounds.call(2000) - rounds.call(20)).to be <= 6
    end

    it "replaces an older value everywhere with a newer one" do
      cluster = GossipProtocol::Cluster.new(50, Random.new(2), heartbeats: false)
      cluster.set(0, "k", "v1")
      cluster.rounds_until_all_know("k", "v1")
      cluster.set(9, "k", "v2")
      expect(cluster.rounds_until_all_know("k", "v2")).not_to be_nil
    end

    it "converges when two writers update the same key" do
      # Regression for #54: both writes were version 1 and neither replaced the other, so
      # which value a node kept depended on who it heard from first, forever.
      cluster = GossipProtocol::Cluster.new(10, Random.new(1), fanout: 2, heartbeats: false)
      cluster.set(0, "leader", "A")
      cluster.set(5, "leader", "B")
      expect(cluster.rounds_until_all_know("leader", "B")).not_to be_nil
      expect(cluster.knows("leader", "A")).to eq(0)
    end

    it "spreads despite message loss and node crashes" do
      rng = Random.new(3)
      cluster = GossipProtocol::Cluster.new(300, rng, loss: 0.3, heartbeats: false)
      cluster.nodes[100...160].each { |node| node.alive = false }
      cluster.set(0, "k", "v")
      expect(cluster.rounds_until_all_know("k", "v", limit: 60)).not_to be_nil
    end

    it "sends two messages per node per round at fanout 1" do
      cluster = GossipProtocol::Cluster.new(100, Random.new(4), heartbeats: false)
      cluster.tick
      expect(cluster.messages).to eq(200) # fanout 1, push and pull
    end

    it "never picks the node itself as a peer" do
      cluster = GossipProtocol::Cluster.new(5, Random.new(5), fanout: 4, heartbeats: false)
      5.times do |node_id|
        expect(cluster.send(:random_peers, node_id)).not_to include(node_id)
      end
    end
  end

  describe "failure detection" do
    it "marks a crashed node as suspected by every live node" do
      cluster = GossipProtocol::Cluster.new(20, Random.new(6), timeout: 4)
      10.times { cluster.tick }
      cluster.nodes[3].alive = false
      20.times { cluster.tick }
      live_nodes = cluster.nodes.select(&:alive)
      expect(live_nodes.all? { |n| cluster.suspects(n.id).include?(3) }).to be(true)
    end

    it "suspects a node that died before its first heartbeat" do
      # Regression for #55: nobody had heard from node 3, so nobody tracked it, so nobody
      # could ever suspect it, however long it stayed silent.
      cluster = GossipProtocol::Cluster.new(6, Random.new(1), fanout: 2, timeout: 3)
      cluster.nodes[3].alive = false
      30.times { cluster.tick }
      live_nodes = cluster.nodes.select(&:alive)
      expect(live_nodes.all? { |n| cluster.suspects(n.id) == Set[3] }).to be(true)
    end

    it "never suspects healthy nodes when there is no message loss" do
      cluster = GossipProtocol::Cluster.new(20, Random.new(7), timeout: 8)
      30.times { cluster.tick }
      expect(cluster.nodes.all? { |n| cluster.suspects(n.id).empty? }).to be(true)
    end

    it "raises ArgumentError on bad configuration" do
      [
        [1, {}],
        [5, { fanout: 5 }],
        [5, { loss: 1.0 }],
        [5, { timeout: 0 }]
      ].each do |size, kwargs|
        expect { GossipProtocol::Cluster.new(size, Random.new(1), **kwargs) }.to raise_error(ArgumentError)
      end
    end
  end
end
