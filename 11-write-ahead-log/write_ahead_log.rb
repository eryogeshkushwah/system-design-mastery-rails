# frozen_string_literal: true

# A key-value store that survives crashes, using a write-ahead log (WAL) and checkpoints.
#
# Memory is fast but forgotten on a crash. Disk survives, but rewriting a big data file on every
# change is slow, and a crash in the middle of a rewrite leaves it half old, half new. A
# *write-ahead log* solves both: before changing anything, append a small record describing the
# change to the end of a log file and force it to disk. After a crash, replay the log.
#
# Reading order:
#   1. WriteAheadLog::Log           - append records (length + checksums + JSON), read back the valid prefix.
#   2. WriteAheadLog::KeyValueStore - log first, then apply; recover on start-up; checkpoint to keep the log short.
#
# Terms used below:
#   fsync       - ask the OS to push data all the way to the disk. Without it, "written" data
#                 may only be sitting in an OS memory buffer when the power goes.
#   torn write  - a crash in the middle of appending, leaving half a record at the end.
#   checksum    - a number computed from the bytes (CRC32 here). Any change to the bytes almost
#                 certainly changes it, so a damaged record can't pass as valid.
#   checkpoint  - save the full state as a snapshot, then empty the log.

require "json"
require "pathname"
require "zlib"

module WriteAheadLog
  # payload length, CRC32 of that length, CRC32 of the payload: 12 bytes, big-endian.
  # The length gets its own checksum because recovery trusts it to find where the record ends.
  HEADER_FORMAT = "N3"
  HEADER_SIZE = 12
  LENGTH_FORMAT = "N"

  module_function

  # Make a rename or new file in `directory` survive a power cut. A file's NAME lives in
  # its directory, so fsync on the file doesn't cover it (Linux fsync(2)).
  def fsync_directory(directory)
    return if Gem.win_platform? # Windows can't open a directory as a file

    File.open(directory.to_s, File::RDONLY, &:fsync)
  end

  # Damage in the middle of the log. Not a torn write: refuse to guess, ask a human.
  class CorruptLogError < RuntimeError; end

  class Log
    attr_reader :path, :sync

    def initialize(path, sync: true)
      @path = Pathname.new(path)
      @sync = sync
      @file = File.open(@path, "ab") # append-only: we never rewrite old bytes
    end

    def append(record)
      # Sort keys so the same record always encodes to the same bytes.
      payload = JSON.generate(record.sort.to_h).b
      length = payload.bytesize
      length_bytes = [length].pack(LENGTH_FORMAT)
      header = [length, Zlib.crc32(length_bytes), Zlib.crc32(payload)].pack(HEADER_FORMAT)
      @file.write(header + payload)
      @file.flush # Ruby's buffer -> the OS
      @file.fsync if @sync # the OS -> the disk. Only now is it durable.
    end

    def close
      @file.close
    end

    # [valid records from the start, bytes they span, whether any damage is at the tail].
    #
    # A crash mid-append can only damage the LAST record, so damage that reaches the end of
    # the file is a torn write and safe to cut off. A bad record with more data after it is
    # something else (a bad disk, a bug) and must not be "fixed" by deleting what follows.
    def self.read_valid(path)
      pathname = Pathname.new(path)
      data = pathname.exist? ? File.binread(pathname) : "".b
      records = []
      offset = 0
      total = data.bytesize

      while offset < total
        return [records, offset, true] if offset + HEADER_SIZE > total # torn in the middle of a header

        length, length_check, checksum = data.byteslice(offset, HEADER_SIZE).unpack(HEADER_FORMAT)
        if Zlib.crc32([length].pack(LENGTH_FORMAT)) != length_check
          # A damaged length would send us to the wrong place, maybe past the end of the
          # file, where it would look exactly like a torn write. A crash cuts bytes off;
          # it doesn't change them. So this is corruption unless nothing follows it.
          return [records, offset, offset + HEADER_SIZE == total]
        end

        end_offset = offset + HEADER_SIZE + length
        return [records, offset, true] if end_offset > total # torn in the middle of the payload

        payload = data.byteslice(offset + HEADER_SIZE, length)
        return [records, offset, end_offset == total] if Zlib.crc32(payload) != checksum

        records << JSON.parse(payload.force_encoding("UTF-8"))
        offset = end_offset
      end

      [records, offset, true]
    end
  end

  class KeyValueStore
    attr_reader :directory, :sync, :snapshot_path, :wal_path, :data, :replayed, :discarded_bytes

    def initialize(directory, sync: true)
      @directory = Pathname.new(directory)
      @sync = sync
      @snapshot_path = @directory / "snapshot.json"
      @wal_path = @directory / "wal.log"
      @data = {}
      @replayed = 0 # records replayed during the last recovery
      @discarded_bytes = 0 # junk cut off the end of the log during recovery
      recover
      @wal = Log.new(@wal_path, sync: @sync)
      WriteAheadLog.fsync_directory(@directory) if @sync # the log may be a new file: make its name durable too
    end

    def set(key, value)
      record = { "op" => "set", "key" => key, "value" => value }
      @wal.append(record) # FIRST make it durable ...
      apply(record)       # ... THEN change memory. The other order can lose acked writes.
    end

    def delete(key)
      record = { "op" => "delete", "key" => key }
      @wal.append(record)
      apply(record)
    end

    # Write the whole state to a snapshot, then start an empty log.
    def checkpoint
      temporary = @snapshot_path.sub_ext(".tmp")
      File.open(temporary, "wb") do |snapshot|
        snapshot.write(JSON.generate(@data.sort.to_h))
        snapshot.flush
        snapshot.fsync if @sync
      end
      # File.rename is atomic on POSIX: a reader sees the old snapshot or the new one, never half.
      File.rename(temporary, @snapshot_path)
      # The rename must be durable BEFORE the log is emptied, or a power cut
      # could keep the empty log but lose the new snapshot.
      WriteAheadLog.fsync_directory(@directory) if @sync
      # A crash right here leaves a new snapshot AND the old log. Replaying the log on top is
      # harmless, because set and delete give the same result if applied twice.
      @wal.close
      File.binwrite(@wal_path, "")
      @wal = Log.new(@wal_path, sync: @sync)
    end

    def close
      @wal.close
    end

    private

    def recover
      @data = JSON.parse(File.read(@snapshot_path, encoding: "UTF-8")) if @snapshot_path.exist?

      records, valid_bytes, damage_at_tail = Log.read_valid(@wal_path)
      unless damage_at_tail
        raise CorruptLogError,
              "#{@wal_path}: bad record at byte #{valid_bytes} with more data after it; refusing to discard it"
      end

      if @wal_path.exist? && @wal_path.size > valid_bytes
        @discarded_bytes = @wal_path.size - valid_bytes
        # Cut the bad tail off, or new records would be appended after the junk and
        # never be read again.
        File.truncate(@wal_path, valid_bytes)
      end

      records.each { |record| apply(record) }
      @replayed = records.length
    end

    def apply(record)
      if record["op"] == "set"
        @data[record["key"]] = record["value"]
      else
        @data.delete(record["key"])
      end
    end
  end
end
