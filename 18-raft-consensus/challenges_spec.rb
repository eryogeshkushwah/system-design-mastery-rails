# frozen_string_literal: true

# Challenges for chapter 18. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit raft.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Wait for a commit.
#   Clients must only be told "done" after commit. Add
#   RaftConsensus::RaftCluster#wait_for_commit(leader_id, index, max_ticks: 20) -> Boolean:
#   tick until that leader's commit_index reaches index (true), or give up after max_ticks (false).
#
# Challenge 2 - Safe reads.
#   A cut-off old leader can serve stale data. Add RaftConsensus::RaftCluster#read(node_id) ->
#   Array of applied commands, but only if node_id is a leader that can currently reach a
#   majority (itself included). Otherwise return nil.

require_relative "raft"

RSpec.describe "Chapter 18 Challenges" do
  def elected(seed: 1)
    cluster = RaftConsensus::RaftCluster.new(5, Random.new(seed))
    cluster.run_until_leader(2000)
    [cluster, cluster.leaders[0][0]]
  end

  describe "Challenge 1: Wait for a commit" do
    it "returns true once committed" do
      cluster, leader = elected
      index = cluster.propose(leader, "set x=1")
      expect(cluster.wait_for_commit(leader, index, max_ticks: 20)).to be(true)
      expect(cluster.commit_index[leader]).to be >= index
    end

    it "returns false without a majority" do
      cluster, leader = elected
      others = cluster.nodes.map(&:id).reject { |id| id == leader }
      cluster.partition([leader, others[0]], others[1..])
      index = cluster.propose(leader, "set x=1")
      expect(cluster.wait_for_commit(leader, index, max_ticks: 20)).to be(false)
    end
  end

  describe "Challenge 2: Safe reads" do
    it "allows reads on a leader with a majority" do
      cluster, leader = elected
      cluster.wait_for_commit(leader, cluster.propose(leader, "set x=1"), max_ticks: 20)
      expect(cluster.read(leader)).to eq(["set x=1"])
    end

    it "refuses reads on a cut-off leader" do
      cluster, leader = elected
      others = cluster.nodes.map(&:id).reject { |id| id == leader }
      cluster.partition([leader, others[0]], others[1..])
      expect(cluster.read(leader)).to be_nil
    end

    it "refuses reads on followers" do
      cluster, leader = elected
      follower = (leader + 1) % 5
      expect(cluster.read(follower)).to be_nil
    end
  end
end
