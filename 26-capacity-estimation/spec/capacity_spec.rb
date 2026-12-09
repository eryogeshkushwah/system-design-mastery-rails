# frozen_string_literal: true

# Specs for capacity.rb.

require_relative "../capacity"

RSpec.describe CapacityEstimation do
  SHORTENER = CapacityEstimation::Assumptions.new(
    writes_per_day: 100e6 / 30,
    reads_per_write: 100,
    bytes_per_record: 500,
    retention_years: 5
  )

  describe "estimate and rounding" do
    it "matches a hand calculation" do
      result = described_class.estimate(SHORTENER)
      expect(result.writes_per_second).to be_within(1e-6).of(100e6 / 30 / 86_400)
      expect(result.reads_per_second).to be_within(1e-6).of(result.writes_per_second * 100)
      expect(result.peak_reads_per_second).to be_within(1e-6).of(result.reads_per_second * 2)
      expect(result.storage_bytes).to be_within(1e-3).of(100e6 / 30 * 365 * 5 * 500)
    end

    it "uses the interview shortcuts when rough: true" do
      rough = described_class.estimate(SHORTENER, rough: true)
      expect(rough.writes_per_second).to eq(3_000_000.0 / 100_000) # a day is 10^5 s
      expect(rough.storage_bytes).to eq(3_000_000.0 * 400 * 5 * 500) # a year is 400 days
    end

    it "scales peak reads by peak_factor" do
      busy_evenings = CapacityEstimation::Assumptions.new(
        writes_per_day: 1e6,
        reads_per_write: 10,
        bytes_per_record: 100,
        retention_years: 1,
        peak_factor: 3.5
      )
      result = described_class.estimate(busy_evenings)
      expect(result.peak_reads_per_second).to be_within(1e-6).of(result.reads_per_second * 3.5)
    end

    it "rounds to one significant digit" do
      expect(described_class.round_to_one_digit(3_333_333)).to eq(3_000_000)
      expect(described_class.round_to_one_digit(86_400)).to eq(90_000)
      expect(described_class.round_to_one_digit(0.042)).to eq(0.04)
      expect(described_class.round_to_one_digit(7)).to eq(7)
    end

    it "keeps the rough estimate within the right order of magnitude" do
      exact = described_class.estimate(SHORTENER)
      rough = described_class.estimate(SHORTENER, rough: true)
      %i[writes_per_second reads_per_second peak_reads_per_second storage_bytes].each do |field|
        ratio = rough.public_send(field) / exact.public_send(field)
        expect(ratio).to be_between(0.5, 2.0).exclusive
      end
    end

    it "rejects non-positive assumptions" do
      base = { writes_per_day: 1e6, reads_per_write: 10, bytes_per_record: 100, retention_years: 1 }
      [{ writes_per_day: 0 }, { bytes_per_record: -1 }, { peak_factor: 0 }].each do |override|
        expect { described_class.estimate(CapacityEstimation::Assumptions.new(**base, **override)) }
          .to raise_error(ArgumentError)
      end
    end
  end

  describe ".simulate_servers" do
    it "satisfies Little's Law for any load and pool size" do
      # In flight = arrival rate x time in the system, measured independently from events.
      [[50, 0.01, 1], [800, 0.01, 10], [900, 0.02, 20], [40, 0.5, 30]].each_with_index do |(rate, work, workers), seed|
        stats = described_class.simulate_servers(rate, work, workers, 10_000, Random.new(seed))
        predicted = stats.arrival_rate * stats.average_latency
        expect(stats.average_in_flight / predicted).to be_within(0.03).of(1.0)
      end
    end

    it "measures utilization as offered work per worker" do
      stats = described_class.simulate_servers(600, 0.01, 10, 20_000, Random.new(3))
      expect(stats.utilization).to be_within(0.03).of(0.6)
    end

    it "counts busy workers rather than queued requests in utilization" do
      stats = described_class.simulate_servers(95, 0.01, 1, 20_000, Random.new(8))
      expect(stats.utilization).to be_within(0.03).of(0.95)
    end

    it "measures a short run only while traffic is steady" do
      # 2,000 requests of 1 s each: measuring start and drain would miss Little's Law by several percent.
      stats = described_class.simulate_servers(100, 1.0, 200, 2_000, Random.new(7))
      predicted = stats.arrival_rate * stats.average_latency
      expect(stats.average_in_flight / predicted).to be_within(0.03).of(1.0)
      expect(stats.utilization).to be_within(0.03).of(0.5)
    end

    it "follows the M/M/1 textbook curve for one worker" do
      # Theory says latency = work / (1 - busy): 2x at 50%, 5x at 80%.
      [[0.5, 2.0], [0.8, 5.0]].each do |busy, expected|
        stats = described_class.simulate_servers(busy / 0.01, 0.01, 1, 30_000, Random.new(4))
        expect(stats.average_latency / 0.01 / expected).to be_within(0.15).of(1.0)
      end
    end

    it "waits less in a bigger pool at the same utilization" do
      single = described_class.simulate_servers(90, 0.01, 1, 20_000, Random.new(5))
      pool = described_class.simulate_servers(90 * 16, 0.01, 16, 20_000, Random.new(5))
      expect(pool.average_latency * 3).to be < single.average_latency
    end

    it "rejects invalid queue settings" do
      [[0, 0.01, 1, 10], [10, 0, 1, 10], [10, 0.01, 0, 10], [10, 0.01, 1, 0]].each do |args|
        expect { described_class.simulate_servers(*args, Random.new(0)) }.to raise_error(ArgumentError)
      end
    end
  end

  describe ".workers_needed and .human" do
    it "adds headroom and rounds up" do
      expect(described_class.workers_needed(100, 0.1, target_utilization: 1.0)).to eq(10)
      expect(described_class.workers_needed(100, 0.1, target_utilization: 0.5)).to eq(20)
      expect(described_class.workers_needed(100, 0.1, target_utilization: 0.7)).to eq(15)
    end

    it "uses exact decimal inputs" do
      [
        [[7, 0.1, 0.7], 1],
        [[14, 0.1, 0.7], 2],
        [[3, 0.2, 0.6], 1],
        [[1, 0.7000000000000001, 0.7], 2]
      ].each do |(qps, time, target), expected|
        expect(described_class.workers_needed(qps, time, target_utilization: target)).to eq(expected)
      end
    end

    it "keeps simulated utilization near the planned target" do
      workers = described_class.workers_needed(1_000, 0.02, target_utilization: 0.7)
      stats = described_class.simulate_servers(1_000, 0.02, workers, 20_000, Random.new(6))
      expect(stats.utilization).to be <= 0.72
    end

    it "rejects invalid worker plans" do
      [[0, 0.1, 0.7], [100, 0, 0.7], [100, 0.1, 0], [100, 0.1, 1.5]].each do |qps, time, target|
        expect { described_class.workers_needed(qps, time, target_utilization: target) }
          .to raise_error(ArgumentError)
      end
    end

    it "formats human units" do
      expect(described_class.human(39)).to eq("39")
      expect(described_class.human(3_858)).to eq("3.9 K")
      expect(described_class.human(3.04e12, unit: "B")).to eq("3.0 TB")
      expect(described_class.human(6e9)).to eq("6.0 B")
      expect(described_class.human(999)).to eq("999")
    end

    it "promotes units after rounding" do
      expect(described_class.human(999.4)).to eq("999")
      expect(described_class.human(999.6)).to eq("1.0 K")
      expect(described_class.human(999_999)).to eq("1.0 M")
      expect(described_class.human(999_999, unit: "B")).to eq("1.0 MB")
      expect(described_class.human(-999_999)).to eq("-1.0 M")
    end
  end
end
