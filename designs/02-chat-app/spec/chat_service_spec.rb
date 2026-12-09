# frozen_string_literal: true

require_relative "../chat_service"

RSpec.describe Designs::ChatApp do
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

  def make_service(dedupe: true)
    clock = fake_clock_class.new
    service = Designs::ChatApp::ChatService.new(
      { "chat-1" => 0.0, "chat-2" => -0.5 },
      clock: clock,
      visibility_timeout: 30.0,
      dedupe_retries: dedupe
    )
    service.create("team", %w[ana ben cat])
    [service, clock]
  end

  describe "sending messages" do
    it "counts sequence numbers up per conversation" do
      service, = make_service
      service.create("dm", %w[ana ben])
      seqs = %w[team dm team team dm].each_with_index.map do |conv, n|
        service.send_message("ana", conv, "hi", "id-#{n}", via: "chat-1").seq
      end
      expect(seqs).to eq([1, 1, 2, 3, 2])
    end

    it "uses the sender's server clock for the timestamp" do
      service, clock = make_service
      clock.now = 10.0
      first = service.send_message("ana", "team", "question", "q", via: "chat-1")
      clock.now = 10.1
      reply = service.send_message("ben", "team", "reply", "r", via: "chat-2")
      # 100 ms later in real time, yet stamped earlier: chat-2's clock is 500 ms behind.
      expect(reply.sent_at).to be < first.sent_at
      expect(reply.seq).to be > first.seq
    end

    it "gives every other member one notice" do
      service, = make_service
      service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      expect(service.inboxes.transform_values(&:length)).to eq("ana" => 0, "ben" => 1, "cat" => 1)
    end

    it "allows only members to send or read" do
      service, = make_service
      service.create("other", %w[eve zed])
      expect { service.send_message("eve", "team", "hi", "id-1", via: "chat-1") }.to raise_error(
        Designs::ChatApp::PermissionError
      )
      expect { service.history("eve", "team") }.to raise_error(Designs::ChatApp::PermissionError)
      expect(service.history("ana", "team")).to eq([])
    end

    it "raises KeyError for an unknown conversation or server" do
      service, = make_service
      expect { service.send_message("ana", "nope", "hi", "id-1", via: "chat-1") }.to raise_error(KeyError)
      expect { service.send_message("ana", "team", "hi", "id-1", via: "chat-9") }.to raise_error(KeyError)
    end

    it "rejects bad conversations and settings" do
      service, = make_service
      [%w[ana], %w[ana ana]].each do |members|
        expect { service.create("new", members) }.to raise_error(ArgumentError)
      end
      expect { service.create("team", %w[ana ben]) }.to raise_error(ArgumentError)
      expect { Designs::ChatApp::ChatService.new({}, clock: fake_clock_class.new) }.to raise_error(ArgumentError)
    end
  end

  describe "retries" do
    it "returns the original message on resend and stores nothing new" do
      service, clock = make_service
      first = service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      clock.now += 5
      again = service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      expect(again).to eq(first)
      expect(service.history("ana", "team").length).to eq(1)
      expect(service.inboxes["ben"].length).to eq(1) # no second notice either
    end

    it "allows two senders to pick the same client_message_id" do
      service, = make_service
      service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      service.send_message("ben", "team", "hi", "id-1", via: "chat-1")
      expect(service.history("ana", "team").length).to eq(2)
    end

    it "refuses the same id with different text" do
      service, = make_service
      service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      expect do
        service.send_message("ana", "team", "bye", "id-1", via: "chat-1")
      end.to raise_error(Idempotency::IdempotencyConflict)
    end

    it "stores duplicates when deduplication is disabled" do
      service, = make_service(dedupe: false)
      service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      service.send_message("ana", "team", "hi", "id-1", via: "chat-1")
      expect(service.history("ana", "team").length).to eq(2)
    end
  end

  describe Designs::ChatApp::Phone do
    it "shows its own and others' messages in order" do
      service, = make_service
      ana = described_class.new(service, "ana")
      ben = described_class.new(service, "ben")
      ana.send_message("team", "one", "a1", via: "chat-1")
      ben.send_message("team", "two", "b1", via: "chat-1")
      ana.sync
      expect(ana.shown["team"].map(&:text)).to eq(%w[one two])
      expect(service.inboxes["ana"].length).to eq(0) # acked
    end

    it "catches up an offline phone with one log read" do
      service, = make_service
      50.times { |n| service.send_message("ana", "team", "m#{n}", "id-#{n}", via: "chat-1") }
      ben = described_class.new(service, "ben")
      ben.sync
      expect(ben.shown["team"].length).to eq(50)
      expect([ben.log_reads, ben.stale_notices]).to eq([1, 49])
    end

    it "redelivers after a crash before ack without showing anything twice" do
      service, clock = make_service
      service.send_message("ana", "team", "one", "a1", via: "chat-1")
      ben = described_class.new(service, "ben")
      ben.sync { true } # saw message 1, died before acking it
      service.send_message("ana", "team", "two", "a2", via: "chat-1")
      ben.sync # notice 2 arrives first: notice 1 is still hidden
      clock.now += 31 # past the visibility timeout
      ben.sync # now notice 1 comes back, after notice 2
      expect(ben.shown["team"].map(&:seq)).to eq([1, 2])
      expect([ben.notices, ben.stale_notices]).to eq([3, 1]) # notice 1 came twice
      expect(service.inboxes["ben"].length).to eq(0)
    end

    it "ends with every phone matching the log under arbitrary crashes and timing" do
      20.times do |seed|
        rng = Random.new(seed)
        service, clock = make_service
        users = %w[ana ben cat]
        phones = users.each_with_object({}) { |u, h| h[u] = described_class.new(service, u) }
        60.times do |n|
          clock.now += rng.rand(0.0..20.0)
          phones[users.sample(random: rng)].send_message("team", "m#{n}", "id-#{n}", via: "chat-1")
          phones.each_value do |phone|
            phone.sync { rng.rand < 0.3 } if rng.rand < 0.5
          end
        end
        clock.now += 31
        phones.each do |user, phone|
          phone.sync
          expect(phone.shown["team"]).to eq(service.history(user, "team")), "mismatch for seed=#{seed}, user=#{user}"
          expect(service.inboxes[user].length).to eq(0)
        end
      end
    end

    it "raises ArgumentError for negative after_seq" do
      service, = make_service
      service.send_message("ana", "team", "hello", "m1", via: "chat-1")
      expect { service.history("ana", "team", after_seq: -1) }.to raise_error(ArgumentError)
    end
  end
end
