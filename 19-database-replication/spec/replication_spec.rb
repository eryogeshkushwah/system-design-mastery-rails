# frozen_string_literal: true

# Specs for replication.rb.

require_relative "../replication"

RSpec.describe DatabaseReplication do
  def build_db(mode, delays = [[10, 10], [100, 100]])
    replicas = delays.each_with_index.map { |d, i| DatabaseReplication::Replica.new("r#{i}", d) }
    DatabaseReplication::ReplicatedDatabase.new(replicas, mode, Random.new(1))
  end

  describe "writes" do
    it "counts LSNs up starting at 1" do
      database = build_db("async")
      expect((0...3).map { |n| database.write("k", n.to_s, n)[0] }).to eq([1, 2, 3])
    end

    it "acknowledges based on replication mode" do
      { "async" => 0, "semi-sync" => 10, "sync" => 100 }.each do |mode, expected|
        expect(build_db(mode).write("k", "v", 0)[1]).to eq(expected)
      end
    end

    it "delivers entries in log order" do
      database = build_db("async", [[1, 200]])
      50.times { |n| database.write("k", n.to_s, n) }
      arrivals = database.replicas[0].arrivals
      expect(arrivals).to eq(arrivals.sort)
    end

    it "raises ArgumentError on invalid configuration" do
      expect { build_db("quorum") }.to raise_error(ArgumentError)
      expect { DatabaseReplication::ReplicatedDatabase.new([], "async", Random.new(1)) }.to raise_error(ArgumentError)
    end
  end

  describe "reads" do
    it "returns the old value from a lagging replica" do
      database = build_db("async")
      database.write("k", "old", 0)
      database.write("k", "new", 500)
      slow = database.replicas[1]
      expect(database.read("k", slow, 550)).to eq(%w[old r1])
      expect(database.read("k", slow, 650)).to eq(%w[new r1])
    end

    it "never returns stale data when given a freshness token" do
      database = build_db("async")
      lsn, = database.write("k", "mine", 0)
      value, source = database.read("k", database.replicas[1], 5, min_lsn: lsn)
      expect([value, source]).to eq(%w[mine primary])
    end

    it "lets a caught-up replica serve the token itself" do
      database = build_db("async")
      lsn, = database.write("k", "mine", 0)
      expect(database.read("k", database.replicas[0], 20, min_lsn: lsn)).to eq(%w[mine r0])
    end
  end

  describe "failover" do
    def run_writes(mode)
      database = build_db(mode)
      20.times { |n| database.write("k", n.to_s, n * 10) }
      database
    end

    it "loses acknowledged writes in async mode" do
      _, lost = run_writes("async").fail_over(195)
      expect(lost.length).to be > 0
    end

    it "loses nothing in semi-sync if the acknowledging replica survives" do
      promoted, lost = run_writes("semi-sync").fail_over(195)
      expect([promoted.name, lost]).to eq(["r0", []])
    end

    it "loses writes in semi-sync if the acknowledging replica dies too" do
      database = run_writes("semi-sync")
      _, lost = database.fail_over(195, survivors: [database.replicas[1]])
      expect(lost.length).to be > 0
    end

    it "never loses acknowledged writes in sync mode" do
      database = run_writes("sync")
      [nil, [database.replicas[0]], [database.replicas[1]]].each do |survivors|
        expect(database.fail_over(195, survivors: survivors)[1]).to eq([])
      end
    end

    it "raises ArgumentError when no replica survives" do
      expect { run_writes("async").fail_over(100, survivors: []) }.to raise_error(ArgumentError)
    end
  end
end
