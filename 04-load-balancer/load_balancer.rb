# frozen_string_literal: true

# A load balancer: three ways to pick a server, plus health checks that take dead ones out.
#
# A *load balancer* sits in front of several identical servers (*backends*) and sends each
# incoming request to one of them, so no single server is overwhelmed and one can fail without
# taking the whole service down.
#
# Reading order:
#   1. Backend                   - one server, and what the balancer tracks about it.
#   2. RoundRobin                - take turns.
#   3. LeastConnections          - send to whoever is least busy right now.
#   4. SmoothWeightedRoundRobin  - take turns, but bigger servers get more turns, spread out.
#   5. LoadBalancer              - applies a strategy to the healthy backends only.
#
# Terms used below:
#   active connections - requests a backend has started but not finished yet.
#   health check       - a small probe request ("are you alive?") sent on a timer.
#   threshold          - how many checks in a row must fail (or pass) before the balancer
#                        believes it. One failed check might just be a blip.

# One backend server and the state the load balancer tracks for it.
class Backend
  attr_accessor :name, :weight, :healthy, :active, :current_weight, :failed_checks, :passed_checks

  def initialize(name, weight: 1, healthy: true)
    raise ArgumentError, "#{name}: weight must be >= 1, got #{weight}" if weight < 1

    @name = name
    @weight = weight
    @healthy = healthy
    @active = 0
    @current_weight = 0 # running score, used only by SmoothWeightedRoundRobin
    @failed_checks = 0  # consecutive
    @passed_checks = 0  # consecutive
  end

  def healthy?
    @healthy
  end
end

# 1, 2, 3, 1, 2, 3... Ignores how busy each backend is.
class RoundRobin
  def initialize
    @turn = 0
  end

  def choose(backends)
    # When a backend drops out the list gets shorter and the rotation shifts a little.
    # Harmless: every healthy backend still gets an equal share over time.
    backend = backends[@turn % backends.length]
    @turn += 1
    backend
  end
end

# Pick the backend with the fewest requests in flight, relative to its weight.
#
# A slow backend finishes requests slowly, so its count stays high and it gets fewer new
# ones. It adapts to speed without ever measuring speed.
class LeastConnections
  def choose(backends)
    backends.min_by { |backend| backend.active.to_f / backend.weight }
  end
end

# Weights 5:1:1 give a 5:1:1 split, interleaved (a a b a c a a), not in bursts (aaaaabc).
#
# Each round every backend adds its weight to a running score. The highest score wins and
# pays back the total of all weights. Big weights win often, but never many times in a row.
class SmoothWeightedRoundRobin
  def choose(backends)
    total = backends.sum(&:weight)
    backends.each { |backend| backend.current_weight += backend.weight }
    winner = backends.max_by(&:current_weight)
    winner.current_weight -= total
    winner
  end
end

# Applies a routing strategy to the healthy backends only.
class LoadBalancer
  attr_reader :backends, :strategy, :unhealthy_after, :healthy_after

  def initialize(backends, strategy, unhealthy_after: 2, healthy_after: 2)
    raise ArgumentError, "need at least one backend" if backends.empty?

    names = backends.map(&:name)
    if names.uniq.length != names.length
      raise ArgumentError, "backend names must be unique: #{names.inspect}"
    end
    raise ArgumentError, "thresholds must be >= 1" if unhealthy_after < 1 || healthy_after < 1

    @backends = backends
    @strategy = strategy
    @unhealthy_after = unhealthy_after
    @healthy_after = healthy_after
  end

  def healthy_backends
    @backends.select(&:healthy)
  end

  # Choose a backend for a new request and count it as active.
  def acquire
    healthy = healthy_backends
    # Better to fail loudly than to send traffic to servers we believe are dead.
    raise IndexError, "no healthy backends" if healthy.empty?

    backend = @strategy.choose(healthy)
    backend.active += 1
    backend
  end

  # Call when a request finishes, successfully or not.
  def release(backend)
    if backend.active < 1
      raise ArgumentError, "#{backend.name} has no active requests to release"
    end

    backend.active -= 1
  end

  # Record one health-check result; flip the backend's state after enough in a row.
  def report_health_check(backend, passed:)
    if passed
      backend.passed_checks += 1
      backend.failed_checks = 0
      if !backend.healthy && backend.passed_checks >= @healthy_after
        backend.healthy = true
      end
    else
      backend.failed_checks += 1
      backend.passed_checks = 0
      if backend.healthy && backend.failed_checks >= @unhealthy_after
        backend.healthy = false
      end
    end
  end
end
