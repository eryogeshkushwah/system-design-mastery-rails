# frozen_string_literal: true

# Specs for leader_election.rb.

require_relative "../leader_election"

RSpec.describe LeaderElection do
  def build_cluster(size: 5, seed: 1, **kwargs)
    LeaderElection::Cluster.new(size, Random.new(seed), **kwargs)
  end

  describe LeaderElection::Cluster do
    it "elects exactly one leader in a fresh cluster" do
      20.times do |seed|
        nodes = build_cluster(seed: seed)
        expect(nodes.run_until_leader(2000)).not_to be_nil
        expect(nodes.leaders.length).to eq(1)
      end
    end

    it "never elects two leaders in the same term" do
      # The core safety property, checked after every tick across many runs and a partition.
      10.times do |seed|
        nodes = build_cluster(seed: seed)
        300.times do |step|
          nodes.partition([0, 1], [2, 3, 4]) if step == 100
          nodes.heal if step == 200
          nodes.tick
          terms = nodes.leaders.map { |_, term| term }
          expect(terms.length).to eq(terms.uniq.length)
        end
      end
    end

    it "makes followers adopt the leader's term" do
      nodes = build_cluster
      nodes.run_until_leader(2000)
      10.times { nodes.tick }
      (_, term), = nodes.leaders
      expect(nodes.nodes.all? { |n| n.term == term }).to be(true)
    end

    it "replaces a crashed leader in a higher term" do
      nodes = build_cluster
      nodes.run_until_leader(2000)
      (old, old_term), = nodes.leaders
      nodes.nodes[old].alive = false
      expect(nodes.run_until_leader(2000)).not_to be_nil
      (new_id, new_term), = nodes.leaders
      expect(new_id).not_to eq(old)
      expect(new_term).to be > old_term
    end

    it "prevents a minority side from electing a leader" do
      nodes = build_cluster
      nodes.run_until_leader(2000)
      (leader, _), = nodes.leaders
      others = nodes.nodes.map(&:id).reject { |id| id == leader }
      nodes.partition([others[0], others[1]], [leader, others[2], others[3]])
      200.times { nodes.tick }
      expect(others.first(2).all? { |i| nodes.nodes[i].role != LeaderElection::Role::LEADER }).to be(true)
    end

    it "steps an old leader down after the partition heals" do
      nodes = build_cluster
      nodes.run_until_leader(2000)
      (old, _), = nodes.leaders
      others = nodes.nodes.map(&:id).reject { |id| id == old }
      nodes.partition([old, others[0]], others[1..])
      100.times { nodes.tick }
      expect(nodes.leaders.length).to eq(2) # both sides believe
      nodes.heal
      10.times { nodes.tick }
      expect(nodes.leaders.length).to eq(1)
      expect(nodes.nodes[old].role).to eq(LeaderElection::Role::FOLLOWER)
    end

    it "makes a candidate that meets a higher term step down" do
      # Raft, Figure 2: any message with a higher term turns the receiver into a follower of
      # that term. Before this rule the candidate kept campaigning on its stale term.
      cluster = described_class.new(5, Random.new(1))
      cluster.partition([0, 1], [2, 3, 4]) # it can't win, so no heartbeat will correct it
      candidate = cluster.nodes[0]
      voter = cluster.nodes[1]
      candidate.term = 2
      candidate.role = LeaderElection::Role::CANDIDATE
      candidate.voted_for = 0
      voter.term = 5
      cluster.send(:request_votes, candidate)
      expect([candidate.term, candidate.role, candidate.voted_for]).to eq(
        [5, LeaderElection::Role::FOLLOWER, nil]
      )
    end

    it "splits the vote when timeouts are identical" do
      expect(build_cluster(timeout_ms: [150, 150]).run_until_leader(2000)).to be_nil
    end

    it "elects itself when there is only a single node" do
      nodes = build_cluster(size: 1)
      expect(nodes.run_until_leader(1000)).not_to be_nil
    end

    it "raises ArgumentError on bad configuration" do
      [
        { timeout_ms: [0, 10] },
        { timeout_ms: [300, 150] },
        { timeout_ms: [150, 300], heartbeat_ms: 200 }
      ].each do |kwargs|
        expect { described_class.new(5, Random.new(1), **kwargs) }.to raise_error(ArgumentError)
      end
      expect { described_class.new(0, Random.new(1)) }.to raise_error(ArgumentError)
    end
  end
end
