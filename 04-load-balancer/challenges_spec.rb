# frozen_string_literal: true

# Challenges for chapter 04. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit load_balancer.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Power of two random choices.
#   Add a PowerOfTwoChoices.new(rng) strategy: pick two different backends at random and return
#   the one with fewer active connections (relative to weight). With a single backend, return
#   it. It should balance almost as well as least connections without scanning everyone.
#
# Challenge 2 - Passive health checks.
#   Add LoadBalancer#report_request(backend, ok:) for REAL requests (not probes). After
#   `unhealthy_after` failed requests in a row, mark the backend unhealthy. A success resets
#   the streak. It does not mark a backend healthy again: that's still the probes' job.

require_relative "load_balancer"

RSpec.describe "Chapter 04 Challenges" do
  def backends(count)
    Array.new(count) { |i| Backend.new("b#{i}") }
  end

  describe "Challenge 1: Power of two random choices" do
    it "never picks the busier of two candidates" do
      pool = backends(2)
      pool[0].active = 9
      strategy = PowerOfTwoChoices.new(Random.new(1))
      expect(Array.new(50) { strategy.choose(pool) }).to all(be(pool[1]))
    end

    it "returns a single backend when only one exists" do
      pool = backends(1)
      expect(PowerOfTwoChoices.new(Random.new(1)).choose(pool)).to be(pool[0])
    end

    it "keeps load even when requests stay open" do
      balancer = LoadBalancer.new(backends(5), PowerOfTwoChoices.new(Random.new(2)))
      500.times { balancer.acquire } # never released: connections pile up
      actives = balancer.backends.map(&:active)
      expect(actives.max - actives.min).to be <= 3
    end

    it "spreads picks across all backends" do
      strategy = PowerOfTwoChoices.new(Random.new(3))
      pool = backends(4)
      picks = Array.new(400) { strategy.choose(pool).name }.tally
      expect(picks.size).to eq(4)
    end
  end

  describe "Challenge 2: Passive health checks" do
    let(:balancer) { LoadBalancer.new(backends(3), RoundRobin.new, unhealthy_after: 3) }
    let(:target) { balancer.backends[1] }

    it "marks a backend down after consecutive real failures" do
      3.times { balancer.report_request(target, ok: false) }
      expect(target.healthy).to be(false)
    end

    it "resets the failure streak on a success" do
      [false, false, true, false, false].each { |ok| balancer.report_request(target, ok: ok) }
      expect(target.healthy).to be(true)
    end

    it "does not revive a down backend on successes alone" do
      3.times { balancer.report_request(target, ok: false) }
      10.times { balancer.report_request(target, ok: true) }
      expect(target.healthy).to be(false)
    end
  end
end
