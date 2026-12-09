# frozen_string_literal: true

# Specs for tracing.rb.

require_relative "../tracing"

RSpec.describe DistributedTracing do
  TRACE_ID = "4bf92f3577b34da6a3ce929d0e0e4736"
  PARENT_ID = "00f067aa0ba902b7"

  def make_span(name, parent, start, end_time, error: false)
    DistributedTracing::Span.new(
      service: name,
      trace_id: TRACE_ID,
      span_id: name,
      parent_id: parent,
      sampled: true,
      start: start,
      end_time: end_time,
      error: error
    )
  end

  describe "header propagation" do
    it "round-trips a traceparent header" do
      context = DistributedTracing::SpanContext.new(trace_id: TRACE_ID, span_id: PARENT_ID, sampled: true)
      header = described_class.format_traceparent(context)
      expect(header).to eq("00-#{TRACE_ID}-#{PARENT_ID}-01")
      expect(described_class.parse_traceparent(header)).to eq(context)
    end

    it "treats the sampled flag as the lowest bit" do
      expect(described_class.parse_traceparent("00-#{TRACE_ID}-#{PARENT_ID}-00").sampled).to be(false)
      expect(described_class.parse_traceparent("00-#{TRACE_ID}-#{PARENT_ID}-03").sampled).to be(true)
    end

    it "ignores malformed or all-zero headers" do
      bad_headers = [
        nil,
        "",
        "garbage",
        "00-#{TRACE_ID.upcase}-#{PARENT_ID}-01",
        "00-#{TRACE_ID[0...-1]}-#{PARENT_ID}-01",
        "00-#{'0' * 32}-#{PARENT_ID}-01",
        "00-#{TRACE_ID}-#{'0' * 16}-01"
      ]
      bad_headers.each do |bad|
        expect(described_class.parse_traceparent(bad)).to be_nil
      end
    end
  end

  describe DistributedTracing::Tracer do
    it "keeps the trace_id and points at the parent on child spans" do
      tracer = described_class.new(Random.new(1))
      root = tracer.start("a", nil, 0)
      child = tracer.start("b", root.context, 1)
      expect(child.trace_id).to eq(root.trace_id)
      expect(child.parent_id).to eq(root.span_id)
      expect(root.parent_id).to be_nil
      expect(root.trace_id.length).to eq(32)
      expect(root.span_id.length).to eq(16)
    end

    it "starts a new trace when parent context is missing" do
      tracer = described_class.new(Random.new(1))
      first = tracer.start("a", nil, 0)
      second = tracer.start("b", nil, 0)
      expect(first.trace_id).not_to eq(second.trace_id)
    end

    it "inherits head sampling decision and drops unsampled spans" do
      tracer = described_class.new(Random.new(1), sample_rate: 0.0)
      root = tracer.start("a", nil, 0)
      child = tracer.start("b", root.context, 1)
      tracer.finish(child, 2)
      tracer.finish(root, 3)
      expect(child.sampled).to be(false)
      expect(tracer.spans).to eq([])
    end

    it "rejects an invalid sample_rate" do
      expect { described_class.new(Random.new(1), sample_rate: 1.5) }.to raise_error(ArgumentError)
    end

    it "groups finished spans by trace_id" do
      tracer = described_class.new(Random.new(1))
      3.times do
        root = tracer.start("a", nil, 0)
        tracer.finish(tracer.start("b", root.context, 0), 1)
        tracer.finish(root, 2)
      end
      expect(DistributedTracing.traces(tracer.spans).values.map(&:length).sort).to eq([2, 2, 2])
    end
  end

  describe ".critical_path" do
    it "follows sequential stages and the slowest parallel call" do
      # root calls auth, then (fast, slow) in parallel, then pay.
      trace = [
        make_span("root", nil, 0, 100),
        make_span("auth", "root", 5, 15),
        make_span("fast", "root", 15, 30),
        make_span("slow", "root", 15, 60),
        make_span("pay", "root", 60, 95)
      ]
      expect(described_class.critical_path(trace).map(&:service)).to eq(%w[root auth slow pay])
    end

    it "ignores zero-duration spans" do
      trace = [
        make_span("root", nil, 0, 20),
        make_span("auth", "root", 0, 5),
        make_span("db", "root", 5, 10),
        make_span("cache", "root", 12, 12)
      ]
      expect(described_class.critical_path(trace).map(&:service)).to eq(%w[root auth db])
    end

    it "recurses into children" do
      trace = [
        make_span("root", nil, 0, 50),
        make_span("svc", "root", 0, 45),
        make_span("db", "svc", 5, 40)
      ]
      expect(described_class.critical_path(trace).map(&:service)).to eq(%w[root svc db])
    end

    it "requires exactly one root span" do
      expect do
        described_class.critical_path([make_span("a", nil, 0, 1), make_span("b", nil, 0, 1)])
      end.to raise_error(ArgumentError)
    end
  end

  describe DistributedTracing::TailSampler do
    it "keeps error and slow traces while dropping normal ones when keep_rate is 0" do
      sampler = described_class.new(slow_ms: 100, keep_rate: 0.0, rng: Random.new(1))
      expect(sampler.keep?([make_span("r", nil, 0, 10, error: true)])).to be(true)
      expect(sampler.keep?([make_span("r", nil, 0, 150)])).to be(true)
      expect(sampler.keep?([make_span("r", nil, 0, 10)])).to be(false)
    end

    it "rejects invalid settings" do
      [0, -1, Float::NAN].each do |bad_slow|
        expect { described_class.new(slow_ms: bad_slow, keep_rate: 0.1, rng: Random.new(1)) }
          .to raise_error(ArgumentError)
      end

      [-0.1, 1.5, 5, Float::NAN].each do |bad_rate|
        expect { described_class.new(slow_ms: 100, keep_rate: bad_rate, rng: Random.new(1)) }
          .to raise_error(ArgumentError)
      end
    end

    it "accepts boundary keep_rates" do
      expect(described_class.new(slow_ms: 1, keep_rate: 0.0, rng: Random.new(1)).keep_rate).to eq(0.0)
      expect(described_class.new(slow_ms: 1, keep_rate: 1.0, rng: Random.new(1)).keep_rate).to eq(1.0)
    end
  end
end
