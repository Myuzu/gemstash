# frozen_string_literal: true

require "spec_helper"

RSpec.describe Gemstash::Backfiller do
  let(:backfill) { Gemstash::DB::Backfill.compact_index }
  let(:storage) { Gemstash::Storage.for("private").for("gems") }

  def insert_legacy_version(gem_id, number)
    version = Gemstash::DB::Version[insert_version(gem_id, number)]
    version.update(sha256: nil, info_checksum: nil)
  end

  it "marks a pending backfill complete after processing the stored gem" do
    version = insert_legacy_version(insert_rubygem("example"), "0.1.0")
    storage.resource(version.storage_id).save(gem: read_gem("example", "0.1.0"))

    expect { described_class.new.run }.to output(/Done!/).to_stdout

    expect(version.refresh.sha256).to be_a(String)
    expect(backfill).to be_completed
    expect(backfill.affected_rows).to eq(1)
    expect { described_class.new.run }.to output(/No backfills to run/).to_stdout
  end

  it "leaves an incomplete backfill pending and retries the missing archive" do
    gem_id = insert_rubygem("example")
    stored = insert_legacy_version(gem_id, "0.1.0")
    missing = insert_legacy_version(gem_id, "0.1.0.pre")
    storage.resource(stored.storage_id).save(gem: read_gem("example", "0.1.0"))

    allow($stdout).to receive(:puts)
    expect { described_class.new.run }.
      to raise_error(Gemstash::Backfiller::Failed, /Backfill failed for 1 row/)

    expect(backfill).not_to be_completed
    expect(stored.refresh.sha256).to be_a(String)
    expect(missing.refresh.sha256).to be_nil

    storage.resource(missing.storage_id).save(gem: read_gem("example", "0.1.0.pre"))
    expect { described_class.new.run }.to output(/Done!/).to_stdout

    expect(backfill.refresh).to be_completed
    expect(backfill.affected_rows).to eq(1)
    expect(missing.refresh.sha256).to be_a(String)
  end

  it "leaves a failed named rerun pending" do
    insert_legacy_version(insert_rubygem("example"), "0.1.0")

    allow($stdout).to receive(:puts)
    expect { described_class.new.run_specific_backfill(backfill) }.
      to raise_error(Gemstash::Backfiller::Failed, /Backfill failed for 1 row/)

    expect(backfill.refresh).not_to be_completed
  end
end
