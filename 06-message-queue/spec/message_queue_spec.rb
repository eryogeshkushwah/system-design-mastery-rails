# frozen_string_literal: true

# Specs for message_queue.rb. Time is a FakeClock moved by hand.

require_relative "../message_queue"

RSpec.describe MessageQueue do
  let(:fake_clock_class) do
    Class.new do
      attr_accessor :now

      def initialize
        @now = 0.0
      end

      def call
        @now
      end
    end
  end

  describe MessageQueue::Queue do
    let(:clock) { fake_clock_class.new }
    let(:queue) { described_class.new("q", 10, clock: clock) }

    it "delivers messages oldest first" do
      %w[a b c].each { |body| queue.send(body) }
      expect(Array.new(3) { queue.receive.body }).to eq(%w[a b c])
    end

    it "returns nil when the queue is empty" do
      expect(queue.receive).to be_nil
    end

    it "hides a received message rather than removing it" do
      queue.send("a")
      queue.receive
      expect(queue.receive).to be_nil # hidden from everyone else
      expect(queue.length).to eq(1) # but still in the queue
    end

    it "removes an acknowledged message permanently" do
      queue.send("a")
      expect(queue.delete(queue.receive.receipt)).to be(true)
      clock.now = 100
      expect(queue.receive).to be_nil
      expect(queue.length).to eq(0)
    end

    it "makes an unacknowledged message reappear after the visibility timeout" do
      # The at-least-once property: a consumer that dies never loses a message.
      queue.send("a")
      first = queue.receive
      clock.now = 9.9
      expect(queue.receive).to be_nil
      clock.now = 10.0
      second = queue.receive
      expect([second.id, second.receive_count]).to eq([first.id, 2])
    end

    it "prevents a stale receipt from deleting a message held by another consumer" do
      queue.send("a")
      old = queue.receive
      clock.now = 11
      fresh = queue.receive
      expect(queue.delete(old.receipt)).to be(false)
      expect(queue.delete(fresh.receipt)).to be(true)
    end

    it "allows a late ack if nobody else took the message since" do
      queue.send("a")
      message = queue.receive
      clock.now = 50 # past the timeout, but no one else received it
      expect(queue.delete(message.receipt)).to be(true)
    end

    it "returns false for an unknown receipt" do
      expect(queue.delete("r999")).to be(false)
    end

    it "does not delete an unreceived message with an empty receipt" do
      queue.send("charge #1")
      expect(queue.delete("")).to be(false)
      expect(queue.length).to eq(1)
      received = queue.receive
      expect(received).not_to be_nil
      expect(received.body).to eq("charge #1")
    end

    it "moves a poison message to the dead-letter queue after max_receives" do
      dlq = described_class.new("dlq", 10, clock: clock)
      q = described_class.new("q", 10, max_receives: 2, dead_letter: dlq, clock: clock)
      message_id = q.send("bad")
      2.times do
        expect(q.receive).not_to be_nil
        clock.now += 10
      end
      expect(q.receive).to be_nil # third attempt: moved instead of delivered
      expect([q.length, dlq.length]).to eq([0, 1])
      expect(dlq.receive.id).to eq(message_id) # same id, for tracing
    end

    it "raises ArgumentError on bad configuration" do
      dlq = described_class.new("dlq", 10)
      [
        -> { described_class.new("q", 0) },
        -> { described_class.new("q", 10, max_receives: 3) },
        -> { described_class.new("q", 10, dead_letter: dlq) },
        -> { described_class.new("q", 10, max_receives: 0, dead_letter: dlq) }
      ].each do |make|
        expect { make.call }.to raise_error(ArgumentError)
      end
    end
  end

  describe MessageQueue::Topic do
    it "gives every subscriber its own copy with the same id" do
      topic = described_class.new("t")
      first = MessageQueue::Queue.new("a", 10)
      second = MessageQueue::Queue.new("b", 10)
      topic.subscribe(first)
      topic.subscribe(second)
      message_id = topic.publish("hello")
      expect(first.receive.id).to eq(message_id)
      expect(second.receive.id).to eq(message_id)
    end

    it "isolates acknowledgements between subscribers" do
      topic = described_class.new("t")
      first = MessageQueue::Queue.new("a", 10)
      second = MessageQueue::Queue.new("b", 10)
      topic.subscribe(first)
      topic.subscribe(second)
      topic.publish("hello")
      first.delete(first.receive.receipt)
      expect(second.length).to eq(1)
    end

    it "raises ArgumentError on duplicate subscription" do
      topic = described_class.new("t")
      queue = MessageQueue::Queue.new("a", 10)
      topic.subscribe(queue)
      expect { topic.subscribe(queue) }.to raise_error(ArgumentError)
    end
  end
end
