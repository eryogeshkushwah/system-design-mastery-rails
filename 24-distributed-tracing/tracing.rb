# frozen_string_literal: true

# Distributed tracing: follow one request through many services, then find what made it slow.
#
# One click on "checkout" can touch ten services. When it takes two seconds, each service's own
# logs show only its own slice. A *trace* stitches the slices together: every service records a
# *span* (what it did, when it started and ended) tagged with the same *trace ID*, and passes
# that ID to every service it calls, in an HTTP header.
#
# Reading order:
#   1. DistributedTracing.format_traceparent / parse_traceparent - the W3C header carrying IDs.
#   2. DistributedTracing::Tracer#start / #finish                - create spans; children inherit.
#   3. DistributedTracing.critical_path                          - spans setting total latency.
#   4. DistributedTracing::TailSampler                           - keep interesting traces after.
#
# Terms used below:
#   span          - one unit of work in one service: name, start, end, error flag.
#   trace ID      - shared by every span of one request (32 hex characters).
#   span ID       - identifies one span (16 hex characters); a child stores its parent's.
#   head sampling - decide at the first service whether to record this trace; every other
#                   service obeys the "sampled" flag in the header.
#   tail sampling - record everything, decide after the trace is complete (keep errors).
#   critical path - the spans the request actually waited on; speeding up anything else
#                   can't make the request faster.

module DistributedTracing
  TRACEPARENT = /\A00-([0-9a-f]{32})-([0-9a-f]{16})-([0-9a-f]{2})\z/

  # What travels between services: just enough to attach a child span.
  SpanContext = Data.define(:trace_id, :span_id, :sampled)

  module_function

  def format_traceparent(context)
    flags = context.sampled ? "01" : "00"
    "00-#{context.trace_id}-#{context.span_id}-#{flags}" # version-trace-parent-flags
  end

  # Returns nil for a missing or malformed header: the receiver then starts a new trace.
  def parse_traceparent(header)
    match = TRACEPARENT.match(header || "")
    return nil if match.nil?
    # All-zero IDs can't identify anything.
    return nil if match[1] == "0" * 32 || match[2] == "0" * 16

    SpanContext.new(trace_id: match[1], span_id: match[2], sampled: (match[3].to_i(16) & 1) == 1)
  end

  # One unit of work inside one service.
  class Span
    attr_accessor :service, :trace_id, :span_id, :parent_id, :sampled, :start, :end_time, :error

    def initialize(service:, trace_id:, span_id:, parent_id:, sampled:, start:, end_time: 0.0, error: false)
      @service = service
      @trace_id = trace_id
      @span_id = span_id
      @parent_id = parent_id # nil: this span is the root of its trace
      @sampled = sampled
      @start = start
      @end_time = end_time
      @error = error
    end

    def context
      SpanContext.new(trace_id: @trace_id, span_id: @span_id, sampled: @sampled)
    end

    def duration
      @end_time - @start
    end
  end

  # Creates spans and collects the finished, sampled ones (a stand-in for a collector).
  class Tracer
    attr_reader :rng, :sample_rate, :spans

    def initialize(rng, sample_rate: 1.0)
      unless sample_rate >= 0.0 && sample_rate <= 1.0
        raise ArgumentError, "sample_rate must be between 0 and 1, got #{sample_rate}"
      end

      @rng = rng
      @sample_rate = sample_rate
      @spans = []
    end

    def start(service, parent, now)
      span_id = @rng.bytes(8).unpack1("H*")
      if parent.nil? # no usable header: this service starts a brand-new trace
        sampled = @rng.rand < @sample_rate # head sampling: decided once
        return Span.new(
          service: service,
          trace_id: @rng.bytes(16).unpack1("H*"),
          span_id: span_id,
          parent_id: nil,
          sampled: sampled,
          start: now
        )
      end

      # A child keeps the trace ID and obeys the parent's sampling decision.
      Span.new(
        service: service,
        trace_id: parent.trace_id,
        span_id: span_id,
        parent_id: parent.span_id,
        sampled: parent.sampled,
        start: now
      )
    end

    def finish(span, now, error: false)
      span.end_time = now
      span.error = error
      @spans << span if span.sampled # unsampled spans cost almost nothing: they're never sent
    end
  end

  def traces(spans)
    spans.group_by(&:trace_id)
  end

  # The spans the request waited on, in start order.
  #
  # Walk backwards from the end of a span: the child that finished last is what it was
  # waiting for at the end. Before that child started, it was waiting on whichever child
  # finished last before that moment, and so on. Recurse into each child the same way.
  def critical_path(trace)
    roots = trace.select { |s| s.parent_id.nil? }
    raise ArgumentError, "a trace needs exactly one root span, found #{roots.length}" if roots.length != 1

    children = trace.group_by(&:parent_id)
    waited_on(roots.first, children).sort_by(&:start)
  end

  def waited_on(span, children)
    path = [span]
    cursor = span.end_time
    loop do
      # A zero-duration call adds no wait and cannot advance the cursor.
      before = (children[span.span_id] || []).select { |c| c.start < c.end_time && c.end_time <= cursor }
      break if before.empty?

      child = before.max_by(&:end_time) # the last thing it waited for
      path.concat(waited_on(child, children))
      cursor = child.start # everything after this moment is explained
    end
    path
  end
  private_class_method :waited_on

  # Decide after a trace is complete: keep every error and every slow trace, plus a few.
  class TailSampler
    attr_reader :slow_ms, :keep_rate, :rng

    def initialize(slow_ms:, keep_rate:, rng:)
      raise ArgumentError, "slow_ms must be > 0, got #{slow_ms}" unless slow_ms > 0
      unless keep_rate >= 0.0 && keep_rate <= 1.0
        raise ArgumentError, "keep_rate must be between 0 and 1, got #{keep_rate}"
      end

      @slow_ms = slow_ms
      @keep_rate = keep_rate
      @rng = rng
    end

    def keep?(trace)
      root_duration = trace.map(&:end_time).max - trace.map(&:start).min
      return true if trace.any?(&:error) || root_duration >= @slow_ms

      @rng.rand < @keep_rate # a sample of normal traffic for baselines
    end
  end
end
