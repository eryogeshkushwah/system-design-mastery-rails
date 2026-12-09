# frozen_string_literal: true

# Challenges for chapter 11. Run with:  rspec challenges_spec.rb
#
# These specs fail until you build the features they describe. Edit write_ahead_log.rb.
# Hints are in the README's "Challenges" section.
#
# Challenge 1 - A safe increment.
#   Add WriteAheadLog::KeyValueStore#increment(key, by) -> Integer (missing keys start at 0,
#   values are stored as strings). Careful: the checkpoint is only crash-safe because replaying
#   a record twice is harmless. "add 5" replayed twice adds 10. Log something that's safe to replay.
#
# Challenge 2 - Group commit.
#   fsync is slow. Add a WriteAheadLog::KeyValueStore#batch { ... } block method: writes inside
#   the block are appended as usual but fsynced ONCE, when the block ends. Outside a batch,
#   behaviour is unchanged.

require "json"
require "pathname"
require "tmpdir"
require_relative "write_ahead_log"

RSpec.describe "Chapter 11 Challenges" do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = Pathname.new(dir)
      example.run
    end
  end

  describe "Challenge 1: A safe increment" do
    it "survives a restart" do
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: false)
      expect(store.increment("visits", 5)).to eq(5)
      expect(store.increment("visits", 2)).to eq(7)
      store.close
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: false)
      expect(store.data["visits"]).to eq("7")
      store.close
    end

    it "does not double count when replaying the log over a snapshot" do
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: false)
      store.increment("visits", 5)
      store.close
      # The checkpoint crash window: snapshot written, old log not yet emptied.
      File.write(@dir / "snapshot.json", JSON.generate({ "visits" => "5" }), encoding: "UTF-8")
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: false)
      expect(store.data["visits"]).to eq("5")
      store.close
    end
  end

  describe "Challenge 2: Group commit" do
    it "fsyncs once for an entire batch" do
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: true)
      fsync_calls = 0
      allow_any_instance_of(File).to receive(:fsync).and_wrap_original do |orig, *args|
        fsync_calls += 1
        orig.call(*args)
      end
      store.batch do
        10.times { |n| store.set("k#{n}", "v") }
      end
      expect(fsync_calls).to eq(1)
      store.close
      expect(WriteAheadLog::KeyValueStore.new(@dir, sync: false).data.length).to eq(10)
    end

    it "fsyncs every write outside a batch" do
      store = WriteAheadLog::KeyValueStore.new(@dir, sync: true)
      fsync_calls = 0
      allow_any_instance_of(File).to receive(:fsync).and_wrap_original do |orig, *args|
        fsync_calls += 1
        orig.call(*args)
      end
      store.set("a", "1")
      store.set("b", "2")
      expect(fsync_calls).to eq(2)
      store.close
    end
  end
end
