# frozen_string_literal: true

require 'rails_helper'

# Covers the CUBL patch in config/initializers/hacks/create_derivatives_job.rb
RSpec.describe CreateDerivativesJob do
  let(:file_set) do
    instance_double(FileSet, id: 'abcdefghi', video?: false, parent: nil,
                             create_derivatives: nil, reload: nil, update_index: nil)
  end
  let(:work) { instance_double(Article, thumbnail_id: 'abcdefghi') }

  before do
    allow(Hyrax::WorkingDirectory).to receive(:find_or_retrieve).and_return('/tmp/paper.pdf')
    allow(ActiveFedora::SolrService).to receive(:query)
      .with('{!field f=member_ids_ssim}abcdefghi', fl: ActiveFedora.id_field)
      .and_return([{ 'id' => 'work12345' }])
    allow(ActiveFedora::Base).to receive(:find).with('work12345').and_return(work)
  end

  it 'reindexes the work through Solr when in_works is empty' do
    expect(work).to receive(:update_index)
    described_class.perform_now(file_set, 'abcdefghi/files/1')
  end

  it 'leaves the work alone when this FileSet is not its thumbnail' do
    allow(work).to receive(:thumbnail_id).and_return('other1234')
    expect(work).not_to receive(:update_index)
    described_class.perform_now(file_set, 'abcdefghi/files/1')
  end

  it 'does nothing to a parent when the FileSet is not in any work' do
    allow(ActiveFedora::SolrService).to receive(:query).and_return([])
    expect { described_class.perform_now(file_set, 'abcdefghi/files/1') }.not_to raise_error
  end
end
