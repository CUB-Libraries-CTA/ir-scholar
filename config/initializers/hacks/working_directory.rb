# frozen_string_literal: true

## CUBL Change:
# Stream the file from Fedora to the working directory in chunks instead of reading it
# all into memory (file.content), which got workers OOM-killed on large files. It's
# written under a temporary name and renamed into place, so a copy cut short by a killed
# pod is never left where find_or_retrieve would reuse it. Each call gets its own
# temporary name because CharacterizeJob and CreateDerivativesJob can fetch the same file
# at once.
Hyrax::WorkingDirectory.singleton_class.class_eval do
  def copy_repository_resource_to_working_directory(file, id)
    Rails.logger.debug "Streaming #{file.original_name} (#{file.id}) from the repository to the working directory"
    working_path = full_filename(id, file.original_name)
    FileUtils.mkdir_p(File.dirname(working_path))
    partial_path = "#{working_path}.#{SecureRandom.hex(4)}.partial"
    File.open(partial_path, 'wb') do |output|
      file.stream.each { |chunk| output.write(chunk) }
    end
    File.rename(partial_path, working_path)
    working_path
  ensure
    FileUtils.rm_f(partial_path) if partial_path
  end
end
