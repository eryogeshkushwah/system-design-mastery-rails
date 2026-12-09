# frozen_string_literal: true

# Demo: trace a checkout request through 7 services, find the critical path, sample traces.
#
# SIMULATION: no real network. Each service is a method that "works" for a random time drawn
# from a seeded generator, then calls other services, passing a W3C traceparent header. Times are
# simulated milliseconds, not measurements. Output is the same on every run.

require_relative "tracing"

# Each service does its own work, then runs stages in order; calls inside a stage run in parallel.
TOPOLOGY = {
  "frontend" => [%w[auth], %w[cart recommendations pricing], %w[payment]],
  "cart" => [%w[inventory-db]]
}.freeze

WORK_MS = {
  "frontend" => 6,
  "auth" => 12,
  "cart" => 8,
  "inventory-db" => 18,
  "recommendations" => 90,
  "pricing" => 35,
  "payment" => 55
}.freeze

PAYMENT_FAILURE_RATE = 0.01
REQUESTS = 4_000
SLOW_MS = 260
HEAD_RATE = 0.10
TAIL_EXTRA = 0.05 # head: share sampled; tail: share of normal traces kept

def lognormal(rng, sigma: 0.3)
  u1 = 1.0 - rng.rand
  u2 = rng.rand
  z = Math.sqrt(-2.0 * Math.log(u1)) * Math.cos(2.0 * Math::PI * u2)
  Math.exp(sigma * z)
end

# Run one service: returns [finish_time, error]. Mirrors what instrumented code does.
def handle(tracer, timing, service, headers, now, speedup, broken)
  span = tracer.start(service, DistributedTracing.parse_traceparent(headers["traceparent"]), now)
  clock = now + WORK_MS[service] * lognormal(timing) * speedup.fetch(service, 1)
  error = (service == "payment") && (timing.rand < PAYMENT_FAILURE_RATE)
  TOPOLOGY.fetch(service, []).each do |stage|
    ends = []
    stage.each do |child|
      # Propagation: a well-behaved service forwards the context in the outgoing request.
      out = broken.include?(service) ? {} : { "traceparent" => DistributedTracing.format_traceparent(span.context) }
      finish_time, child_error = handle(tracer, timing, child, out, clock, speedup, broken)
      ends << finish_time
      error ||= child_error
    end
    clock = ends.max # a stage is done when its slowest parallel call is done
  end
  tracer.finish(span, clock, error: error)
  [clock, error]
end

def one_request(speedup: {}, broken: [])
  tracer = DistributedTracing::Tracer.new(Random.new(1))
  finish_time, = handle(tracer, Random.new(24), "frontend", {}, 0.0, speedup, broken)
  [tracer.spans, finish_time]
end

def depth(span, by_id)
  by_id.key?(span.parent_id) ? 1 + depth(by_id[span.parent_id], by_id) : 0
end

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def main
  puts "SIMULATION: one checkout request fans out to 7 services; times are simulated ms"
  puts

  spans, total = one_request
  by_id = spans.each_with_object({}) { |s, h| h[s.span_id] = s }
  path = DistributedTracing.critical_path(spans)
  root = path.first

  puts "[1/4] One trace. Every span shares a trace ID, carried in a header like:"
  puts "      traceparent: #{DistributedTracing.format_traceparent(root.context)}"
  puts format("      %-22s%6s%6s   (* = critical path, # = 5 ms)", "span", "start", "took")
  spans.sort_by { |s| [s.start, s.end_time] }.each do |span|
    mark = path.include?(span) ? "*" : " "
    name = ("  " * depth(span, by_id)) + span.service
    bar = (" " * (span.start / 5.0).round) + ("#" * [1, (span.duration / 5.0).round].max)
    puts format("    %s %-22s%6.0f%6.0f   %s", mark, name, span.start, span.duration, bar)
  end
  puts

  off_path = spans.reject { |s| path.include?(s) }.max_by(&:duration)
  on_path = path[1..].max_by(&:duration)
  _, faster_off = one_request(speedup: { off_path.service => 0.5 })
  _, faster_on = one_request(speedup: { on_path.service => 0.5 })
  puts format("[2/4] Make one service twice as fast. Request took %.0f ms.", total)
  puts format("      %-16s (slowest span NOT on the critical path): %.0f ms", off_path.service, faster_off)
  puts format("      %-16s (slowest span on the critical path):     %.0f ms", on_path.service, faster_on)
  puts

  broken_spans, = one_request(broken: ["cart"])
  split = DistributedTracing.traces(broken_spans)
  puts "[3/4] The cart service forgets to forward the traceparent header"
  puts "      traces recorded: #{split.length} instead of 1"
  split.each do |trace_id, members|
    services = members.sort_by(&:start).map(&:service).join(", ")
    puts "      #{trace_id[0, 8]}...: #{services}"
  end
  puts

  puts "[4/4] #{format_commas(REQUESTS)} requests. Which traces does each sampling strategy keep?"
  timing = Random.new(7)
  head = DistributedTracing::Tracer.new(Random.new(2), sample_rate: HEAD_RATE)
  everything = DistributedTracing::Tracer.new(Random.new(3), sample_rate: 1.0)
  errors = 0
  slow = 0
  REQUESTS.times do
    replay = timing.dup # replay the same request through both tracers
    finish_time, error = handle(head, timing, "frontend", {}, 0.0, {}, [])
    handle(everything, replay, "frontend", {}, 0.0, {}, [])
    errors += 1 if error
    slow += 1 if finish_time >= SLOW_MS
  end
  tail = DistributedTracing::TailSampler.new(slow_ms: SLOW_MS, keep_rate: TAIL_EXTRA, rng: Random.new(4))
  kept_head = DistributedTracing.traces(head.spans).values
  kept_tail = DistributedTracing.traces(everything.spans).values.select { |t| tail.keep?(t) }
  puts "      #{errors} requests failed and #{slow} took #{SLOW_MS} ms or more."
  puts format("      %-34s%12s%13s%11s", "strategy", "traces kept", "errors kept", "slow kept")
  [
    [format("head: sample %.0f%% at the start", HEAD_RATE * 100), kept_head],
    [format("tail: errors + slow + %.0f%% of rest", TAIL_EXTRA * 100), kept_tail]
  ].each do |label, kept|
    kept_errors = kept.count { |t| t.any?(&:error) }
    kept_slow = kept.count { |t| t.map(&:end_time).max >= SLOW_MS }
    puts format("      %-34s%12s%9d / %d%7d / %d", label, format_commas(kept.length), kept_errors, errors, kept_slow, slow)
  end
  puts "      Tail sampling had to buffer all #{format_commas(everything.spans.length)} spans to decide."
  puts
  puts format("RESULT: halving %s saved %.0f ms; halving %s saved %.0f ms.",
              off_path.service, total - faster_off, on_path.service, total - faster_on)
  puts format("        Head sampling kept %d of %d failed requests; tail sampling kept all of them.",
              kept_head.count { |t| t.any?(&:error) }, errors)
end

main if __FILE__ == $PROGRAM_NAME
