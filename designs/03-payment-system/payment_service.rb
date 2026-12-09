# frozen_string_literal: true

# Design a payment system, end to end: never charge twice, never lose a payment, reconcile.
#
# SIMULATION: the card provider is an object, the network is method calls that may "lose" a
# reply, and time is a number the caller moves forward. What's real is the logic, and three
# chapters are required unchanged:
#
#   pay:     shop -> payments API: retries deduplicated by Idempotency-Key (chapter 13)
#            -> ledger: a Requested event (chapter 14) -> a charge job on a queue (chapter 06)
#   charge:  worker takes the job -> card provider -> ledger: Succeeded -> ack the job
#            any crash or timeout before the ack: the job comes back and is tried again
#   check:   reconcile the ledger against the provider's own list of charges; refund extras
#
# Terms used below:
#   provider       - the Stripe-like company that actually moves money. We only ask it to.
#   ledger         - our append-only record of what happened to every payment. Never edited:
#                    a refund is a new event, not a change to an old one.
#   reconciliation - comparing two independent records of the same money (ours and the
#                    provider's) and explaining every difference.

require "set"

# Require the chapters, never copy them.
require_relative "../../06-message-queue/message_queue"
require_relative "../../13-idempotency-and-retries/idempotency"
require_relative "../../14-event-sourcing/event_sourcing"

module Designs
  module PaymentSystem
    # No reply from the provider. The charge may or may not have happened.
    class ProviderTimeout < RuntimeError; end

    Charge = Data.define(:id, :order, :payment, :amount)

    # SIMULATION of a Stripe-like API: honours Idempotency-Key; the network loses messages.
    class CardProvider
      attr_reader :charges, :refunded

      def initialize(lost_requests:, lost_replies:, rng:)
        @lost_requests = lost_requests
        @lost_replies = lost_replies
        @rng = rng
        @by_key = {}
        @charges = [] # the provider's own records: the other half of a recon
        @refunded = Set.new
      end

      def charge(key, order, payment, amount)
        # To the caller both losses look the same: no answer. Only one of them charged.
        raise ProviderTimeout, key if @rng.rand < @lost_requests

        charge = @by_key[key]
        if charge.nil?
          charge = Charge.new("ch_#{@charges.length + 1}", order, payment, amount)
          @by_key[key] = charge
          @charges << charge # the money moves here, whatever happens to the reply
        elsif [charge.order, charge.amount] != [order, amount]
          raise ArgumentError, "key #{key.inspect} was used with different parameters"
        end
        raise ProviderTimeout, key if @rng.rand < @lost_replies

        charge # a repeated key gets the original charge back, not a new one
      end

      def refund(charge)
        @refunded.add(charge.id)
      end
    end

    # The payments API, its ledger, its job queue and its worker.
    class PaymentService
      attr_reader :provider, :api_keys, :provider_keys, :timeout_means_failed, :ledger, :jobs, :order_of

      def initialize(provider, clock:, api_keys: true, provider_keys: true, timeout_means_failed: false,
                     visibility_timeout: 30.0)
        @provider = provider
        @api_keys = api_keys
        @provider_keys = provider_keys # false: the demo's bugs
        @timeout_means_failed = timeout_means_failed
        # 24 hours, the minimum Stripe documents for keeping its own keys.
        @requests = Idempotency::IdempotencyStore.new(ttl_seconds: 24 * 3600, clock: clock)
        # One stream per payment, and one per refunded charge.
        @ledger = EventSourcing::EventStore.new(kinds: %w[Requested Succeeded Failed Refunded])
        @jobs = MessageQueue::Queue.new("charge-jobs", visibility_timeout, clock: clock)
        @order_of = {} # payment ID -> order
      end

      # POST /payments. Returns the payment ID; a retry with the same key gets the same one.
      def pay(order, amount, idempotency_key)
        raise ArgumentError, "amount must be positive, got #{amount}" if amount <= 0
        return create_payment(order, amount) unless @api_keys

        @requests.handle(idempotency_key, { order: order, amount: amount }) { create_payment(order, amount) }
      end

      # A projection: state derived from events.
      def status(payment)
        @ledger.read(payment).last.kind
      end

      # Take one visible job and settle it. False if there was none.
      def work(crashes: nil, &block)
        crash_fn = block || crashes || -> { false }
        job = @jobs.receive
        return false if job.nil?

        payment, amount_text = job.body.split
        amount = amount_text.to_i
        version = @ledger.read(payment).length
        if status(payment) != "Requested"
          @jobs.delete(job.receipt) # settled by an earlier attempt: at-least-once
          return true
        end

        # THE key decision: the payment's own ID makes every attempt the same charge. A fresh
        # key per attempt asks the provider for a new charge each time the job comes back.
        key = @provider_keys ? payment : "#{payment}/attempt-#{job.receive_count}"
        begin
          @provider.charge(key, @order_of[payment], payment, amount)
        rescue ProviderTimeout
          if @timeout_means_failed # a guess, and wrong whenever the charge went through
            @ledger.append(payment, "Failed", amount, expected_version: version)
            @jobs.delete(job.receipt)
          end
          return true # otherwise leave the job: it comes back and retries with the same key
        end

        return true if crash_fn.call # died after charging, before recording: the job comes back

        begin
          # The version check (chapter 14): if another worker recorded this payment since
          # we read it (the job came back while we waited), don't record the money twice.
          @ledger.append(payment, "Succeeded", amount, expected_version: version)
        rescue EventSourcing::ConcurrencyError
          # its event stands; if it disagrees with ours, reconciliation will say so
        end
        @jobs.delete(job.receipt)
        true
      end

      # Charges the ledger can't explain. An order paid in the ledger keeps one charge.
      def reconcile
        # "Ever succeeded", not "last event": a later refund doesn't mean it was never paid.
        paid = Set.new
        @order_of.each do |payment, order|
          paid.add(order) if @ledger.read(payment).any? { |e| e.kind == "Succeeded" }
        end
        kept = Set.new
        problems = { "charged twice" => [], "charged, marked failed" => [] }
        @provider.charges.each do |charge|
          next if @provider.refunded.include?(charge.id)

          if !paid.include?(charge.order)
            problems["charged, marked failed"] << charge
          elsif kept.include?(charge.order)
            problems["charged twice"] << charge
          end
          kept.add(charge.order)
        end
        problems
      end

      # Give one charge's money back, once, however often this is called.
      #
      # A refund belongs to a charge, not a payment (a payment charged twice keeps one charge),
      # so it gets the charge's own stream. Expected version 0 makes the ledger itself refuse a
      # second refund, for good, where an idempotency key would be forgotten after a day.
      def refund(charge)
        if @order_of[charge.payment] != charge.order
          raise KeyError, "charge #{charge.id} is for a payment this ledger doesn't know"
        end

        stream = self.class.refund_stream(charge)
        return unless @ledger.read(stream).empty? # refunded and recorded already

        @provider.refund(charge) # before recording: a crash here is safe to retry
        begin
          @ledger.append(stream, "Refunded", charge.amount, expected_version: 0)
        rescue EventSourcing::ConcurrencyError
          # a concurrent call recorded the same refund first
        end
      end

      def self.refund_stream(charge)
        "refund/#{charge.id}" # one stream per refunded charge
      end

      private

      def create_payment(order, amount)
        payment = "pay_#{@order_of.length + 1}"
        @order_of[payment] = order
        @ledger.append(payment, "Requested", amount, expected_version: 0)
        # Charge later, off the request path: the shop gets "accepted" now, and a slow or
        # failing provider can't hold the shop's request open or lose the payment.
        @jobs.send("#{payment} #{amount}")
        payment
      end
    end
  end
end
