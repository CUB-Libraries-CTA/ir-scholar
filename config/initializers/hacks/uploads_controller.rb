# frozen_string_literal: true

## CUBL Change:
# Add chunked upload support to Hyrax 3.6, which otherwise receives each file in
# one request. A multi-GB file in one request is written to the pod's disk several
# times (Puma tempfile, Rack multipart tempfile, CarrierWave cache, CarrierWave
# store), which can exhaust ephemeral storage and restart the pod.
#
# With Hyrax.config.uploader[:maxChunkSize] set, jQuery File Upload sends each
# chunk as its own POST with a "Content-Range: bytes first-last/total" header:
#   * the first chunk creates the UploadedFile as usual
#   * later chunks carry upload_id and are appended to the stored file
# Each response sets "Range: bytes=0-<last byte stored>" so the client (see
# app/assets/javascripts/hyrax_chunked_uploads.js) can resume after a failure.
Hyrax::UploadsController.class_eval do
  def create
    range = chunk_range
    return head(:bad_request) if params[:upload_id].present? && range.nil?
    return create_upload if range.nil?
    return head(:payload_too_large) if range[:total] > Hyrax.config.uploader[:maxFileSize]
    return head(:bad_request) unless valid_chunk?(range)

    params[:upload_id].present? ? append_chunk(range) : create_upload
  end

  private

  # The chunk's size matches its range, the range ends within the file's total (so appends
  # can't grow a file past maxFileSize), and a chunk that starts a new upload starts at byte 0
  def valid_chunk?(range)
    range[:first] <= range[:last] && range[:last] < range[:total] &&
      params[:files].first.size == range[:last] - range[:first] + 1 &&
      (params[:upload_id].present? || range[:first].zero?)
  end

  def create_upload
    @upload.attributes = { file: params[:files].first,
                           user: current_user }
    @upload.save!
    set_stored_range(@upload.file.size)
    render :create
  end

  def append_chunk(range)
    @upload = Hyrax::UploadedFile.find_by(id: params[:upload_id], user_id: current_user.id)
    return head(:not_found) if @upload.nil?

    path = @upload.file.path
    # Never create a missing file: the chunk may have reached a pod that can't see the upload volume
    return head(:not_found) unless path && File.file?(path)

    File.open(path, File::WRONLY | File::APPEND, binmode: true) do |stored|
      # Serialize appends so a retried chunk can't interleave with one still being written
      stored.flock(File::LOCK_EX)
      # A chunk that is already stored is a retry whose response was lost; acknowledge it
      # without appending. Any other mismatch (a gap, or a chunk cut short by a crash) gets a
      # 416 whose Range header tells the client where to resume.
      if range[:last] >= stored.size
        if stored.size != range[:first]
          set_stored_range(stored.size)
          return head(:range_not_satisfiable)
        end
        IO.copy_stream(params[:files].first.path, stored)
        stored.flush
      end
      set_stored_range(stored.size)
    end
    render :create
  end

  # Parses "bytes first-last/total" into a hash, or nil for a request that isn't chunked
  def chunk_range
    match = %r{\Abytes (\d+)-(\d+)/(\d+)\z}.match(request.headers['Content-Range'].to_s)
    match && { first: match[1].to_i, last: match[2].to_i, total: match[3].to_i }
  end

  # Tells jQuery File Upload how many bytes the server holds, so it resumes from there
  def set_stored_range(size)
    response.headers['Range'] = "bytes=0-#{size - 1}"
  end
end
