# frozen_string_literal: true

# Challenges for chapter 26. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Add the methods to
# CapacityEstimation in capacity.rb. Hints are in the README's "Challenges" section.
#
# Challenge 1 - Bandwidth.
#   Add CapacityEstimation.peak_bandwidth(assume) -> Float: bytes per second the servers send
#   at peak, if every read returns one whole record. For the URL shortener (7,716 peak reads a
#   second, 500 bytes each) that's about 3.9 MB/s.
#
# Challenge 2 - Little's Law, backwards.
#   Add CapacityEstimation.max_qps(workers, seconds_per_request, target_utilization: 0.7)
#   -> Float: the most requests per second a pool can take while staying at the target.
#   It must agree with workers_needed: max_qps(workers_needed(q, t, u), t, target_utilization: u) >= q.
#   Raise ArgumentError for workers < 1, seconds_per_request <= 0, or a target outside (0, 1].

require_relative "capacity"

RSpec.describe "Chapter 26 Challenges" do
  let(:shortener) do
    CapacityEstimation::Assumptions.new(
      writes_per_day: 100e6 / 30,
      reads_per_write: 100,
      bytes_per_record: 500,
      retention_years: 5
    )
  end

  describe "Challenge 1: Bandwidth" do
    it "equals peak reads per second times record size" do
      peak_reads = CapacityEstimation.estimate(shortener).peak_reads_per_second
      expect(CapacityEstimation.peak_bandwidth(shortener)).to be_within(1e-6).of(peak_reads * 500)
    end

    it "scales with larger records" do
      images = CapacityEstimation::Assumptions.new(
        writes_per_day: 1e6,
        reads_per_write: 50,
        bytes_per_record: 200_000,
        retention_years: 1
      )
      expect(CapacityEstimation.human(CapacityEstimation.peak_bandwidth(images), unit: "B")).to eq("231.5 MB")
    end
  end

  describe "Challenge 2: Little's Law, backwards" do
    it "computes the max QPS for a pool at its target" do
      expect(CapacityEstimation.max_qps(10, 0.1, target_utilization: 1.0)).to be_within(1e-6).of(100)
      expect(CapacityEstimation.max_qps(221, 0.02, target_utilization: 0.7)).to be_within(1e-6).of(7_735)
    end

    it "agrees with workers_needed in both directions" do
      [[7_716, 0.02, 0.7], [40, 1.5, 0.5], [1, 0.001, 0.9]].each do |qps, seconds, target|
        workers = CapacityEstimation.workers_needed(qps, seconds, target_utilization: target)
        expect(CapacityEstimation.max_qps(workers, seconds, target_utilization: target)).to be >= qps
        if workers > 1 # one worker fewer must fall short, or workers_needed overshot
          expect(CapacityEstimation.max_qps(workers - 1, seconds, target_utilization: target)).to be < qps
        end
      end
    end

    it "rejects invalid pool settings" do
      [[0, 0.1, 0.7], [10, 0, 0.7], [10, 0.1, 0], [10, 0.1, 1.2]].each do |workers, seconds, target|
        expect { CapacityEstimation.max_qps(workers, seconds, target_utilization: target) }
          .to raise_error(ArgumentError)
      end
    end
  end
end
