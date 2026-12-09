# frozen_string_literal: true

# Specs for raft.rb.

require_relative "../raft"

RSpec.describe RaftConsensus do
  def elected(seed: 1)
    cluster = RaftConsensus::RaftCluster.new(5, Random.new(seed))
    cluster.run_until_leader(2000)
    [cluster, cluster.leaders[0][0]]
  end

  def settle(cluster, ticks: 20)
    ticks.times { cluster.tick }
  end

  describe "replication" do
    it "delivers writes to every node in order and commits them" do
      cluster, leader = elected
      %w[a b c].each { |command| cluster.propose(leader, command) }
      settle(cluster)
      expect(cluster.applied.values).to all(eq(%w[a b c]))
      expect(cluster.commit_index.values.uniq).to eq([3])
    end

    it "accepts writes only on a leader" do
      cluster, leader = elected
      follower = (leader + 1) % 5
      expect(cluster.propose(follower, "x")).to be_nil
    end

    it "does not commit an entry until a majority stores it" do
      cluster, leader = elected
      others = cluster.nodes.map(&:id).reject { |id| id == leader }
      cluster.partition([leader, others[0]], others[1..])
      cluster.propose(leader, "x")
      settle(cluster, ticks: 3)
      expect(cluster.commit_index[leader]).to eq(0) # 2 copies of 5
    end

    it "catches up a lagging follower" do
      cluster, leader = elected
      lagging = (leader + 1) % 5
      cluster.nodes[lagging].alive = false
      5.times { |n| cluster.propose(leader, "w#{n}") }
      settle(cluster)
      cluster.nodes[lagging].alive = true
      settle(cluster)
      expect(cluster.applied[lagging]).to eq((0...5).map { |n| "w#{n}" })
    end
  end

  describe "safety" do
    it "overwrites an uncommitted entry on a crashed leader" do
      cluster, leader = elected
      cluster.propose(leader, "keep")
      settle(cluster)
      cluster.propose(leader, "lost")
      cluster.nodes[leader].alive = false
      cluster.run_until_leader(2000)
      new_leader = cluster.leaders[0][0]
      cluster.propose(new_leader, "won")
      settle(cluster)
      cluster.nodes[leader].alive = true
      settle(cluster)
      expect(cluster.logs[leader].map(&:command)).to eq(%w[keep won])
    end

    it "prevents a candidate with a shorter log from winning a vote" do
      cluster = RaftConsensus::RaftCluster.new(3, Random.new(2))
      cluster.logs[1] = [
        RaftConsensus::Entry.new(term: 1, command: "a"),
        RaftConsensus::Entry.new(term: 1, command: "b")
      ]
      voter = cluster.nodes[1]
      candidate = cluster.nodes[0]
      expect(cluster.send(:up_to_date?, candidate, voter)).to be(false)
      expect(cluster.send(:up_to_date?, voter, candidate)).to be(true)
    end

    it "lets a later last term beat a longer log" do
      cluster = RaftConsensus::RaftCluster.new(3, Random.new(3))
      cluster.logs[0] = [RaftConsensus::Entry.new(term: 3, command: "new")]
      cluster.logs[1] = [
        RaftConsensus::Entry.new(term: 1, command: "a"),
        RaftConsensus::Entry.new(term: 1, command: "b"),
        RaftConsensus::Entry.new(term: 1, command: "c")
      ]
      expect(cluster.send(:up_to_date?, cluster.nodes[0], cluster.nodes[1])).to be(true)
    end

    it "never breaks safety under chaos with the vote rule" do
      25.times do |seed|
        rng = Random.new(seed)
        cluster = RaftConsensus::RaftCluster.new(5, Random.new(seed + 100))
        300.times do |step|
          if (step % 5).zero?
            cluster.leaders.each do |leader_id, _|
              cluster.propose(leader_id, "s#{step}")
            end
          end
          roll = rng.rand
          if roll < 0.03
            cluster.nodes[rng.rand(cluster.nodes.length)].alive = false
          elsif roll < 0.06
            cluster.nodes.each { |node| node.alive = true }
          elsif roll < 0.08
            cluster.partition([0, 1], [2, 3, 4])
          elsif roll < 0.10
            cluster.heal
          end
          cluster.tick
        end
        expect(RaftConsensus.safety_violations(cluster)).to eq(0), "seed #{seed}"
      end
    end

    it "detects a divergence with safety_violations" do
      cluster = RaftConsensus::RaftCluster.new(3, Random.new(4))
      cluster.applied[0] = %w[a b]
      cluster.applied[1] = %w[a X]
      expect(RaftConsensus.safety_violations(cluster)).to eq(1)
    end

    it "reports the leader's role" do
      cluster, leader = elected
      expect(cluster.nodes[leader].role).to eq(LeaderElection::Role::LEADER)
    end
  end
end
