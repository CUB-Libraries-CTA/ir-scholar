# frozen_string_literal: true

module Scholar
  # Cleans the HTML of work abstracts with HtmlCleaner and saves them, which reindexes the
  # work (see lib/tasks/abstracts.rake). Meant for the works OversizedValueReport finds:
  # once the abstract is under Solr's term limit, Solr accepts the work again.
  #
  # Saving doesn't create a Fedora version, so each original abstract is written to the
  # backup as a line of JSON first. With dry_run nothing is changed and the report shows
  # the cleaned abstracts.
  class AbstractCleanup
    PREVIEW_CHARS = 500

    # @param ids [String] work ids separated by commas or spaces
    # @param backup [IO, nil] where the original abstracts go; a file in tmp/ when nil
    def self.run(ids:, dry_run: true, out: $stdout, backup: nil)
      raise ArgumentError, 'Give the works to clean as IDS=id1,id2 (see scholar:solr:oversized_values)' if ids.blank?

      ids = ids.split(/[\s,]+/)
      return clean_all(ids, dry_run, out, backup) if dry_run || backup

      path = Rails.root.join('tmp', "abstract_cleanup_#{Time.current.strftime('%Y%m%d%H%M%S')}.jsonl")
      out.puts "Original abstracts are saved to #{path}. Copy it off the pod when the run ends"
      File.open(path, 'a') { |file| clean_all(ids, dry_run, out, file) }
    end

    def self.clean_all(ids, dry_run, out, backup)
      cleanup = new(dry_run: dry_run, out: out, backup: backup)
      cleaned = ids.select { |id| cleanup.clean(id) }
      return out.puts("#{cleaned.size} of #{ids.size} works cleaned") unless dry_run

      out.puts "#{cleaned.size} of #{ids.size} works would be cleaned (dry run, nothing was changed)"
      return if cleaned.empty?

      out.puts 'To clean them, run:'
      out.puts "bundle exec rake scholar:abstracts:clean IDS=#{cleaned.join(',')}"
    end

    def initialize(dry_run:, out:, backup:)
      @dry_run = dry_run
      @out = out
      @backup = backup
    end

    # @return [Boolean] whether the abstract was cleaned, or would be in a dry run
    def clean(id)
      work = find_work(id)
      return note(id, 'not found') unless work

      originals = work.abstract.to_a
      cleaned = originals.map { |value| HtmlCleaner.clean_if_html(value) }
      return note(id, 'abstract is still over the limit after cleaning; shorten it by hand') if oversized?(cleaned)
      return note(id, 'nothing to clean') if cleaned == originals

      report_changes(id, originals, cleaned)
      save(work, originals, cleaned) unless @dry_run
      true
    rescue StandardError => e
      note(id, "error: #{e.class}: #{e.message}")
    end

    private

    def oversized?(values)
      values.any? { |value| value.bytesize > OversizedValueReport::MAX_TERM_BYTES }
    end

    def report_changes(id, originals, cleaned)
      originals.zip(cleaned).each do |before, after|
        next if before == after

        @out.puts "#{id}: abstract #{before.bytesize} -> #{after.bytesize} bytes"
        @out.puts "#{id}:   #{after.truncate(PREVIEW_CHARS)}" if @dry_run
      end
    end

    def save(work, originals, cleaned)
      @backup.puts({ id: work.id, abstract: originals }.to_json)
      @backup.flush
      work.abstract = cleaned
      work.save!
    end

    def find_work(id)
      ActiveFedora::Base.find(id)
    rescue ActiveFedora::ObjectNotFoundError, Ldp::Gone
      nil
    end

    def note(id, line)
      @out.puts "#{id}: #{line}"
      false
    end
  end
end
