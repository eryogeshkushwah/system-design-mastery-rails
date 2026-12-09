# frozen_string_literal: true

require_relative "../payment_service"

RSpec.describe Designs::PaymentSystem do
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

  # A provider whose network fails exactly when the test says: "request", "reply" or "".
  let(:scripted_provider_class) do
    Class.new(Designs::PaymentSystem::CardProvider) do
      def initialize(losses)
        super(lost_requests: 0.0, lost_replies: 0.0, rng: Random.new(0))
        @losses = losses.dup
      end

      def charge(key, order, payment, amount)
        loss = @losses.shift || ""
        raise Designs::PaymentSystem::ProviderTimeout, key if loss == "request"

        charge = super(key, order, payment, amount)
        raise Designs::PaymentSystem::ProviderTimeout, key if loss == "reply"

        charge
      end
    end
  end

  def make_service(losses: [], **options)
    clock = fake_clock_class.new
    provider = scripted_provider_class.new(losses)
    service = Designs::PaymentSystem::PaymentService.new(
      provider,
      clock: clock,
      visibility_timeout: 30.0,
      **options
    )
    [service, provider, clock]
  end

  def drain(service, clock)
    while service.jobs.length > 0
      while service.work
        # drain currently visible jobs
      end
      clock.now += 31
    end
  end

  describe "payments API" do
    it "returns the same payment on retry with the same key" do
      service, = make_service
      first = service.pay("order-1", 500, "key-1")
      expect(service.pay("order-1", 500, "key-1")).to eq(first)
      expect([service.order_of.length, service.jobs.length]).to eq([1, 1])
    end

    it "refuses the same key with another amount" do
      service, = make_service
      service.pay("order-1", 500, "key-1")
      expect { service.pay("order-1", 50_000, "key-1") }.to raise_error(Idempotency::IdempotencyConflict)
    end

    it "creates a second payment on retry when api_keys is disabled" do
      service, = make_service(api_keys: false)
      service.pay("order-1", 500, "key-1")
      service.pay("order-1", 500, "key-1")
      expect(service.order_of.length).to eq(2)
    end

    it "rejects non-positive amounts" do
      service, = make_service
      [0, -500].each do |amount|
        expect { service.pay("order-1", amount, "key-1") }.to raise_error(ArgumentError)
      end
    end
  end

  describe "worker" do
    it "charges, records and acks a payment" do
      service, provider, clock = make_service
      payment = service.pay("order-1", 500, "key-1")
      drain(service, clock)
      expect(service.status(payment)).to eq("Succeeded")
      expect(provider.charges.length).to eq(1)
      expect(service.reconcile).to eq("charged twice" => [], "charged, marked failed" => [])
    end

    it "still charges once across lost requests and replies" do
      [%w[request], %w[reply], %w[reply request reply]].each do |losses|
        service, provider, clock = make_service(losses: losses)
        payment = service.pay("order-1", 500, "key-1")
        drain(service, clock)
        expect(service.status(payment)).to eq("Succeeded"), "failed for losses=#{losses.inspect}"
        expect(provider.charges.length).to eq(1), "wrong charge count for losses=#{losses.inspect}"
      end
    end

    it "charges again when using a new provider key per attempt" do
      service, provider, clock = make_service(losses: %w[reply], provider_keys: false)
      service.pay("order-1", 500, "key-1")
      drain(service, clock)
      expect(provider.charges.length).to eq(2)
      expect(service.reconcile["charged twice"].length).to eq(1)
    end

    it "redelivers and charges once after a crash after charging" do
      service, provider, clock = make_service
      payment = service.pay("order-1", 500, "key-1")
      service.work { true }
      expect(service.status(payment)).to eq("Requested") # charged, but not recorded
      drain(service, clock)
      expect([service.status(payment), provider.charges.length]).to eq(["Succeeded", 1])
    end

    it "charges the customer for a failed order when calling a timeout a failure on lost reply" do
      [["request", 0], ["reply", 1]].each do |loss, charged|
        service, provider, clock = make_service(losses: [loss], timeout_means_failed: true)
        payment = service.pay("order-1", 500, "key-1")
        drain(service, clock)
        expect(service.status(payment)).to eq("Failed")
        expect(provider.charges.length).to eq(charged)
        expect(service.reconcile["charged, marked failed"].length).to eq(charged)
      end
    end

    it "records a payment once even when two workers process it concurrently" do
      service, provider, clock = make_service
      payment = service.pay("order-1", 500, "key-1")
      original_charge = provider.method(:charge)

      provider.define_singleton_method(:charge) do |key, order, pmt, amount|
        provider.singleton_class.remove_method(:charge) # only the first is slow
        clock.now += 31 # slower than the visibility timeout: the job is handed out again
        raise "expected second worker to succeed" unless service.work

        original_charge.call(key, order, pmt, amount)
      end

      service.work
      kinds = service.ledger.read(payment).map(&:kind)
      expect(kinds).to eq(%w[Requested Succeeded])
      expect([provider.charges.length, service.jobs.length]).to eq([1, 0])
    end
  end

  describe "reconciliation and refunds" do
    it "clears every problem with refunds while keeping the paid charge" do
      service, provider, clock = make_service(losses: %w[reply], provider_keys: false)
      payment = service.pay("order-1", 500, "key-1")
      drain(service, clock)
      service.reconcile["charged twice"].each { |charge| service.refund(charge) }
      # The refund belongs to the extra charge: the payment itself still succeeded.
      expect(service.reconcile).to eq("charged twice" => [], "charged, marked failed" => [])
      expect(service.status(payment)).to eq("Succeeded")
      expect(provider.charges.length - provider.refunded.length).to eq(1)
    end

    it "records one refund when refunding the same charge twice" do
      # Regression for #39: a retried refund wrote a second Refunded event, so the ledger
      # showed $200 refunded on a $100 charge.
      service, provider, clock = make_service
      service.pay("order-1", 100, "key-1")
      drain(service, clock)
      charge = provider.charges[0]
      service.refund(charge)
      service.refund(charge) # a retry, a double click, a job that ran twice
      refunds = service.ledger.read(service.class.refund_stream(charge))
      expect(refunds.map { |e| [e.kind, e.amount] }).to eq([["Refunded", 100]])
      expect(provider.refunded).to eq(Set[charge.id])
    end

    it "refunds each extra charge of one payment once" do
      # One payment can have several charges; refunding one must not block the others.
      service, provider, clock = make_service(losses: %w[reply reply], provider_keys: false)
      service.pay("order-1", 500, "key-1")
      drain(service, clock)
      extras = service.reconcile["charged twice"]
      expect(extras.length).to eq(2)
      (extras + extras).each { |charge| service.refund(charge) } # every refund attempted twice
      expect(provider.refunded).to eq(Set.new(extras.map(&:id)))
      expect(extras).to all(satisfy { |c| service.ledger.read(service.class.refund_stream(c)).length == 1 })
    end

    it "refuses to refund a charge the ledger does not know" do
      service, provider, = make_service
      expect do
        service.refund(Designs::PaymentSystem::Charge.new("ch_9", "order-9", "pay_9", 100))
      end.to raise_error(KeyError)
      expect(provider.refunded).to be_empty
    end

    it "refuses a provider key reused for another charge" do
      provider = Designs::PaymentSystem::CardProvider.new(lost_requests: 0.0, lost_replies: 0.0, rng: Random.new(0))
      provider.charge("k", "order-1", "pay_1", 500)
      expect { provider.charge("k", "order-1", "pay_1", 900) }.to raise_error(ArgumentError)
    end

    it "ends with every order charged once under arbitrary losses and crashes" do
      20.times do |seed|
        rng = Random.new(seed)
        clock = fake_clock_class.new
        provider = Designs::PaymentSystem::CardProvider.new(
          lost_requests: 0.2,
          lost_replies: 0.2,
          rng: Random.new(seed)
        )
        service = Designs::PaymentSystem::PaymentService.new(provider, clock: clock)
        30.times do |n|
          loop do
            service.pay("order-#{n}", 100 + n, "key-#{n}")
            break if rng.rand >= 0.3
          end
          service.work { rng.rand < 0.3 } if rng.rand < 0.5
        end
        while service.jobs.length > 0
          while service.work { rng.rand < 0.3 }
            # work until none visible
          end
          clock.now += 31
        end
        expect(service.reconcile.values.sum(&:length)).to eq(0), "reconcile mismatch for seed=#{seed}"
        expect(provider.charges.map(&:order).sort).to eq((0...30).map { |n| "order-#{n}" }.sort)
        expect(service.order_of.keys).to all(satisfy { |p| service.status(p) == "Succeeded" })
      end
    end
  end
end
