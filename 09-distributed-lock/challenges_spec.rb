# frozen_string_literal: true

# Challenges for chapter 09. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit distributed_lock.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Re-entrant acquire.
#   If the same owner calls acquire() while it still holds an unexpired lease, extend that
#   lease to now + ttl and return it with the SAME token, instead of refusing. A different
#   owner is still refused.
#
# Challenge 2 - List active leases.
#   Add DistributedLock::LockService#active -> Hash of lock name to owner, for unexpired leases only.

require_relative "distributed_lock"

RSpec.describe "Chapter 09 Challenges" do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize
        @now = 0.0
      end

      def call
        @now
      end
    end
  end

  describe "Challenge 1: Re-entrant acquire" do
    it "extends the lease with the same token for the same owner" do
      clock = fake_clock_class.new
      locks = DistributedLock::LockService.new(clock: clock)
      first = locks.acquire("job", "A", 10)
      clock.now = 8
      again = locks.acquire("job", "A", 10)
      expect([again.token, again.expires_at]).to eq([first.token, 18])
    end

    it "still refuses other owners" do
      locks = DistributedLock::LockService.new(clock: fake_clock_class.new)
      locks.acquire("job", "A", 10)
      expect(locks.acquire("job", "B", 10)).to be_nil
    end
  end

  describe "Challenge 2: List active leases" do
    it "lists only unexpired leases" do
      clock = fake_clock_class.new
      locks = DistributedLock::LockService.new(clock: clock)
      locks.acquire("a", "A", 5)
      locks.acquire("b", "B", 50)
      clock.now = 10
      expect(locks.active).to eq({ "b" => "B" })
    end
  end
end
