# frozen_string_literal: true

# Challenges for chapter 23. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit stream.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Sliding windows.
#   "Taps in the last 60 seconds, updated every 30" needs windows that overlap. Add a `slide:`
#   keyword argument to StreamWindowing::WindowedCount (default: equal to size, which is the
#   tumbling behaviour you have now). Windows start at every multiple of `slide` and are `size`
#   long, so one event can belong to several windows. Reject slide <= 0 or slide > size with
#   ArgumentError.
#
# Challenge 2 - Session windows.
#   A "session" is a burst of activity separated from the next by a quiet gap. Add
#   StreamWindowing.sessions(times, gap:) -> Array of [first_time, last_time, count], sorted by
#   first_time. Two consecutive events (in time order) belong to the same session when they are
#   at most `gap` apart. The input may be out of order.

require_relative "stream"

RSpec.describe "Chapter 23 Challenges" do
  def at(event_time)
    StreamWindowing::Event.new(event_time, event_time)
  end

  describe "Challenge 1: Sliding windows" do
    it "counts one event in every window covering it" do
      counter = StreamWindowing::WindowedCount.new(60, slide: 30)
      counter.process(at(45))
      results = counter.flush(100)
      expect(results.map { |r| [r.window_start, r.total] }).to eq([[0, 1], [30, 1]])
    end

    it "fires overlapping windows in order" do
      counter = StreamWindowing::WindowedCount.new(60, slide: 30)
      results = [10, 40, 70, 95].flat_map { |time| counter.process(at(time)) }
      expect(results.map { |r| [r.window_start, r.total] }).to eq([[-30, 1], [0, 2], [30, 2]])
    end

    it "rejects invalid slide values" do
      [0, -5, 90].each do |slide|
        expect { StreamWindowing::WindowedCount.new(60, slide: slide) }.to raise_error(ArgumentError)
      end
    end
  end

  describe "Challenge 2: Session windows" do
    it "splits sessions on gaps larger than gap" do
      expect(StreamWindowing.sessions([1, 2, 3, 40, 41, 100], gap: 30)).to eq(
        [[1, 3, 3], [40, 41, 2], [100, 100, 1]]
      )
    end

    it "merges two sessions when a late event bridges the gap" do
      expect(StreamWindowing.sessions([0, 50], gap: 30)).to eq([[0, 0, 1], [50, 50, 1]])
      expect(StreamWindowing.sessions([0, 50, 25], gap: 30)).to eq([[0, 50, 3]])
    end

    it "returns an empty array for empty input" do
      expect(StreamWindowing.sessions([], gap: 30)).to eq([])
    end
  end
end
