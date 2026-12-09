# frozen_string_literal: true

require "rubygems/package"

module Gemstash
  # Class that reviews existing data, and updates them to fix issues, prepare for new features, etc.
  class Backfiller
    include Gemstash::Env::Helper

    class Failed < StandardError; end

    attr_reader :db

    def initialize
      @db = gemstash_env.db
    end

    def run
      pending = backfills.all
      if pending.empty?
        puts "No backfills to run."
        return
      end

      puts "Running #{pending.size} backfills..."
      pending.each {|record| run_specific_backfill(record) }
    end

    def run_specific_backfill(backfill_record)
      backfill_runner = Backfiller.const_get(backfill_record.backfill_class).new(db, storage)
      affected_rows = backfill_runner.run
      backfill_record.update(completed_at: Time.now, affected_rows: affected_rows)
    end

    def backfills
      DB::Backfill.pending
    end

    def needed?
      backfills.any?(&:needed?)
    end

    def storage
      @storage ||= Gemstash::Storage.for("private").for("gems")
    end

    # Base class for running a specific backfill
    #  Subclasses need to implement the `records` and `backfill` methods.
    class BackfillRunner
      def initialize(db, storage)
        @db = db
        @storage = storage
      end

      def needed?
        records.count > 0
      end

      def records
        raise NotImplementedError
      end

      def run
        pending = records
        puts "Running backfill: #{self.class.name}"
        puts "Records: #{pending.count}"

        completed_rows = 0
        failed_rows = 0
        pending.each do |record|
          backfill(record)
          completed_rows += 1
        rescue StandardError => e
          puts "Error backfilling #{record.class.name}##{record.id}: #{e.message}"
          failed_rows += 1
        end

        raise Failed, "Backfill failed for #{failed_rows} row(s). Fix the errors and retry." if failed_rows > 0

        puts "Done!"
        completed_rows
      end

      def backfill(record)
        raise NotImplementedError
      end
    end

    # Backfill to support Compact Indexes
    class CompactIndexesBackfillRunner < BackfillRunner
      def records
        DB::Version.where(
          Sequel.or(
            info_checksum: nil,
            sha256: nil,
          )
        )
      end

      def backfill(record)
        resource = @storage.resource(record.storage_id)
        gem_contents = resource.content(:gem)
        gem = Gem::Package.new(StringIO.new(gem_contents))

        sha256 = Digest::SHA256.base64digest(gem_contents)
        spec = gem.spec

        info = Gemstash::CompactIndexBuilder::Info.new(nil, record.rubygem.name).tap(&:build_result).result
        record.update(
          info_checksum: Digest::MD5.hexdigest(info),
          sha256: sha256,
          required_ruby_version: spec.required_ruby_version,
          required_rubygems_version: spec.required_rubygems_version
        )
      end
    end
  end
end
