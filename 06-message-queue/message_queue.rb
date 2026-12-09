# frozen_string_literal: true

# A message queue with at-least-once delivery, a dead-letter queue, and pub/sub fan-out.
#
# A *message queue* lets one part of a system (the *producer*) hand work to another (the
# *consumer*) without waiting for it. The producer drops a message in; a consumer takes it out
# later. If the consumer is slow or down, messages wait instead of being lost.
#
# Reading order:
#   1. MessageQueue::Message - the body plus delivery bookkeeping.
#   2. MessageQueue::Queue   - send, receive, delete. The key idea: receive HIDES a message,
#                              it doesn't remove it. Only delete (an *acknowledgement*, or ack)
#                              removes it.
#   3. MessageQueue::Topic   - publish once, copy into every subscribed queue (*fan-out*).
#
# Terms used below:
#   visibility timeout - how long a received message stays hidden. If the consumer doesn't
#                        delete it in time, it's assumed dead and the message reappears.
#   receipt            - a fresh token handed out with every receive. Deleting needs the
#                        latest one, so a consumer that lost its claim can't delete the message.
#   dead-letter queue  - where a message goes after failing too many times, so one bad
#                        message can't block or loop forever.
#   at-least-once      - every message is processed, but possibly more than once.

module MessageQueue
  DEFAULT_CLOCK = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

  # A queued message and its delivery metadata.
  class Message
    attr_accessor :id, :body, :receive_count, :visible_at, :receipt

    def initialize(id:, body:, receive_count: 0, visible_at: 0.0, receipt: "")
      @id = id
      @body = body
      @receive_count = receive_count
      @visible_at = visible_at
      @receipt = receipt
    end
  end

  # In-memory queue with visibility timeouts, receipt tokens, and optional dead-letter routing.
  class Queue
    attr_reader :name, :visibility_timeout, :max_receives, :dead_letter

    def initialize(name, visibility_timeout, max_receives: nil, dead_letter: nil, clock: DEFAULT_CLOCK)
      raise ArgumentError, "visibility_timeout must be > 0, got #{visibility_timeout}" if visibility_timeout <= 0
      if max_receives.nil? != dead_letter.nil?
        raise ArgumentError, "max_receives and dead_letter must be set together"
      end
      raise ArgumentError, "max_receives must be >= 1, got #{max_receives}" if !max_receives.nil? && max_receives < 1

      @name = name
      @visibility_timeout = visibility_timeout
      @max_receives = max_receives
      @dead_letter = dead_letter
      @clock = clock
      @messages = [] # oldest first
      @id_seq = 0
      @receipt_seq = 0
    end

    def send(body, message_id: nil)
      # A caller may pass its own id (a Topic does, so every copy shares one id).
      id = message_id || "#{@name}-#{@id_seq += 1}"
      @messages << Message.new(id: id, body: body)
      id
    end

    # Hand out the oldest visible message and hide it for `visibility_timeout` seconds.
    def receive
      now = @clock.call
      # A linear scan keeps this readable. Real queues keep visible messages in their own
      # structure so receive doesn't touch hidden ones.
      @messages.dup.each do |message|
        next if message.visible_at > now # someone else is working on it

        if !@max_receives.nil? && message.receive_count >= @max_receives
          # It has failed max_receives times already: park it instead of retrying forever.
          @messages.delete(message)
          @dead_letter.send(message.body, message_id: message.id)
          next
        end

        message.receive_count += 1
        message.visible_at = now + @visibility_timeout
        message.receipt = "r#{@receipt_seq += 1}" # earlier receipts are now stale
        return Message.new(
          id: message.id,
          body: message.body,
          receive_count: message.receive_count,
          visible_at: message.visible_at,
          receipt: message.receipt
        ) # a copy, not our record
      end
      nil
    end

    # Acknowledge a message. Returns false if the receipt is empty or stale (the message was
    # never received, was handed out again, or was already deleted): that consumer has no claim
    # and must not remove it.
    def delete(receipt)
      return false if receipt.nil? || receipt.empty?

      @messages.each_with_index do |message, idx|
        # Only the LATEST receipt counts. A late consumer may still ack if nobody else has
        # taken the message since; once it's handed out again, the old receipt is dead.
        if message.receipt == receipt
          @messages.delete_at(idx)
          return true
        end
      end
      false
    end

    def length
      @messages.length
    end
    alias size length
  end

  # Publish once; every subscribed queue gets its own copy and consumes at its own pace.
  class Topic
    attr_reader :name

    def initialize(name)
      @name = name
      @subscribers = []
      @id_seq = 0
    end

    def subscribe(queue)
      raise ArgumentError, "#{queue.name} is already subscribed to #{@name}" if @subscribers.include?(queue)

      @subscribers << queue
    end

    def publish(body)
      message_id = "#{@name}-#{@id_seq += 1}"
      @subscribers.each { |queue| queue.send(body, message_id: message_id) }
      message_id
    end
  end
end
