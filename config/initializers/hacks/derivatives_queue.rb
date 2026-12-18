# frozen_string_literal: true

## CUBL Change:
# Characterization (FITS) and derivatives (Ghostscript, ImageMagick, LibreOffice) take far
# more memory than other jobs, so they can go to their own queue, processed by a separate
# Sidekiq deployment with low concurrency (see misc/production-deploy.md). Until
# SIDEKIQ_DERIVATIVES_QUEUE is set they stay on the ingest queue, so deploying this before
# that worker is running doesn't leave jobs unprocessed. The block is evaluated when a job
# is queued, so the setting applies to whichever pod queues it.
[CharacterizeJob, CreateDerivativesJob].each do |job_class|
  job_class.queue_as { ENV['SIDEKIQ_DERIVATIVES_QUEUE'].presence || Hyrax.config.ingest_queue_name }
end
