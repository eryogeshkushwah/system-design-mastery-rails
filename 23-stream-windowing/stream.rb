# frozen_string_literal: true

# Stream processing: counting events per minute when events arrive late and out of order.
#
# A *stream* never ends, so you can't wait for "all the data" before computing a result. Instead
# you cut it into *windows* (here: one per minute) and emit each window's result at some point.
# The hard part is deciding WHEN. A phone that was offline in a tunnel uploads its taps ten
# minutes late: do they count toward the minute they happened in, or the minute they arrived?
# And how long do you wait for stragglers before publishing the count?
#
# Reading order:
#   1. Event / Result                        - what flows in and what comes out.
#   2. StreamWindowing::WindowedCount#process - put an event in its window, move the watermark, fire windows.
#   3. StreamWindowing::WindowedCount#fire    - emit windows the watermark has passed; free expired state.
#
# Terms used below:
#   event time       - when the event happened, stamped by the device.
#   processing time  - when the event reached us. Always later, sometimes by minutes.
#   tumbling window  - fixed, non-overlapping intervals: [0, 60), [60, 120), ...
#   watermark        - the system's claim "I've probably seen every event older than this".
#                      Here: newest event time seen minus a fixed max_delay.
#   allowed lateness - how long after the watermark passes a window we still accept late
#                      events for it, emitting a corrected result each time.

require "set"

module StreamWindowing
  Event = Data.define(:event_time, :arrival_time, :value) do
    def initialize(event_time:, arrival_time:, value: 1)
      super(event_time: event_time, arrival_time: arrival_time, value: value)
    end
  end

  Result = Data.define(:window_start, :total, :emitted_at, :update)

  # Tumbling-window counter supporting event-time watermarks, allowed lateness, and corrections.
  class WindowedCount
    attr_reader :size, :max_delay, :allowed_lateness, :use_event_time,
                :watermark, :totals, :fired, :dropped, :peak_windows

    def initialize(size, max_delay: 0.0, allowed_lateness: 0.0, use_event_time: true)
      raise ArgumentError, "window size must be positive" if size <= 0
      if max_delay < 0 || allowed_lateness < 0
        raise ArgumentError, "max_delay and allowed_lateness can't be negative"
      end

      @size = size
      @max_delay = max_delay
      @allowed_lateness = allowed_lateness
      @use_event_time = use_event_time
      @watermark = -Float::INFINITY
      @totals = {}       # window start (Float) -> running total, while kept
      @fired = Set.new   # windows whose first result is already out
      @dropped = 0       # events that arrived after their window's state was freed
      @peak_windows = 0  # most windows held in memory at once
    end

    def process(event)
      now = event.arrival_time
      time = @use_event_time ? event.event_time : now
      # Normalize to Float so integer and float timestamps share the same Hash key.
      start = (time - (time % @size)).to_f
      results = []

      if start + @size + @allowed_lateness <= @watermark
        # Too late: we promised this window was finished and threw its state away.
        @dropped += 1
      else
        @totals[start] = @totals.fetch(start, 0) + event.value
        if @fired.include?(start) # late but allowed: publish the corrected total now
          results << Result.new(start, @totals[start], now, true)
        end
      end

      # The watermark trails the newest event time by max_delay, and never goes backwards.
      @watermark = [@watermark, time - @max_delay].max
      results.concat(fire(now))
      @peak_windows = [@peak_windows, @totals.size].max
      results
    end

    # End of input: every open window is complete. Real streams rarely end.
    def flush(now)
      @watermark = Float::INFINITY
      fire(now)
    end

    private

    def fire(now)
      results = []
      @totals.keys.sort.each do |start|
        end_time = start + @size
        if end_time <= @watermark && !@fired.include?(start)
          @fired.add(start) # first result: as complete as the watermark promises
          results << Result.new(start, @totals[start], now, false)
        end
        if end_time + @allowed_lateness <= @watermark
          # Past allowed lateness: free the state. Without this, memory grows forever.
          @totals.delete(start)
          @fired.delete(start)
        end
      end
      results
    end
  end
end
