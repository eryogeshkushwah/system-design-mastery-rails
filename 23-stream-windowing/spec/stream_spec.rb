# frozen_string_literal: true

# Specs for stream.rb.

require_relative "../stream"

RSpec.describe StreamWindowing do
  def at(event_time, arrival_time = nil)
    StreamWindowing::Event.new(event_time, arrival_time.nil? ? event_time : arrival_time)
  end

  def feed(counter, *events)
    events.flat_map { |event| counter.process(event) }
  end

  describe "windows" do
    it "assigns events to tumbling window edges" do
      counter = StreamWindowing::WindowedCount.new(60)
      results = feed(counter, at(0), at(59.9), at(60), at(125))
      expect(results.map { |r| [r.window_start, r.total] }).to eq([[0, 2], [60, 1]])
    end

    it "rejects bad configuration with ArgumentError" do
      [
        -> { StreamWindowing::WindowedCount.new(0) },
        -> { StreamWindowing::WindowedCount.new(60, max_delay: -1) },
        -> { StreamWindowing::WindowedCount.new(60, allowed_lateness: -1) }
      ].each do |make|
        expect { make.call }.to raise_error(ArgumentError)
      end
    end

    it "fires every open window on flush and frees state" do
      counter = StreamWindowing::WindowedCount.new(60, max_delay: 1000)
      expect(feed(counter, at(10), at(70))).to eq([])
      expect(counter.flush(80).map(&:window_start)).to eq([0, 60])
      expect(counter.totals).to eq({}) # state freed
    end
  end

  describe "watermarks" do
    it "waits for the watermark before firing a window" do
      counter = StreamWindowing::WindowedCount.new(60, max_delay: 5)
      expect(feed(counter, at(30), at(64))).to eq([]) # watermark 59: not yet
      expect(feed(counter, at(65)).map(&:total)).to eq([1]) # watermark 60
    end

    it "counts out-of-order events within max_delay in the first result" do
      counter = StreamWindowing::WindowedCount.new(60, max_delay: 10)
      results = feed(counter, at(58), at(62), at(55, 63), at(71))
      expect(results[0].total).to eq(2)
      expect(results[0].update).to be(false)
    end

    it "never moves the watermark backwards" do
      counter = StreamWindowing::WindowedCount.new(60, max_delay: 5)
      feed(counter, at(100), at(20, 101))
      expect(counter.watermark).to eq(95)
    end
  end

  describe "lateness" do
    it "publishes a correction for a late event within allowed_lateness" do
      counter = StreamWindowing::WindowedCount.new(60, allowed_lateness: 120)
      feed(counter, at(10), at(70)) # window 0 fires with 1
      results = feed(counter, at(20, 90))
      expect(results).to eq([StreamWindowing::Result.new(0, 2, 90, true)])
    end

    it "drops too-late events and frees state" do
      counter = StreamWindowing::WindowedCount.new(60, allowed_lateness: 30)
      feed(counter, at(10), at(95)) # watermark 95 >= 60 + 30: window 0 freed
      expect(counter.totals).not_to have_key(0.0)
      expect(feed(counter, at(5, 96))).to eq([])
      expect(counter.dropped).to eq(1)
    end

    it "drops late events when allowed_lateness is zero" do
      counter = StreamWindowing::WindowedCount.new(60)
      feed(counter, at(10), at(61), at(30, 62))
      expect(counter.dropped).to eq(1)
    end
  end

  describe "processing time" do
    it "counts delayed events in their arrival minute" do
      counter = StreamWindowing::WindowedCount.new(60, use_event_time: false)
      results = feed(counter, at(50, 50), at(55, 70))
      results.concat(counter.flush(200)) # the tap from second 55 counts in minute 1
      expect(results.map { |r| [r.window_start, r.total] }).to eq([[0, 1], [60, 1]])
    end
  end

  describe "property" do
    it "makes every final count exact with enough allowed_lateness" do
      rng = Random.new(7)
      events = Array.new(3000) do
        t = rng.rand * 1000.0
        delay = rng.rand(2).zero? ? rng.rand * 2.0 : 100.0 + (rng.rand * 300.0)
        StreamWindowing::Event.new(t, t + delay)
      end.sort_by(&:arrival_time)

      truth = events.map { |e| (e.event_time / 60).floor * 60.0 }.tally
      counter = StreamWindowing::WindowedCount.new(60, max_delay: 2, allowed_lateness: 400)
      results = feed(counter, *events) + counter.flush(events.last.arrival_time)
      final = results.each_with_object({}) { |r, h| h[r.window_start] = r.total } # last result per window
      expect(counter.dropped).to eq(0)
      expect(final).to eq(truth)
    end
  end
end
