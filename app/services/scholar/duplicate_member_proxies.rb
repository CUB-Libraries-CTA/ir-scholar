# frozen_string_literal: true

module Scholar
  # Finds works whose members container holds more than one proxy for the same member,
  # and deletes all but the oldest (see lib/tasks/fedora.rake).
  #
  # Hyrax 3.6's show.json.jbuilder ran Wings::ActiveFedoraConverter on every GET, until
  # app/views/hyrax/base/show.json.jbuilder overrode it. The converter reassigns
  # ordered_members, and ActiveFedora adds every member to the work again, creating
  # another ActiveFedora::Aggregation::Proxy in <work>/members for each one. Fedora lists
  # each member once however many proxies point at it, so the work looks fine, but the
  # container grows by one proxy per member with every JSON request.
  #
  # Deleting the extra proxies leaves membership alone, since the oldest proxy still
  # points at the member, and leaves order alone, since that is kept in list_source.
  # Solr picks which works to check, since Fedora 4 can't be searched, and Fedora decides
  # what is reported or deleted. Solr only knows the proxies it indexed, so with full every
  # work with a Sipity entity is checked instead, which takes hours.
  #
  # With dry_run nothing is changed and the report says what would be deleted.
  class DuplicateMemberProxies
    PROGRESS_EVERY = 1000
    # Proxies in <work>/members, leaving out the ones in <work>/member_of_collections
    MEMBER_PROXY_QUERY = 'has_model_ssim:"ActiveFedora::Aggregation::Proxy" AND id:*\/members\/*'
    # How many member ids go in each Solr query for their proxies
    SOLR_BATCH = 100

    # @param ids [String, nil] work ids separated by commas or spaces; when blank, the
    #   works from .candidate_ids are checked
    def self.run(ids: nil, full: false, dry_run: true, out: $stdout)
      ids = ids.present? ? ids.split(/[\s,]+/) : candidate_ids(full: full)
      cleanup = new(dry_run: dry_run, out: out)
      extra = {}
      ids.each.with_index(1) do |id, number|
        out.puts "Progress: #{number} of #{ids.size}" if (number % PROGRESS_EVERY).zero?
        count = cleanup.check(id)
        extra[id] = count if count.positive?
      end
      summarize(ids, extra, dry_run, out)
    end

    # @param full [Boolean] every work with a Sipity entity, rather than the works Solr
    #   shows with duplicates
    def self.candidate_ids(full: false)
      return solr_candidate_ids unless full

      Sipity::Entity.pluck(:proxy_for_global_id).filter_map { |gid| GlobalID.parse(gid)&.model_id }
    end

    # Members with more than one proxy, then the works holding two of them, since a member
    # can also have one proxy in each of several works.
    #
    # @return [Array<String>] works Solr shows with more than one proxy for a member
    def self.solr_candidate_ids
      pairs = solr_duplicated_targets.each_slice(SOLR_BATCH).flat_map { |batch| solr_member_proxies(batch.to_h) }
      pairs.tally.select { |_, count| count > 1 }.keys.map { |work_id, _member_id| work_id }.uniq
    end

    # @return [Array<Array(String, Integer)>] each member more than one proxy points at,
    #   with how many do
    def self.solr_duplicated_targets
      response = ActiveFedora::SolrService.get(MEMBER_PROXY_QUERY, rows: 0, 'facet' => true,
                                               'facet.field' => 'proxyFor_ssim',
                                               'facet.mincount' => 2, 'facet.limit' => -1)
      response.dig('facet_counts', 'facet_fields', 'proxyFor_ssim').each_slice(2).to_a
    end

    # @param counts [Hash{String => Integer}] proxy count by member id, so every proxy fits
    #   in one page of results
    # @return [Array<Array(String, String)>] the work and member of each proxy pointing at
    #   those members
    def self.solr_member_proxies(counts)
      docs = ActiveFedora::SolrService.query(MEMBER_PROXY_QUERY, fq: "{!terms f=proxyFor_ssim}#{counts.keys.join(',')}",
                                             fl: 'id,proxyFor_ssim', rows: counts.values.sum)
      docs.map { |doc| [doc['id'].split('/members/', 2).first, doc['proxyFor_ssim'].first] }
    end

    # @return [Hash{String => Array<ActiveFedora::Aggregation::Proxy>}] the proxies for
    #   each member with more than one, oldest first
    def self.duplicate_proxies(work)
      proxies(work).group_by(&:target_id)
                   .select { |_, proxies| proxies.size > 1 }
                   .transform_values { |proxies| proxies.sort_by(&:create_date) }
    end

    # @return [Array<ActiveFedora::Aggregation::Proxy>] every proxy in <work>/members
    def self.proxies(work)
      work.association(:members).container.contained_ids.map do |uri|
        ActiveFedora::Aggregation::Proxy.find(ActiveFedora::Base.uri_to_id(uri.to_s))
      end
    end

    def self.find_work(id)
      ActiveFedora::Base.find(id)
    rescue ActiveFedora::ObjectNotFoundError, Ldp::Gone
      nil
    end

    # @param extra [Hash{String => Integer}] extra proxies by work id
    def self.summarize(ids, extra, dry_run, out)
      verb = extra.one? ? 'has' : 'have'
      out.puts "Checked #{ids.size} works; #{extra.size} #{verb} duplicate member proxies " \
                 "(#{extra.values.sum} extra in all)#{dry_run ? ' (dry run, nothing was changed)' : ', now deleted'}"
      return if extra.empty? || !dry_run

      out.puts 'To delete the extra proxies, run:'
      out.puts "bundle exec rake scholar:fedora:delete_duplicate_member_proxies IDS=#{extra.keys.join(',')}"
    end

    def initialize(dry_run:, out:)
      @dry_run = dry_run
      @out = out
    end

    # @return [Integer] how many proxies the work has beyond one per member, which are
    #   deleted unless dry_run
    def check(id)
      work = self.class.find_work(id)
      @out.puts "#{id}: not found" unless work
      duplicates = work ? self.class.duplicate_proxies(work) : {}
      duplicates.each { |target_id, proxies| clean(work, target_id, proxies) }
      duplicates.values.sum { |proxies| proxies.size - 1 }
    rescue StandardError => e
      @out.puts "#{id}: error: #{e.class}: #{e.message}"
      0
    end

    private

    # @param proxies [Array<ActiveFedora::Aggregation::Proxy>] the member's proxies, oldest first
    def clean(work, target_id, proxies)
      proxies.drop(1).each(&:delete) unless @dry_run
      @out.puts "#{work.id}: #{work.class} member #{target_id} has #{proxies.size} proxies" \
                  "#{'; deleted all but the oldest' unless @dry_run}"
    end
  end
end
