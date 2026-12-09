# frozen_string_literal: true

# Specs for write_ahead_log.rb. Each spec gets its own temporary folder.

require "json"
require "pathname"
require "tmpdir"
require_relative "../write_ahead_log"

RSpec.describe WriteAheadLog do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = Pathname.new(dir)
      @wal = @dir / "wal.log"
      example.run
    end
  end

  def reopen(store)
    store.close
    WriteAheadLog::KeyValueStore.new(@dir, sync: false)
  end

  describe WriteAheadLog::KeyValueStore do
    it "survives a restart with writes and deletes intact" do
      store = described_class.new(@dir, sync: false)
      store.set("a", "1")
      store.set("b", "2")
      store.delete("a")
      store = reopen(store)
      expect(store.data).to eq({ "b" => "2" })
      store.close
    end

    it "writes the log before changing memory" do
      store = described_class.new(@dir, sync: false)
      store.set("a", "1")
      records, = WriteAheadLog::Log.read_valid(@wal)
      expect(records).to eq([{ "key" => "a", "op" => "set", "value" => "1" }])
      store.close
    end

    it "cuts off a torn tail so new writes still land" do
      store = described_class.new(@dir, sync: false)
      store.set("a", "1")
      store.set("b", "2")
      store.close
      raw = File.binread(@wal)
      File.binwrite(@wal, raw.byteslice(0, raw.bytesize - 5)) # half of record 2 is missing
      store = described_class.new(@dir, sync: false)
      expect(store.data).to eq({ "a" => "1" })
      expect(store.discarded_bytes).to be > 0
      store.set("c", "3") # must be readable after restart, not hidden behind junk
      store = reopen(store)
      expect(store.data).to eq({ "a" => "1", "c" => "3" })
      store.close
    end

    it "also handles a torn header" do
      store = described_class.new(@dir, sync: false)
      store.set("a", "1")
      store.close
      File.open(@wal, "ab") { |file| file.write("\x00\x00".b) } # 2 of 12 header bytes
      store = described_class.new(@dir, sync: false)
      expect([store.data, store.discarded_bytes]).to eq([{ "a" => "1" }, 2])
      store.close
    end

    it "refuses to start and deletes nothing on mid-log damage" do
      store = described_class.new(@dir, sync: false)
      3.times { |n| store.set("k#{n}", "v") }
      store.close
      raw = File.binread(@wal)
      raw.setbyte(12, raw.getbyte(12) ^ 0xFF) # inside record 1's payload
      File.binwrite(@wal, raw)
      expect { described_class.new(@dir, sync: false) }.to raise_error(WriteAheadLog::CorruptLogError)
      expect(File.binread(@wal)).to eq(raw)
    end

    it "treats a damaged length in the middle as corruption, not a torn write" do
      # Regression: a length pointing past the end of the file used to look
      # like a torn write, and recovery deleted every good record after it.
      store = described_class.new(@dir, sync: false)
      8.times { |n| store.set("k#{n}", "v#{n}") }
      store.close
      raw = File.binread(@wal)
      record_size = raw.bytesize / 8 # all 8 records have the same size
      raw.setbyte(2 * record_size, raw.getbyte(2 * record_size) ^ 0x01) # top byte of record 3's length
      File.binwrite(@wal, raw)
      expect { described_class.new(@dir, sync: false) }.to raise_error(WriteAheadLog::CorruptLogError)
      expect(File.binread(@wal)).to eq(raw)
    end

    it "never silently loses more than the last record for any single damaged byte" do
      store = described_class.new(@dir, sync: false)
      4.times { |n| store.set("k#{n}", "v#{n}") }
      store.close
      clean = File.binread(@wal)
      clean.bytesize.times do |position|
        raw = clean.dup
        raw.setbyte(position, raw.getbyte(position) ^ 0x01)
        File.binwrite(@wal, raw)
        begin
          recovered = described_class.new(@dir, sync: false)
        rescue WriteAheadLog::CorruptLogError
          next # refusing to start is always safe
        end
        recovered.close
        # Only the last record may be cut off: it may be a torn write.
        expect(recovered.data.slice("k0", "k1", "k2")).to eq({ "k0" => "v0", "k1" => "v1", "k2" => "v2" })
      end
    end

    it "empties the log and keeps the data on checkpoint" do
      store = described_class.new(@dir, sync: false)
      100.times { |n| store.set("k#{n % 10}", n.to_s) }
      store.checkpoint
      expect(@wal.size).to eq(0)
      store = reopen(store)
      expect(store.replayed).to eq(0)
      expect(store.data["k9"]).to eq("99")
      store.close
    end

    it "makes the snapshot rename durable before emptying the log" do
      # The other order has a crash window with the old snapshot and an empty log: data loss.
      store = described_class.new(@dir, sync: true)
      store.set("a", "1")
      log_size_at_sync = []
      allow(WriteAheadLog).to receive(:fsync_directory) do |_dir|
        log_size_at_sync << @wal.size
      end
      store.checkpoint
      store.close
      expect(log_size_at_sync.length).to eq(1)
      expect(log_size_at_sync[0]).to be > 0 # the log still held the write when synced
      expect(@wal.size).to eq(0)
    end

    it "runs fsync_directory on a real folder without error" do
      expect { WriteAheadLog.fsync_directory(@dir) }.not_to raise_error
    end

    it "replays an old log over a new snapshot harmlessly" do
      # The crash window inside checkpoint: snapshot written, log not yet emptied.
      store = described_class.new(@dir, sync: false)
      store.set("a", "1")
      store.delete("b")
      store.set("a", "2")
      store.close
      File.write(@dir / "snapshot.json", JSON.generate({ "a" => "2" }), encoding: "UTF-8")
      store = described_class.new(@dir, sync: false)
      expect(store.data).to eq({ "a" => "2" })
      store.close
    end

    it "starts empty on an empty folder" do
      store = described_class.new(@dir, sync: false)
      expect([store.data, store.replayed]).to eq([{}, 0])
      store.close
    end
  end
end
