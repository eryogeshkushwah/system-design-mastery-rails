# frozen_string_literal: true

# Challenges for chapter 06. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit message_queue.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - Extend a lease.
#   A slow but healthy worker needs more time. Add MessageQueue::Queue#extend(receipt, seconds) -> bool:
#   if the receipt is the latest one for its message, push its visible_at to now + seconds
#   and return true. A stale or unknown receipt returns false and changes nothing.
#
# Challenge 2 - Batch receive.
#   Add MessageQueue::Queue#receive_batch(max_messages) -> Array of up to max_messages messages,
#   oldest first, each hidden and receipted exactly as receive would. max_messages below 1
#   raises ArgumentError.

require_relative "message_queue"

RSpec.describe "Chapter 06 Challenges" do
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

  describe "Challenge 1: Extend a lease" do
    let(:clock) { fake_clock_class.new }
    let(:queue) { MessageQueue::Queue.new("q", 10, clock: clock) }

    before { queue.send("job") }

    it "keeps the message hidden longer when extended" do
      message = queue.receive
      clock.now = 9
      expect(queue.extend(message.receipt, 30)).to be(true)
      clock.now = 30
      expect(queue.receive).to be_nil
      clock.now = 39
      expect(queue.receive).not_to be_nil
    end

    it "rejects a stale receipt" do
      old = queue.receive
      clock.now = 11
      queue.receive # someone else holds it now
      expect(queue.extend(old.receipt, 100)).to be(false)
    end
  end

  describe "Challenge 2: Batch receive" do
    it "returns up to max_messages oldest first" do
      queue = MessageQueue::Queue.new("q", 10, clock: fake_clock_class.new)
      %w[a b c d e].each { |body| queue.send(body) }
      batch = queue.receive_batch(3)
      expect(batch.map(&:body)).to eq(%w[a b c])
      expect(batch.map(&:receipt).uniq.length).to eq(3)
      expect(queue.receive_batch(10).map(&:body)).to eq(%w[d e])
    end

    it "raises ArgumentError when max_messages is below 1" do
      expect { MessageQueue::Queue.new("q", 10).receive_batch(0) }.to raise_error(ArgumentError)
    end
  end
end
