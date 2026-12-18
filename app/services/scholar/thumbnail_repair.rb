# frozen_string_literal: true

module Scholar
  # Works out why a FileSet or work shows no thumbnail and queues the job that fixes it
  # (see lib/tasks/thumbnails.rake).
  #
  # hyrax:file_sets:regenerate_derivatives only queues CreateDerivativesJob again, which
  # can't help when an earlier step of the upload was lost (Sidekiq drops the job a killed
  # pod was running): a FileSet whose file never reached Fedora, characterization that
  # couldn't identify the file, a truncated copy in the working directory that every later
  # job reuses, or a work whose thumbnail_id is blank or points at a FileSet with no file.
  #
  # With dry_run nothing is changed and the report says what would be done.
  class ThumbnailRepair
    # What a FileSet reports when characterization couldn't identify the file
    UNIDENTIFIED_MIME_TYPES = [nil, '', 'application/octet-stream'].freeze

    # @param ids [String, nil] FileSet or work ids separated by commas or spaces; when
    #   blank, every FileSet and work from .candidate_ids is checked
    def self.run(ids: nil, dry_run: true, out: $stdout)
      ids = ids.present? ? ids.split(/[\s,]+/) : candidate_ids
      repair = new(dry_run: dry_run)
      to_repair = ids.select do |id|
        lines = begin
          repair.repair(id)
        rescue StandardError => e
          ["error: #{e.class}: #{e.message}"]
        end
        lines.each { |line| out.puts "#{id}: #{line}" }
        repair.fixable?
      end
      out.puts "Checked #{ids.size} objects#{' (dry run, nothing was changed)' if dry_run}"
      report_repair_command(to_repair, out) if dry_run
    end

    def self.report_repair_command(ids, out)
      return out.puts('Nothing to repair') if ids.empty?

      out.puts "#{ids.size} need repair. To repair them, run:"
      out.puts "bundle exec rake scholar:thumbnails:repair IDS=#{ids.join(',')}"
    end

    # FileSets that should have a thumbnail but have none on disk, then works with members
    # whose index shows the default thumbnail
    def self.candidate_ids
      file_sets = solr_docs('has_model_ssim:FileSet', 'id,mime_type_ssi').select do |doc|
        mime_type = doc['mime_type_ssi']
        thumbnail_expected = thumbnail_mime_type?(mime_type) || UNIDENTIFIED_MIME_TYPES.include?(mime_type)
        thumbnail_expected && !thumbnail_on_disk?(doc['id'])
      end
      models = Hyrax.config.curation_concerns.map(&:to_s).join(' OR ')
      query = "has_model_ssim:(#{models}) AND member_ids_ssim:[* TO *]"
      works = solr_docs(query, 'id,thumbnail_path_ss').reject do |doc|
        doc['thumbnail_path_ss'].to_s.match?(%r{/downloads/|/assets/audio})
      end
      (file_sets + works).map { |doc| doc['id'] }
    end

    def self.solr_docs(query, fields)
      ActiveFedora::SolrService.query(query, fl: fields, rows: ActiveFedora::SolrService.count(query))
    end

    def self.thumbnail_mime_type?(mime_type)
      (::FileSet.pdf_mime_types + ::FileSet.office_document_mime_types +
        ::FileSet.video_mime_types + ::FileSet.image_mime_types).include?(mime_type)
    end

    def self.thumbnail_on_disk?(id)
      File.exist?(Hyrax::DerivativePath.derivative_path_for_reference(id, 'thumbnail'))
    end

    def initialize(dry_run: true)
      @dry_run = dry_run
      @checked_work_ids = Set.new
    end

    # @param id [String] a FileSet or work id
    # @return [Array<String>] what was found, and what was (or would be) done about it
    def repair(id)
      @report = []
      @fixable = false
      object = find_object(id)
      if object.nil?
        note 'not found'
      elsif object.file_set?
        repair_file_set(object)
      elsif object.try(:work?)
        repair_work(object)
      else
        note "#{object.class} is not a FileSet or a work"
      end
      @report
    end

    # Whether the last #repair found something it changed, or would change in a dry run
    def fixable?
      @fixable
    end

    private

    # The work is fixed first: once it points at this FileSet, CreateDerivativesJob
    # reindexes it when the thumbnail is made (see hacks/create_derivatives_job.rb)
    def repair_file_set(file_set)
      work = parent_work(file_set)
      work ? repair_work(work) : note('not a member of any work')

      original_file = file_set.original_file
      original_file ? repair_derivatives(file_set, original_file) : reingest(file_set)
    end

    def repair_derivatives(file_set, original_file)
      working_copy = stale_working_copy(file_set, original_file)
      mime_type = file_set.mime_type
      if working_copy
        act("working copy #{working_copy} doesn't match the file in Fedora",
            'delete it, characterize and create derivatives again') do
          FileUtils.rm_f(working_copy)
          CharacterizeJob.perform_later(file_set, original_file.id)
        end
      elsif UNIDENTIFIED_MIME_TYPES.include?(mime_type)
        # CharacterizeJob queues CreateDerivativesJob when it finishes
        act("file type #{mime_type.inspect} was not identified", 'characterize and create derivatives again') do
          CharacterizeJob.perform_later(file_set, original_file.id)
        end
      elsif !self.class.thumbnail_mime_type?(mime_type)
        note "no thumbnail is made for #{mime_type}"
      elsif !self.class.thumbnail_on_disk?(file_set.id)
        act('no thumbnail on disk', 'create derivatives from the original file') do
          CreateDerivativesJob.perform_later(file_set, original_file.id)
        end
      end
    end

    # Hyrax::WorkingDirectory reuses any file already at this path without checking it, and
    # writes it in place, so a copy cut short by a killed pod is used by every later job
    def stale_working_copy(file_set, original_file)
      return if original_file.original_name.blank? || original_file.size.nil?

      path = Hyrax::WorkingDirectory.send(:full_filename, file_set.id, original_file.original_name)
      path if File.exist?(path) && File.size(path) != original_file.size.to_i
    end

    # IngestJob was lost before the file reached Fedora. AttachFilesToWorkJob won't ingest
    # it again because the upload is already marked with this FileSet.
    def reingest(file_set)
      uploaded_file = uploaded_file_for(file_set)
      return note('no file in Fedora and the upload is gone; upload the file again') unless uploaded_file

      act('no file in Fedora', "re-ingest upload #{uploaded_file.id}") do
        wrapper = JobIoWrapper.create_with_varied_file_handling!(user: uploaded_file.user, file: uploaded_file,
                                                                 relation: :original_file, file_set: file_set)
        IngestJob.perform_later(wrapper)
      end
    end

    def repair_work(work)
      return unless @checked_work_ids.add?(work.id)

      if broken?(find_object(work.thumbnail_id))
        replace_thumbnail(work)
      elsif indexed_thumbnail(work) != Hyrax::WorkThumbnailPathService.call(work)
        act('work index shows the wrong thumbnail', 'reindex it') { work.update_index }
      end
    end

    def replace_thumbnail(work)
      problem = work.thumbnail_id.blank? ? 'work has no thumbnail' : "work thumbnail #{work.thumbnail_id} has no file"
      replacement = work.file_sets.find { |file_set| restorable?(file_set) }
      return note("#{problem} and none of its FileSets has a file") unless replacement

      replace_representative = broken?(find_object(work.representative_id))
      act(problem, "use #{replacement.id}") do
        work.thumbnail = replacement
        work.representative = replacement if replace_representative
        work.save!
      end
    end

    # Missing, or a FileSet that has no file and can't get one back
    def broken?(object)
      object.nil? || (object.file_set? && !restorable?(object))
    end

    # A FileSet that has its file, or whose upload can be ingested again
    def restorable?(file_set)
      file_set.original_file.present? || uploaded_file_for(file_set).present?
    end

    def uploaded_file_for(file_set)
      uploaded_file = Hyrax::UploadedFile.find_by(file_set_uri: file_set.uri.to_s)
      uploaded_file if uploaded_file && File.exist?(uploaded_file.uploader.path.to_s)
    end

    # in_works comes back empty for some FileSets, so fall back to Solr as the patches in
    # config/initializers/hacks do
    def parent_work(file_set)
      return file_set.parent if file_set.parent

      ids = ActiveFedora::SolrService.query("{!field f=member_ids_ssim}#{file_set.id}", fl: ActiveFedora.id_field)
                                     .map { |x| x.fetch(ActiveFedora.id_field) }
      find_object(ids.first)
    end

    def indexed_thumbnail(work)
      ActiveFedora::SolrService.query("{!field f=id}#{work.id}", fl: 'thumbnail_path_ss', rows: 1)
                               .first&.fetch('thumbnail_path_ss', nil)
    end

    def find_object(id)
      ActiveFedora::Base.find(id) if id.present?
    rescue ActiveFedora::ObjectNotFoundError, Ldp::Gone
      nil
    end

    def act(problem, fix)
      @fixable = true
      if @dry_run
        note "#{problem} -> would #{fix}"
      else
        yield
        note "#{problem} -> #{fix}"
      end
    end

    def note(line)
      @report << line
    end
  end
end
