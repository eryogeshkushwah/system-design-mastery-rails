# frozen_string_literal: true

# Challenges for chapter 10. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit leader_election.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Check quorum.
#   A leader cut off from the majority keeps believing it leads (see the demo). Give
#   LeaderElection::Cluster an optional check_quorum: keyword argument (default false). When
#   true, a leader that hasn't been able to reach a majority (itself included) for longer than
#   the maximum election timeout steps down to follower.
#
# Challenge 2 - Count elections.
#   Add LeaderElection::Cluster#elections: how many times any node has become a candidate. Useful
#   for spotting a cluster that keeps re-electing (a sign timeouts are too short).

require_relative "leader_election"

RSpec.describe "Chapter 10 Challenges" do
  def build_elected(**kwargs)
    nodes = LeaderElection::Cluster.new(5, Random.new(1), **kwargs)
    nodes.run_until_leader(2000)
    nodes
  end

  describe "Challenge 1: Check quorum" do
    it "steps down a cut-off leader" do
      nodes = build_elected(check_quorum: true)
      (old, _), = nodes.leaders
      others = nodes.nodes.map(&:id).reject { |id| id == old }
      nodes.partition([old, others[0]], others[1..])
      60.times { nodes.tick } # 600 ms, double the longest election timeout
      expect(nodes.nodes[old].role).not_to eq(LeaderElection::Role::LEADER)
    end

    it "keeps a healthy leader" do
      nodes = build_elected(check_quorum: true)
      (old, _), = nodes.leaders
      100.times { nodes.tick }
      expect(nodes.leaders[0][0]).to eq(old)
    end

    it "is off by default" do
      nodes = build_elected
      (old, _), = nodes.leaders
      others = nodes.nodes.map(&:id).reject { |id| id == old }
      nodes.partition([old, others[0]], others[1..])
      60.times { nodes.tick }
      expect(nodes.nodes[old].role).to eq(LeaderElection::Role::LEADER)
    end
  end

  describe "Challenge 2: Count elections" do
    it "counts candidacies" do
      nodes = build_elected
      first = nodes.elections
      expect(first).to be >= 1
      (leader, _), = nodes.leaders
      nodes.nodes[leader].alive = false
      nodes.run_until_leader(2000)
      expect(nodes.elections).to be > first
    end
  end
end
