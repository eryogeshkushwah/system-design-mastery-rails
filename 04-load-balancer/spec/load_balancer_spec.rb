# frozen_string_literal: true

# Specs for load_balancer.rb.

require_relative "../load_balancer"

RSpec.describe "LoadBalancer" do
  def three(strategy, **kwargs)
    LoadBalancer.new([Backend.new("a"), Backend.new("b"), Backend.new("c")], strategy, **kwargs)
  end

  def pick_names(lb, count)
    Array.new(count) do
      backend = lb.acquire
      name = backend.name
      lb.release(backend)
      name
    end
  end

  describe RoundRobin do
    it "takes turns in order" do
      expect(pick_names(three(described_class.new), 6)).to eq(%w[a b c a b c])
    end
  end

  describe LeastConnections do
    it "picks the backend with fewest requests in flight" do
      lb = three(described_class.new)
      first = lb.acquire
      second = lb.acquire # a and b are now busy
      expect([first.name, second.name]).to eq(%w[a b])
      expect(lb.acquire.name).to eq("c")
      lb.release(first)
      expect(lb.acquire.name).to eq("a") # a finished first, so it's free again
    end

    it "lets a bigger backend hold more in flight according to weight" do
      lb = LoadBalancer.new([Backend.new("big", weight: 3), Backend.new("small")], described_class.new)
      names = Array.new(8) { lb.acquire.name }.tally # nothing released
      expect(names).to eq("big" => 6, "small" => 2)
    end
  end

  describe SmoothWeightedRoundRobin do
    it "interleaves weights 5:1:1 instead of bursting" do
      lb = LoadBalancer.new(
        [Backend.new("a", weight: 5), Backend.new("b"), Backend.new("c")],
        described_class.new
      )
      expect(pick_names(lb, 7).join).to eq("aabacaa")
    end

    it "matches weights over the long run" do
      lb = LoadBalancer.new(
        [Backend.new("a", weight: 3), Backend.new("b", weight: 2), Backend.new("c")],
        described_class.new
      )
      expect(pick_names(lb, 600).tally).to eq("a" => 300, "b" => 200, "c" => 100)
    end
  end

  describe "health checks" do
    it "requires consecutive failures before marking down" do
      lb = three(RoundRobin.new, unhealthy_after: 2)
      c = lb.backends[2]
      lb.report_health_check(c, passed: false)
      expect(c.healthy).to be(true)
      lb.report_health_check(c, passed: false)
      expect(c.healthy).to be(false)
    end

    it "resets the failure streak on a passing check" do
      lb = three(RoundRobin.new, unhealthy_after: 2)
      c = lb.backends[2]
      [false, true, false].each { |passed| lb.report_health_check(c, passed: passed) }
      expect(c.healthy).to be(true)
    end

    it "skips unhealthy backends until they pass enough checks to recover" do
      lb = three(RoundRobin.new, unhealthy_after: 1, healthy_after: 2)
      c = lb.backends[2]
      lb.report_health_check(c, passed: false)
      expect(pick_names(lb, 30)).not_to include("c")
      lb.report_health_check(c, passed: true)
      expect(pick_names(lb, 30)).not_to include("c") # one pass isn't enough
      lb.report_health_check(c, passed: true)
      expect(pick_names(lb, 3)).to include("c")
    end

    it "raises IndexError when no backends are healthy" do
      lb = LoadBalancer.new([Backend.new("only")], RoundRobin.new, unhealthy_after: 1)
      lb.report_health_check(lb.backends[0], passed: false)
      expect { lb.acquire }.to raise_error(IndexError)
    end
  end

  describe "validation" do
    it "raises ArgumentError on bad configuration" do
      [
        -> { LoadBalancer.new([], RoundRobin.new) },
        -> { LoadBalancer.new([Backend.new("a"), Backend.new("a")], RoundRobin.new) },
        -> { three(RoundRobin.new, unhealthy_after: 0) },
        -> { Backend.new("a", weight: 0) }
      ].each do |make|
        expect { make.call }.to raise_error(ArgumentError)
      end
    end

    it "raises ArgumentError when releasing more than acquired" do
      lb = three(RoundRobin.new)
      expect { lb.release(lb.backends[0]) }.to raise_error(ArgumentError)
    end
  end
end
