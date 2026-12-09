# frozen_string_literal: true

# Challenges for chapter 15. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit gossip.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Push-only gossip.
#   Give GossipProtocol::Cluster an optional mode: keyword argument: "push-pull" (default,
#   today's behaviour) or "push" (only the sender's view travels, one message per exchange).
#   Then measure it: push alone should need more rounds to reach everyone, because the last
#   few nodes are only found when someone happens to push to them.
#
# Challenge 2 - Declare the dead.
#   A suspected node might just be slow. Add GossipProtocol::Cluster#dead(observer) -> Set of
#   peers suspected for MORE than `confirm` extra rounds (a new optional Cluster keyword
#   argument, default 3). A peer whose heartbeat rises again stops being suspected and is never
#   declared dead.

require "set"
require_relative "gossip"

RSpec.describe "Chapter 15 Challenges" do
  def rounds_for(mode, seed)
    cluster = GossipProtocol::Cluster.new(300, Random.new(seed), heartbeats: false, mode: mode)
    cluster.set(0, "k", "v")
    cluster.rounds_until_all_know("k", "v")
  end

  describe "Challenge 1: Push-only gossip" do
    it "sends one message per exchange in push mode" do
      cluster = GossipProtocol::Cluster.new(100, Random.new(1), heartbeats: false, mode: "push")
      cluster.tick
      expect(cluster.messages).to eq(100)
    end

    it "is slower to reach everyone than push-pull" do
      push = (0...10).sum { |seed| rounds_for("push", seed) }
      push_pull = (0...10).sum { |seed| rounds_for("push-pull", seed) }
      expect(push).to be > push_pull
    end
  end

  describe "Challenge 2: Declare the dead" do
    it "declares a crashed node dead after confirmation" do
      cluster = GossipProtocol::Cluster.new(10, Random.new(2), timeout: 3, confirm: 3)
      10.times { cluster.tick }
      cluster.nodes[4].alive = false
      5.times { cluster.tick }
      expect(cluster.dead(0)).not_to include(4) # suspected, not yet confirmed
      10.times { cluster.tick }
      expect(cluster.dead(0)).to include(4)
    end

    it "never declares healthy nodes dead without loss" do
      cluster = GossipProtocol::Cluster.new(10, Random.new(3), timeout: 3, confirm: 3)
      40.times { cluster.tick }
      expect(cluster.dead(0)).to eq(Set.new)
    end
  end
end
