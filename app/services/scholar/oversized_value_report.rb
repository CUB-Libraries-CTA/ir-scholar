# frozen_string_literal: true

module Scholar
  # Finds works with a metadata value too big for Solr to index (see lib/tasks/solr.rake).
  #
  # Lucene rejects any single term over 32,766 bytes, and Solr then rejects the whole
  # document. solr/config/schema.xml copies every *_tesim and *_ssim field into `suggest`,
  # whose KeywordTokenizer keeps each value as one term, so one long value (usually an
  # abstract pasted from Word) stops the work from indexing. Solr keeps the last version
  # it accepted, or has nothing for a work it never accepted.
  #
  # Works come from Sipity rather than Solr, so ones missing from Solr are checked too.
  # Every property is checked, including ones that aren't indexed.
  class OversizedValueReport
    MAX_TERM_BYTES = 32_766
    PROGRESS_EVERY = 1000

    # @param ids [String, nil] work ids separated by commas or spaces; when blank, every
    #   work with a Sipity entity is checked
    def self.run(ids: nil, out: $stdout)
      ids = ids.present? ? ids.split(/[\s,]+/) : candidate_ids
      oversized = ids.each_with_index.select do |id, index|
        out.puts "Progress: #{index + 1} of #{ids.size}" if ((index + 1) % PROGRESS_EVERY).zero?
        report(id, out)
      end.map(&:first)
      summarize(ids, oversized, out)
    end

    def self.candidate_ids
      Sipity::Entity.pluck(:proxy_for_global_id).filter_map { |gid| GlobalID.parse(gid)&.model_id }
    end

    # @return [Boolean] whether the work has a value over the limit
    def self.report(id, out)
      work = find_work(id)
      fields = work ? oversized_fields(work) : []
      out.puts "#{id}: not found" unless work
      status = indexed_status(id) if fields.any?
      fields.each { |field, bytes| out.puts "#{id}: #{work.class} #{field} is #{bytes} bytes; #{status}" }
      fields.any?
    rescue StandardError => e
      out.puts "#{id}: error: #{e.class}: #{e.message}"
      false
    end

    # @return [Array<Array(String, Integer)>] each property and byte size over the limit
    def self.oversized_fields(work)
      work.attributes.except('id').flat_map do |field, values|
        Array(values).map { |value| [field, value.to_s.bytesize] }.select { |_, bytes| bytes > MAX_TERM_BYTES }
      end
    end

    def self.indexed_status(id)
      doc = ActiveFedora::SolrService.query("{!field f=id}#{id}", fl: 'system_modified_dtsi', rows: 1).first
      doc ? "Solr last indexed #{doc['system_modified_dtsi']}" : 'not in Solr'
    end

    def self.find_work(id)
      ActiveFedora::Base.find(id)
    rescue ActiveFedora::ObjectNotFoundError, Ldp::Gone
      nil
    end

    def self.summarize(ids, oversized, out)
      verb = oversized.one? ? 'has' : 'have'
      out.puts "Checked #{ids.size} works; #{oversized.size} #{verb} a value over the limit of #{MAX_TERM_BYTES} bytes"
      return if oversized.empty?

      out.puts 'Solr rejects these works until those values are shortened:'
      out.puts "IDS=#{oversized.join(',')}"
    end
  end
end
