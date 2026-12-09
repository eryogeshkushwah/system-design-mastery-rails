# frozen_string_literal: true

# Demo: three load-balancing questions, answered by running them.
#
# SIMULATION: backends are objects in memory and time is a tick counter we advance ourselves.
# "Slow" and "dead" servers are simulated by how long a request takes and whether it succeeds.
# Output is the same on every run.

require_relative "load_balancer"

SLOW_TICKS = 150
SERVICE_TICKS = { "a" => 2, "b" => 2, "c" => 10 }.freeze

def part_weighted
  lb = LoadBalancer.new(
    [Backend.new("a", weight: 5), Backend.new("b"), Backend.new("c")],
    SmoothWeightedRoundRobin.new
  )
  picks = Array.new(70) { lb.acquire.name }
  longest = picks.chunk_while { |a, b| a == b }.map(&:length).max
  puts "[1/3] Weights a=5, b=1, c=1 with smooth weighted round robin"
  puts "      first 7 picks: #{picks.first(7).join(' ')}"
  puts "      after 70 picks: a=#{picks.count('a')} b=#{picks.count('b')} " \
       "c=#{picks.count('c')}; longest run of one server: #{longest}"
  puts
end

# 3 requests per tick. a and b take 2 ticks per request; c takes 10.
def run_slow_server(strategy_name)
  service_ticks = SERVICE_TICKS
  strategy = strategy_name == "round robin" ? RoundRobin.new : LeastConnections.new
  lb = LoadBalancer.new([Backend.new("a"), Backend.new("b"), Backend.new("c")], strategy)
  in_flight = [] # [finish_tick, backend]
  sent_to_c = 0
  peak_c = 0
  total_ticks = 0
  request_id = 0

  SLOW_TICKS.times do |tick|
    ready, in_flight = in_flight.partition { |finish, _| finish <= tick }
    ready.each { |_, backend| lb.release(backend) }

    3.times do
      backend = lb.acquire
      duration = service_ticks[backend.name]
      in_flight << [tick + duration, backend]
      request_id += 1
      total_ticks += duration
      sent_to_c += 1 if backend.name == "c"
    end
    peak_c = [peak_c, lb.backends[2].active].max
  end

  [sent_to_c.to_f / request_id, peak_c, total_ticks.to_f / request_id]
end

def part_slow_server
  slower = SERVICE_TICKS["c"] / SERVICE_TICKS["a"]
  puts "[2/3] Server c is #{slower}x slower than a and b. #{SLOW_TICKS * 3} requests:"
  puts format("      %-20s%10s%21s%10s", "strategy", "sent to c", "peak in flight on c", "avg time")
  averages = {}
  ["round robin", "least connections"].each do |name|
    share, peak, average = run_slow_server(name)
    averages[name] = average
    puts format("      %-20s%9.0f%%%21d%8.2f t", name, share * 100, peak, average)
  end
  puts
  averages
end

# c dies at tick 4 and comes back at tick 12. Health checks run every 2 ticks.
def part_failure
  backends = [Backend.new("a"), Backend.new("b"), Backend.new("c")]
  lb = LoadBalancer.new(backends, RoundRobin.new, unhealthy_after: 2, healthy_after: 2)
  rows = backends.each_with_object({}) { |b, h| h[b.name] = +"" }
  failed = 0
  marked_down = -1
  marked_up = -1

  20.times do |tick|
    c_alive = !(4...12).cover?(tick)
    if tick.even?
      backends.each do |backend|
        was_healthy = backend.healthy
        lb.report_health_check(backend, passed: backend.name != "c" || c_alive)
        if backend.name == "c" && was_healthy != backend.healthy
          if !backend.healthy
            marked_down = tick
          else
            marked_up = tick
          end
        end
      end
    end

    served = backends.each_with_object({}) { |b, h| h[b.name] = 0 }
    lost = backends.each_with_object({}) { |b, h| h[b.name] = 0 }
    3.times do
      backend = lb.acquire
      if backend.name == "c" && !c_alive
        lost["c"] += 1
      else
        served[backend.name] += 1
      end
      lb.release(backend)
    end
    failed += lost["c"]
    rows.each_key do |name|
      rows[name] << if lost[name] > 0
                      "x"
                    elsif served[name] > 0
                      served[name].to_s
                    else
                      "."
                    end
    end
  end

  puts "[3/3] 3 requests per tick. c dies at tick 4, recovers at tick 12."
  puts "      Health checks every 2 ticks; 2 failures to mark down, 2 passes to mark up."
  puts format("      %-6s%s", "tick", (0...20).map { |t| (t % 10).to_s }.join)
  rows.each do |name, row|
    puts format("      %-6s%s", name, row)
  end
  puts "      (digit = requests served, x = sent to a dead server, . = none)"
  puts
  [failed, marked_down, marked_up]
end

def main
  puts "SIMULATION: 3 backends behind one load balancer, time in ticks"
  puts
  part_weighted
  averages = part_slow_server
  failed, down, up = part_failure
  puts format("RESULT: least connections cut average request time from %.2f to %.2f ticks,",
              averages["round robin"], averages["least connections"])
  puts "        by sending less work to the slow server."
  puts "        c died at tick 4 but was marked down at tick #{down}: #{failed} requests hit it in between."
  puts "        It recovered at tick 12 and got traffic again from tick #{up}."
end

main if __FILE__ == $PROGRAM_NAME
