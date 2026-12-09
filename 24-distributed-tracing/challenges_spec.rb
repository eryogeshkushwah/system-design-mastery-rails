# frozen_string_literal: true

# Challenges for chapter 24. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Add the methods to
# DistributedTracing in tracing.rb. Hints are in the README's "Challenges" section.
#
# Challenge 1 - Self time.
#   A span's duration includes time spent waiting on its children. Add
#   DistributedTracing.self_time(trace) -> Hash{span_id => milliseconds the span spent NOT
#   waiting on any child}. Children can run in parallel and overlap: overlapping time counts once.
#
# Challenge 2 - Sampling from the trace ID.
#   Add DistributedTracing.should_sample?(trace_id, rate) -> Boolean, decided only from the
#   trace ID, so any service that sees the same trace ID makes the same decision with no
#   coordination. Over many random trace IDs it should keep about `rate` of them. rate 0 keeps
#   none, rate 1 keeps all.

require_relative "tracing"

RSpec.describe "Chapter 24 Challenges" do
  let(:trace_id) { "4bf92f3577b34da6a3ce929d0e0e4736" }

  def make_span(name, parent, start, end_time)
    DistributedTracing::Span.new(
      service: name,
      trace_id: trace_id,
      span_id: name,
      parent_id: parent,
      sampled: true,
      start: start,
      end_time: end_time
    )
  end

  describe "Challenge 1: Self time" do
    it "counts overlapping parallel children only once" do
      trace = [
        make_span("root", nil, 0, 100),
        make_span("a", "root", 10, 50),
        make_span("b", "root", 30, 70),
        make_span("c", "root", 80, 90)
      ]
      times = DistributedTracing.self_time(trace)
      expect(times["root"]).to eq(100 - 60 - 10) # children cover 10-70 and 80-90
      expect(times["a"]).to eq(40)
    end

    it "computes leaf and nested self time" do
      trace = [
        make_span("root", nil, 0, 50),
        make_span("svc", "root", 0, 45),
        make_span("db", "svc", 5, 40)
      ]
      expect(DistributedTracing.self_time(trace)).to eq("root" => 5, "svc" => 10, "db" => 35)
    end
  end

  describe "Challenge 2: Sampling from the trace ID" do
    it "makes the same decision for the same trace ID" do
      rng = Random.new(1)
      100.times do
        id = rng.bytes(16).unpack1("H*")
        expect(DistributedTracing.should_sample?(id, 0.3)).to eq(
          DistributedTracing.should_sample?(id, 0.3)
        )
      end
    end

    it "keeps roughly the requested rate" do
      rng = Random.new(2)
      ids = Array.new(5000) { rng.bytes(16).unpack1("H*") }
      kept = ids.count { |id| DistributedTracing.should_sample?(id, 0.1) }
      expect(kept).to be_between(400, 600)
      expect(ids.any? { |id| DistributedTracing.should_sample?(id, 0.0) }).to be(false)
      expect(ids.all? { |id| DistributedTracing.should_sample?(id, 1.0) }).to be(true)
    end
  end
end
