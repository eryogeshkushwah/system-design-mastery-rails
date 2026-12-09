# frozen_string_literal: true

# Design a chat app, end to end: ordered conversations, safe retries, at-least-once delivery.
#
# SIMULATION: the servers are one object, the network is method calls, and time is a number the
# caller moves forward. What's real is the logic, and two chapters are required unchanged:
#
#   send:    phone -> its connection server -> conversation log (the sequence number is set here)
#            retries are deduplicated by client_message_id (chapter 13)
#   deliver: one small notice per member -> that member's delivery queue (chapter 06)
#            the phone reads the notice, then the log, and only then acks the notice
#
# Terms used below:
#   sequence number   - a message's position in its conversation: 1, 2, 3... Assigned in ONE
#                       place, so every member sees the same order.
#   notice            - "conversation C has message N". A doorbell, not the message: the
#                       conversation log is the only source of truth.
#   client_message_id - an ID the phone picks for each message, reused on every resend.

# Require the chapters, never copy them.
require_relative "../../06-message-queue/message_queue"
require_relative "../../13-idempotency-and-retries/idempotency"

module Designs
  module ChatApp
    class PermissionError < RuntimeError; end

    ChatMessage = Data.define(:conversation, :seq, :sender, :text, :sent_at)

    # Conversation logs, a delivery queue per user, and retry deduplication.
    class ChatService
      attr_reader :inboxes, :dedupe_retries

      def initialize(server_clock_offsets, clock:, visibility_timeout: 30.0, dedupe_retries: true)
        raise ArgumentError, "need at least one connection server" if server_clock_offsets.empty?

        # Each connection server's clock is off by a little; offsets model that drift.
        @offsets = server_clock_offsets.dup
        @clock = clock
        @visibility_timeout = visibility_timeout
        @dedupe_retries = dedupe_retries # false only to show the demo's duplicates
        # A day is far longer than any phone keeps retrying one message.
        @retries = Idempotency::IdempotencyStore.new(ttl_seconds: 24 * 3600, clock: clock)
        @members = {}
        @logs = {} # message with seq n is at index n - 1
        @inboxes = {}
      end

      def create(conversation, members)
        raise ArgumentError, "conversation #{conversation.inspect} already exists" if @members.key?(conversation)
        if members.uniq.length != members.length || members.length < 2
          raise ArgumentError, "a conversation needs at least 2 distinct members"
        end

        @members[conversation] = members.dup
        @logs[conversation] = []
        members.each do |user|
          @inboxes[user] ||= MessageQueue::Queue.new("inbox-#{user}", @visibility_timeout, clock: @clock)
        end
      end

      # Post a message. A resend with the same client_message_id returns the original.
      def send_message(sender, conversation, text, client_message_id, via:)
        check_member!(sender, conversation)
        raise KeyError, "no connection server #{via.inspect}" unless @offsets.key?(via)
        return append_message(sender, conversation, text, via) unless @dedupe_retries

        # The key includes the sender: two phones may well pick the same ID.
        key = "#{conversation}/#{sender}/#{client_message_id}"
        @retries.handle(key, { text: text }) { append_message(sender, conversation, text, via) }
      end

      # Messages after `after_seq`, in order. How a phone catches up after any gap.
      def history(user, conversation, after_seq: 0)
        raise ArgumentError, "after_seq must be >= 0, got #{after_seq}" if after_seq < 0

        check_member!(user, conversation)
        @logs[conversation].drop(after_seq)
      end

      private

      def check_member!(user, conversation)
        raise KeyError, "no conversation #{conversation.inspect}" unless @members.key?(conversation)
        raise PermissionError, "#{user} is not in #{conversation.inspect}" unless @members[conversation].include?(user)
      end

      def append_message(sender, conversation, text, via)
        log = @logs[conversation]
        # The ONE place this conversation's order is decided. In production this counter
        # lives on whichever server owns the conversation, so it is never assigned twice.
        message = ChatMessage.new(
          conversation,
          log.length + 1,
          sender,
          text,
          @clock.call + @offsets[via]
        )
        log << message
        @members[conversation].each do |user|
          next if user == sender

          # Fan out a tiny notice, not the message: one copy of the text, in the log.
          @inboxes[user].send("", message_id: "#{conversation}##{message.seq}")
        end
        message
      end
    end

    # One user's device: shows every message exactly once, in order, whatever the queue does.
    class Phone
      attr_reader :user, :shown, :notices, :stale_notices, :log_reads

      def initialize(service, user)
        @service = service
        @user = user
        @shown = {} # conversation -> messages on screen
        @notices = 0 # notices handled, redeliveries included
        @stale_notices = 0 # notices for messages already on screen (dropped)
        @log_reads = 0
      end

      def send_message(conversation, text, client_message_id, via:)
        message = @service.send_message(@user, conversation, text, client_message_id, via: via)
        catch_up(conversation, message.seq) # your own message gets no notice
        message
      end

      # Handle every visible notice. If crashes returns true, the phone dies before acking.
      def sync(crashes: nil, &block)
        crash_fn = block || crashes || -> { false }
        inbox = @service.inboxes[@user]
        while (notice = inbox.receive)
          @notices += 1
          split_at = notice.id.rindex("#")
          conversation = notice.id[0...split_at]
          seq = notice.id[(split_at + 1)..].to_i
          unless catch_up(conversation, seq)
            # Redelivered, or covered by an earlier log read: at-least-once in action.
            @stale_notices += 1
          end
          return if crash_fn.call # dead before the ack: the queue hands this notice out again later

          inbox.delete(notice.receipt) # ack only once the messages are saved on the phone
        end
      end

      private

      # Make sure message `seq` is on screen. False if it already was.
      def catch_up(conversation, seq)
        screen = (@shown[conversation] ||= [])
        return false if seq <= screen.length

        # Read the log from the last message shown, not just message `seq`: that also fills
        # any gap left by a notice that's delayed, redelivered later or out of order.
        screen.concat(@service.history(@user, conversation, after_seq: screen.length))
        @log_reads += 1
        true
      end
    end
  end
end
