# frozen_string_literal: true

# Capacity estimation: turn a few assumptions into load and storage, then check the rules.
#
# Every system design interview starts with "how big is this?". Nobody wants exact numbers. They
# want the right order of magnitude, quickly, and a design that follows from it. This file does
# the arithmetic, then tests the rules of thumb people use with it against simulations.
#
# Reading order:
#   1. CapacityEstimation::Assumptions / .estimate  - back-of-the-envelope arithmetic, exact or rough.
#   2. CapacityEstimation.simulate_servers          - requests queueing for N workers, from events.
#   3. CapacityEstimation.workers_needed            - Little's Law plus headroom.
#
# Terms used below:
#   QPS          - queries (requests) per second.
#   peak factor  - how much busier the busiest time is than the average.
#   latency      - the time one request takes, from arrival to answer.
#   worker       - anything that handles one request at a time: a thread, a process, a core.
#   utilization  - the share of time the workers are busy.
#   Little's Law - requests in flight = arrival rate x time each one spends in the system.

module CapacityEstimation
  SECONDS_PER_DAY = 86_400
  ROUGH_SECONDS_PER_DAY = 100_000 # the interview shortcut: about 10^5, easy to divide by

  # Product scale inputs used to derive load and storage.
  class Assumptions
    attr_reader :writes_per_day, :reads_per_write, :bytes_per_record, :retention_years, :peak_factor

    def initialize(writes_per_day:, reads_per_write:, bytes_per_record:, retention_years:, peak_factor: 2.0)
      @writes_per_day = writes_per_day
      @reads_per_write = reads_per_write
      @bytes_per_record = bytes_per_record
      @retention_years = retention_years
      @peak_factor = peak_factor # a common starting guess; measure it once you have real traffic
    end
  end

  Estimate = Data.define(:writes_per_second, :reads_per_second, :peak_reads_per_second, :storage_bytes)

  # Measured queue metrics from a server pool simulation.
  # average_in_flight is measured from events, NOT computed with Little's Law.
  QueueStats = Data.define(:arrival_rate, :average_latency, :p99_latency, :average_in_flight, :utilization)

  # Minimal binary min-heap for event-driven server availability tracking.
  class MinHeap
    def initialize(initial = [])
      @data = initial.dup
      heapify
    end

    def push(value)
      @data << value
      sift_up(@data.length - 1)
      self
    end

    def pop
      top = @data[0]
      last = @data.pop
      unless @data.empty?
        @data[0] = last
        sift_down(0)
      end
      top
    end

    private

    def heapify
      ((@data.length / 2) - 1).downto(0) { |i| sift_down(i) }
    end

    def sift_up(index)
      while index > 0
        parent = (index - 1) / 2
        break if @data[parent] <= @data[index]

        @data[parent], @data[index] = @data[index], @data[parent]
        index = parent
      end
    end

    def sift_down(index)
      n = @data.length
      loop do
        smallest = index
        left = 2 * index + 1
        right = left + 1
        smallest = left if left < n && @data[left] < @data[smallest]
        smallest = right if right < n && @data[right] < @data[smallest]
        break if smallest == index

        @data[index], @data[smallest] = @data[smallest], @data[index]
        index = smallest
      end
    end
  end
  private_constant :MinHeap

  module_function

  # 3,333,333 becomes 3,000,000: the precision you can carry in your head.
  def round_to_one_digit(value)
    return value if value <= 0

    magnitude = 10.0**Math.log10(value).floor
    (value / magnitude).round * magnitude
  end

  # The arithmetic. rough: true rounds every input to one digit first, as you would aloud.
  def estimate(assume, rough: false)
    inputs = [
      assume.writes_per_day,
      assume.reads_per_write,
      assume.bytes_per_record,
      assume.retention_years,
      assume.peak_factor
    ]
    raise ArgumentError, "every assumption must be positive" if inputs.min <= 0

    day = rough ? ROUGH_SECONDS_PER_DAY : SECONDS_PER_DAY
    writes = rough ? round_to_one_digit(assume.writes_per_day) : assume.writes_per_day.to_f
    ratio = rough ? round_to_one_digit(assume.reads_per_write) : assume.reads_per_write.to_f
    record_bytes = rough ? round_to_one_digit(assume.bytes_per_record) : assume.bytes_per_record.to_f

    writes_per_second = writes / day
    reads_per_second = writes_per_second * ratio
    days_kept = (rough ? 400 : 365) * assume.retention_years # 400: easy to multiply

    Estimate.new(
      writes_per_second: writes_per_second,
      reads_per_second: reads_per_second,
      peak_reads_per_second: reads_per_second * assume.peak_factor,
      storage_bytes: writes * days_kept * record_bytes
    )
  end

  # Requests arrive at random and wait for the first free worker (first come, first served).
  #
  # SIMULATION: arrival gaps and service times are drawn from exponential distributions, the
  # textbook model for independent users (an "M/M/c queue"). Real latency has longer tails.
  def simulate_servers(arrival_rate, service_time, workers, requests, rng)
    if arrival_rate <= 0 || service_time <= 0 || workers < 1 || requests < 1
      raise ArgumentError, "need arrival_rate > 0, service_time > 0, workers >= 1, requests >= 1"
    end

    free_at = MinHeap.new(Array.new(workers, 0.0))
    now = 0.0
    latencies = Array.new(requests)
    events = Array.new(requests * 2)

    requests.times do |i|
      now += -Math.log(1.0 - rng.rand) / arrival_rate # random gaps: requests don't arrive evenly
      work = -Math.log(1.0 - rng.rand) * service_time
      earliest_free = free_at.pop
      start = now > earliest_free ? now : earliest_free # wait if every worker is busy
      finish = start + work
      free_at.push(finish)
      latencies[i] = finish - now
      events[2 * i] = [now, 1]
      events[2 * i + 1] = [finish, -1] # one more in flight, later one fewer
    end

    events.sort!

    # Count requests in flight over time, straight from the events, so Little's Law is tested
    # against an independent measurement. Only while traffic is steady: skip the first 10% (the
    # run starts empty, a real server at peak doesn't) and stop at the last arrival (after it
    # the queue only drains). Measured over a whole run, the law would be true by arithmetic.
    window_start = 0.1 * now
    in_flight_area = 0.0
    busy_area = 0.0
    in_flight = 0

    (events.length - 1).times do |i|
      time, change = events[i]
      next_time = events[i + 1][0]
      in_flight += change
      span_end = next_time < now ? next_time : now
      span_start = time > window_start ? time : window_start
      span = span_end - span_start # the part inside the window
      if span > 0
        in_flight_area += in_flight * span
        busy_workers = in_flight < workers ? in_flight : workers
        busy_area += busy_workers * span # beyond `workers`, the rest wait
      end
    end

    window = now - window_start
    latencies.sort!

    QueueStats.new(
      arrival_rate: requests / now,
      average_latency: latencies.sum / requests,
      p99_latency: latencies[(0.99 * (requests - 1)).to_i],
      average_in_flight: in_flight_area / window,
      utilization: busy_area / (workers * window)
    )
  end

  # Little's Law gives the workers that are busy at peak; dividing by the target utilization
  # adds headroom, because queues grow fast as workers approach 100% busy (see the demo).
  def workers_needed(peak_qps, seconds_per_request, target_utilization: 0.7)
    if peak_qps <= 0 || seconds_per_request <= 0 || target_utilization <= 0 || target_utilization > 1
      raise ArgumentError, "need peak_qps > 0, seconds_per_request > 0, 0 < utilization <= 1"
    end

    # Use the written decimal values so a whole-number result cannot round up
    # to an extra worker, while a result genuinely above the boundary still can.
    qps = Rational(peak_qps.to_s)
    service_time = Rational(seconds_per_request.to_s)
    utilization = Rational(target_utilization.to_s)
    (qps * service_time / utilization).ceil
  end

  # 1_234_567 as "1.2 M", 3e12 bytes as "3.0 TB": the units an interviewer expects.
  def human(value, unit: "")
    prefixes = unit == "B" ? ["", "K", "M", "G", "T", "P"] : ["", "K", "M", "B", "T"]
    step = 0
    scaled = value.to_f
    while scaled.abs >= 1000 && step < prefixes.length - 1
      scaled /= 1000.0 # K, M, ... are steps of 1,000
      step += 1
    end

    number = nil
    loop do
      number = if step.zero?
                 format("%.0f", scaled).reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
               else
                 format("%.1f", scaled)
               end
      # A value below 1,000 can round up to 1,000 in the current unit.
      should_promote = number.delete(",").to_f.abs >= 1000
      break if !should_promote || step == prefixes.length - 1

      scaled /= 1000.0
      step += 1
    end

    "#{number} #{prefixes[step]}#{unit}".rstrip
  end
end
