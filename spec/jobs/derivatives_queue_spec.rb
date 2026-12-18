# frozen_string_literal: true

require 'rails_helper'

# Covers the CUBL patch in config/initializers/hacks/derivatives_queue.rb
RSpec.describe 'derivatives queue' do
  [CharacterizeJob, CreateDerivativesJob].each do |job_class|
    describe job_class do
      def queue_env(value)
        allow(ENV).to receive(:[]).and_call_original
        allow(ENV).to receive(:[]).with('SIDEKIQ_DERIVATIVES_QUEUE').and_return(value)
      end

      it 'goes to SIDEKIQ_DERIVATIVES_QUEUE when it is set' do
        queue_env('derivatives')
        expect(job_class.new.queue_name).to eq 'derivatives'
      end

      it 'stays on the ingest queue until it is set' do
        queue_env(nil)
        expect(job_class.new.queue_name).to eq Hyrax.config.ingest_queue_name.to_s
      end

      it 'stays on the ingest queue when it is blank' do
        queue_env('')
        expect(job_class.new.queue_name).to eq Hyrax.config.ingest_queue_name.to_s
      end
    end
  end

  it 'leaves IngestJob, which needs the ClamAV sidecar, on the ingest queue' do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('SIDEKIQ_DERIVATIVES_QUEUE').and_return('derivatives')
    expect(IngestJob.new.queue_name).to eq Hyrax.config.ingest_queue_name.to_s
  end
end
