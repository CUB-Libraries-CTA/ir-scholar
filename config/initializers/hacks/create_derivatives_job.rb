# frozen_string_literal: true

## CUBL Change:
# Find the parent work through Solr when in_works comes back empty, as the other hacks
# here do. Otherwise the work isn't reindexed and keeps showing the default thumbnail
# after the FileSet it uses as its thumbnail gets one.
CreateDerivativesJob.class_eval do
  def perform(file_set, file_id, filepath = nil)
    return if file_set.video? && !Hyrax.config.enable_ffmpeg

    filename = Hyrax::WorkingDirectory.find_or_retrieve(file_id, file_set.id, filepath)

    file_set.create_derivatives(filename)

    # Reload from Fedora and reindex for thumbnail and extracted text
    file_set.reload
    file_set.update_index
    parent = parent_work(file_set)
    parent.update_index if parent&.thumbnail_id == file_set.id
  end

  private

  def parent_work(file_set)
    return file_set.parent if file_set.parent

    ids = ActiveFedora::SolrService.query("{!field f=member_ids_ssim}#{file_set.id}",
                                          fl: ActiveFedora.id_field)
                                   .map { |x| x.fetch(ActiveFedora.id_field) }
    ActiveFedora::Base.find(ids.first.to_s) if ids.any?
  end
end
