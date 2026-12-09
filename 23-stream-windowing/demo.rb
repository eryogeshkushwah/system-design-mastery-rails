# frozen_string_literal: true

# Demo: per-minute counts from phones that go offline and upload late.
#
# SIMULATION: 40,000 taps from a seeded generator, spread over 25 minutes. Most reach the server
# within 3 seconds, some within 40 seconds, and a few phones were offline (a tunnel, a flight)
# and upload 2 to 15 minutes late. We count taps per minute and compare with the true counts.
# Output is the same on every run.

require_relative "stream"

EVENTS = 40_000
SPAN = 1500
MEASURED = 1200
MINUTE = 60 # measure minutes 0 to 19
OFFLINE = 0.03
OFFLINE_DELAY = [120, 900].freeze # share of offline phones; their delay range, s
WAITS = [0, 5, 30, 120].freeze
LATENESS = [0, 120, 600, 900].freeze # seconds, tried in parts 2 and 3

def format_commas(number)
  number.to_s.reverse.gsub(/(\d{3})(?=\d)/, '\\1,').reverse
end

def uniform(rng, min_val, max_val)
  min_val + (rng.rand * (max_val - min_val))
end

def generate(seed: 23)
  rng = Random.new(seed)
  events = Array.new(EVENTS) do
    happened = uniform(rng, 0.0, SPAN.to_f)
    roll = rng.rand
    delay = if roll < 0.85
              uniform(rng, 0.1, 3.0) # normal network
            elsif roll < 1.0 - OFFLINE
              uniform(rng, 3.0, 40.0) # slow mobile network, retries
            else
              uniform(rng, OFFLINE_DELAY[0].to_f, OFFLINE_DELAY[1].to_f) # offline batch upload
            end
    StreamWindowing::Event.new(happened, happened + delay)
  end
  events.sort_by(&:arrival_time) # the order the server sees them
end

def run_stream(events, **options)
  counter = StreamWindowing::WindowedCount.new(MINUTE, **options)
  results = []
  events.each { |event| results.concat(counter.process(event)) }
  results.concat(counter.flush(events.last.arrival_time))
  [counter, results.select { |r| r.window_start < MEASURED }]
end

def format_compact_float(value)
  value == value.to_i ? value.to_i.to_s : format("%g", value)
end

def main
  events = generate
  truth = events.select { |e| e.event_time < MEASURED }
                .map { |e| (e.event_time / MINUTE).to_i }
                .tally
  total = truth.values.sum
  puts "SIMULATION: #{format_commas(EVENTS)} taps over #{SPAN / 60} minutes; " \
       "#{format('%.0f%%', OFFLINE * 100)} of them come from phones that were offline"
  puts "            and arrive #{format_compact_float(OFFLINE_DELAY[0] / 60.0)} to " \
       "#{format_compact_float(OFFLINE_DELAY[1] / 60.0)} minutes late. " \
       "Measured: minutes 0 to #{(MEASURED / 60) - 1} (#{format_commas(total)} taps)"
  puts

  _, by_arrival = run_stream(events, use_event_time: false)
  off = by_arrival.each_with_object({}) do |r, h|
    minute = (r.window_start / MINUTE).to_i
    h[minute] = r.total - truth.fetch(minute, 0)
  end
  moved = events.count do |e|
    e.event_time < MEASURED && (e.event_time / MINUTE).to_i != (e.arrival_time / MINUTE).to_i
  end
  worst = off.keys.max_by { |m| off[m].abs }
  puts "[1/3] Count by PROCESSING time (when each tap arrived)"
  puts "      #{format_commas(moved)} taps landed in a different minute than they happened in."
  puts "      worst minute: #{worst}, happened #{format_commas(truth[worst])}, " \
       "counted #{format_commas(truth[worst] + off[worst])}"
  puts

  puts "[2/3] Count by EVENT time. How long to wait for stragglers (max_delay)?"
  puts format("      %6s%24s%18s%9s", "wait", "first result complete", "published after", "missed")
  WAITS.each do |delay|
    _, results = run_stream(events, max_delay: delay)
    counted = results.sum(&:total)
    latency = results.sum { |r| r.emitted_at - r.window_start - MINUTE }.to_f / results.length
    puts format("      %4d s%22.2f%%%16.1f s%9s",
                delay,
                counted.to_f / total * 100,
                latency,
                format_commas(total - counted))
  end
  offline_note = OFFLINE.positive? ? " No wait catches the offline phones." : ""
  puts "      Longer waits make results more complete AND later.#{offline_note}"
  puts

  puts "[3/3] Wait 5 s, then accept late taps for a while (allowed lateness)"
  puts format("      %9s%24s%13s%9s%19s",
              "lateness", "final counts complete", "corrections", "missed", "minutes in memory")
  exact = false
  truth_by_start = truth.transform_keys { |m| (m * MINUTE).to_f }
  LATENESS.each do |lateness|
    counter, results = run_stream(events, max_delay: 5, allowed_lateness: lateness)
    final = results.each_with_object({}) { |r, h| h[r.window_start] = r.total } # last result per minute wins
    updates = results.count(&:update)
    missed = total - final.values.sum
    exact = missed.zero? && final == truth_by_start
    puts format("      %7d s%22.2f%%%13s%9s%19d",
                lateness,
                final.values.sum.to_f / total * 100,
                format_commas(updates),
                format_commas(missed),
                counter.peak_windows)
  end
  puts

  _, quick = run_stream(events, max_delay: 30)
  quick_pct = quick.sum(&:total).to_f / total
  puts "RESULT: counting by arrival time put #{format_commas(moved)} taps in the wrong minute."
  puts format("        Waiting 30 s made first results %.1f%% complete; accepting %s minutes of lateness",
              quick_pct * 100, format_compact_float(LATENESS.last / 60.0))
  puts "        made every count #{exact ? 'exact' : 'closer'}, by publishing corrections and keeping " \
       "more minutes in memory."
end

main if __FILE__ == $PROGRAM_NAME
