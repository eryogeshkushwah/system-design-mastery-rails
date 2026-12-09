# frozen_string_literal: true

# Specs for distributed_lock.rb. Time is a FakeClock moved by hand.

require_relative "../distributed_lock"

RSpec.describe DistributedLock do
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

  describe DistributedLock::LockService do
    let(:clock) { fake_clock_class.new }
    let(:locks) { described_class.new(clock: clock) }

    it "allows only one holder at a time" do
      expect(locks.acquire("x", "A", 10)).not_to be_nil
      expect(locks.acquire("x", "B", 10)).to be_nil
      expect(locks.holder("x")).to eq("A")
    end

    it "keeps different lock names independent" do
      expect(locks.acquire("x", "A", 10)).not_to be_nil
      expect(locks.acquire("y", "B", 10)).not_to be_nil
    end

    it "expires a lease after its TTL" do
      locks.acquire("x", "A", 10)
      clock.now = 9.99
      expect(locks.acquire("x", "B", 10)).to be_nil
      clock.now = 10
      expect(locks.acquire("x", "B", 10)).not_to be_nil
    end

    it "always increases tokens even across expiry" do
      first = locks.acquire("x", "A", 1)
      clock.now = 5
      second = locks.acquire("x", "B", 1)
      third = locks.acquire("y", "C", 1)
      expect(first.token).to be < second.token
      expect(second.token).to be < third.token
    end

    it "renews only a lease you still hold" do
      lease = locks.acquire("x", "A", 10)
      clock.now = 8
      renewed = locks.renew(lease, 10)
      expect(renewed.expires_at).to eq(18)
      clock.now = 30 # expired, and B takes it
      locks.acquire("x", "B", 10)
      expect(locks.renew(renewed, 10)).to be_nil
    end

    it "rejects non-positive TTL on renew without changing the lease" do
      [0, -5, -0.5].each do |ttl|
        c = fake_clock_class.new
        svc = described_class.new(clock: c)
        lease = svc.acquire("x", "A", 10)
        expect { svc.renew(lease, ttl) }.to raise_error(ArgumentError, "ttl must be > 0, got #{ttl}")
        # A rejected renewal must leave the original expiry and owner intact.
        c.now = 9.99
        expect(svc.holder("x")).to eq("A")
        expect(svc.acquire("x", "B", 10)).to be_nil
        c.now = 10
        expect(svc.holder("x")).to be_nil
      end
    end

    it "accepts a positive fractional TTL on renew" do
      lease = locks.acquire("x", "A", 10)
      clock.now = 8
      renewed = locks.renew(lease, 0.5)
      expect([renewed.name, renewed.owner, renewed.token]).to eq([lease.name, lease.owner, lease.token])
      expect(renewed.expires_at).to eq(8.5)
      clock.now = 8.49
      expect(locks.holder("x")).to eq("A")
      clock.now = 8.5
      expect(locks.holder("x")).to be_nil
    end

    it "cannot free someone else's lock with safe release" do
      stale = locks.acquire("x", "A", 10)
      clock.now = 11
      locks.acquire("x", "B", 10)
      expect(locks.release(stale)).to be(false)
      expect(locks.holder("x")).to eq("B")
    end

    it "frees your own lock on release" do
      lease = locks.acquire("x", "A", 10)
      expect(locks.release(lease)).to be(true)
      expect(locks.acquire("x", "B", 10)).not_to be_nil
    end

    it "shows the bug with unchecked release" do
      locks.acquire("x", "A", 10)
      clock.now = 11
      locks.acquire("x", "B", 10)
      locks.release_unchecked("x") # A's late "DEL" removes B's lock
      expect(locks.holder("x")).to be_nil
    end

    it "requires TTL to be positive on acquire" do
      expect { locks.acquire("x", "A", 0) }.to raise_error(ArgumentError)
    end
  end

  describe DistributedLock::FencedStorage do
    it "rejects older tokens after a newer write" do
      storage = described_class.new
      expect(storage.write("f", "new", token: 34)).to be(true)
      expect(storage.write("f", "old", token: 33)).to be(false)
      expect(storage.data["f"]).to eq("new")
    end

    it "accepts equal or newer tokens" do
      storage = described_class.new
      storage.write("f", "a", token: 5)
      expect(storage.write("f", "b", token: 5)).to be(true)
      expect(storage.write("f", "c", token: 6)).to be(true)
    end

    it "allows stale writes to win when token checks are disabled" do
      storage = described_class.new(check_tokens: false)
      storage.write("f", "new", token: 34)
      storage.write("f", "old", token: 33)
      expect(storage.data["f"]).to eq("old")
    end
  end
end
