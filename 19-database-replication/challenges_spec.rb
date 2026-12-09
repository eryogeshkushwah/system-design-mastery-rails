# frozen_string_literal: true

# Challenges for chapter 19. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit replication.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Wait instead of redirecting.
#   Sending every slightly-stale read to the primary can overload it. Add
#   DatabaseReplication::ReplicatedDatabase#read_wait(key, replica, now_ms, min_lsn, max_wait_ms) ->
#   [value, source, waited_ms]. If the replica reaches min_lsn within max_wait_ms, wait for it
#   and answer from the replica (waited_ms = how long you waited). Otherwise give up and read
#   from the primary after waiting max_wait_ms.
#
# Challenge 2 - Semi-sync that gives up.
#   MySQL's semi-sync falls back to async if no replica acknowledges in time. Give
#   DatabaseReplication::ReplicatedDatabase an optional semi_sync_timeout_ms: keyword argument and
#   a `fallbacks` reader. In semi-sync mode, if the first acknowledgement would arrive later than
#   now_ms + semi_sync_timeout_ms, acknowledge at now_ms + semi_sync_timeout_ms anyway and add 1
#   to `fallbacks`. Watch what that does to failover.

require_relative "replication"

RSpec.describe "Chapter 19 Challenges" do
  describe "Challenge 1: Wait instead of redirecting" do
    let(:db) do
      database = DatabaseReplication::ReplicatedDatabase.new(
        [DatabaseReplication::Replica.new("slow", [100, 100])],
        "async",
        Random.new(1)
      )
      database
    end
    let!(:lsn) { db.write("k", "mine", 0)[0] }

    it "waits for a replica that will catch up in time" do
      value, source, waited = db.read_wait("k", db.replicas[0], 40, lsn, 100)
      expect([value, source, waited]).to eq(["mine", "slow", 60])
    end

    it "gives up and asks the primary" do
      value, source, waited = db.read_wait("k", db.replicas[0], 40, lsn, 20)
      expect([value, source, waited]).to eq(["mine", "primary", 20])
    end

    it "does not wait when the replica is already fresh" do
      expect(db.read_wait("k", db.replicas[0], 150, lsn, 50)[2]).to eq(0)
    end
  end

  describe "Challenge 2: Semi-sync that gives up" do
    it "triggers fallback on slow replicas" do
      db = DatabaseReplication::ReplicatedDatabase.new(
        [DatabaseReplication::Replica.new("far", [300, 300])],
        "semi-sync",
        Random.new(1),
        semi_sync_timeout_ms: 50
      )
      _, acked = db.write("k", "v", 0)
      expect([acked, db.fallbacks]).to eq([50, 1])
    end

    it "does not trigger fallback on fast replicas" do
      db = DatabaseReplication::ReplicatedDatabase.new(
        [DatabaseReplication::Replica.new("near", [10, 10])],
        "semi-sync",
        Random.new(1),
        semi_sync_timeout_ms: 50
      )
      _, acked = db.write("k", "v", 0)
      expect([acked, db.fallbacks]).to eq([10, 0])
    end

    it "reopens the door to lost writes on failover" do
      db = DatabaseReplication::ReplicatedDatabase.new(
        [DatabaseReplication::Replica.new("far", [300, 300])],
        "semi-sync",
        Random.new(1),
        semi_sync_timeout_ms: 50
      )
      10.times { |n| db.write("k", n.to_s, n * 10) }
      expect(db.fail_over(200)[1].length).to be > 0
    end
  end
end
