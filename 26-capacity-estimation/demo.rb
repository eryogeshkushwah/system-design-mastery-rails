# frozen_string_literal: true

# Demo: estimate a URL shortener, then test Little's Law and the "stay under 70%" rule.
#
# SIMULATION: the arithmetic is exact, and the queues are simulated: requests arrive at random
# and wait for workers, using a seeded generator. Output is the same on every run.

require_relative "capacity"

# The URL shortener from mock interview 02: 100 million new links a month.
SHORTENER = CapacityEstimation::Assumptions.new(
  writes_per_day: 100e6 / 30,
  reads_per_write: 100,
  bytes_per_record: 500,
  retention_years: 5
)
REQUEST_TIME = 0.020 # seconds of work per redirect: a cache lookup plus network
POOL = 16 # workers in the pool compared with a single worker in part 3
LOADS = [0.5, 0.7, 0.8, 0.9, 0.95].freeze # utilizations tried in part 3
TARGET = 0.7 # the utilization to plan for at peak
REQUESTS = 50_000 # simulated requests per queue

def format_commas(number, decimals: 0)
  formatted = decimals.positive? ? format("%.#{decimals}f", number) : number.to_s
  whole, frac = formatted.split(".")
  whole = whole.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
  frac ? "#{whole}.#{frac}" : whole
end

def main
  puts "SIMULATION: the arithmetic is exact; the request queues are simulated with a seed"
  puts

  exact = CapacityEstimation.estimate(SHORTENER)
  rough = CapacityEstimation.estimate(SHORTENER, rough: true)
  assume = SHORTENER
  puts format("[1/3] A URL shortener: %g M new links a month, %g reads per write, %g bytes each,",
              assume.writes_per_day * 30 / 1e6, assume.reads_per_write, assume.bytes_per_record)
  puts format("      kept %g years. Exact arithmetic vs rounded to one digit (a day is 100,000 s):",
              assume.retention_years)
  puts format("      %-22s%10s%10s%9s", "", "exact", "rounded", "off by")

  rows = [
    ["writes per second", exact.writes_per_second, rough.writes_per_second, ""],
    ["reads per second", exact.reads_per_second, rough.reads_per_second, ""],
    [format("peak reads (x%g)", assume.peak_factor), exact.peak_reads_per_second, rough.peak_reads_per_second, ""],
    ["storage", exact.storage_bytes, rough.storage_bytes, "B"]
  ]
  worst = 0.0
  rows.each do |label, precise, shortcut, unit|
    off = shortcut / precise - 1
    worst = [worst, off.abs].max
    puts format("      %-22s%10s%10s%8.0f%%",
                label,
                CapacityEstimation.human(precise, unit: unit),
                CapacityEstimation.human(shortcut, unit: unit),
                off * 100)
  end
  puts

  peak = exact.peak_reads_per_second
  needed = CapacityEstimation.workers_needed(peak, REQUEST_TIME, target_utilization: TARGET)
  stats = CapacityEstimation.simulate_servers(peak, REQUEST_TIME, needed, REQUESTS * 4, Random.new(1))
  predicted = stats.arrival_rate * stats.average_latency
  puts format("[2/3] Little's Law: at %s redirects/s taking %.0f ms each, how many are in flight?",
              format_commas(peak.round), REQUEST_TIME * 1000)
  puts format("      predicted (rate x time): %s    measured from %s simulated requests: %s",
              format_commas(predicted, decimals: 1),
              format_commas(REQUESTS * 4),
              format_commas(stats.average_in_flight, decimals: 1))
  puts format("      Workers to plan for, %.0f%% busy at peak: %s x %g s / %g = %s (measured busy: %.0f%%)",
              TARGET * 100, format_commas(peak.round), REQUEST_TIME, TARGET, format_commas(needed),
              stats.utilization * 100)
  puts

  puts format("[3/3] Why %.0f%%? Average latency, as a multiple of the work itself, as workers get busier:",
              TARGET * 100)
  puts format("      %-8s%10s%13s%20s", "busy", "1 worker", "#{POOL} workers", "p99, #{POOL} workers")
  slowdown = {}
  LOADS.each do |load|
    row = [1, POOL].map do |workers|
      rate = load * workers / REQUEST_TIME # arrivals that keep them this busy
      CapacityEstimation.simulate_servers(rate, REQUEST_TIME, workers, REQUESTS, Random.new(2))
    end
    slowdown[load] = row[0].average_latency / REQUEST_TIME
    puts format("      %-8s%9.1fx%12.1fx%19.1fx",
                format("%.0f%%", load * 100),
                slowdown[load],
                row[1].average_latency / REQUEST_TIME,
                row[1].p99_latency / REQUEST_TIME)
  end
  puts

  puts format("RESULT: rounding every number to one digit changed no estimate by more than %.0f%%.", worst * 100)
  puts format("        Little's Law predicted %s requests in flight; the simulation measured %s.",
              format_commas(predicted, decimals: 1), format_commas(stats.average_in_flight, decimals: 1))
  high = LOADS.last
  low = LOADS.first
  puts format("        One worker at %.0f%% busy made requests take %.0fx their work time, at %.0f%% only %.0fx.",
              high * 100, slowdown[high], low * 100, slowdown[low])
end

main if __FILE__ == $PROGRAM_NAME
