# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::OversizedValueReport do
  let(:out) { StringIO.new }
  let(:limit) { described_class::MAX_TERM_BYTES }
  let(:work_id) { 'work12345' }
  let(:work) { build_work(work_id, abstract: ['a' * (limit + 1)]) }

  def build_work(id, attributes)
    Article.new(title: ['A title'], **attributes).tap { |w| allow(w).to receive(:id).and_return(id) }
  end

  def index_work(id, modified)
    docs = modified ? [{ 'system_modified_dtsi' => modified }] : []
    allow(ActiveFedora::SolrService).to receive(:query)
      .with("{!field f=id}#{id}", fl: 'system_modified_dtsi', rows: 1)
      .and_return(docs)
  end

  def add_sipity_entity(model, id)
    Sipity::Entity.new(proxy_for_global_id: "gid://scholar/#{model}/#{id}", workflow_id: 1).save!(validate: false)
  end

  def report(ids: work_id)
    described_class.run(ids: ids, out: out)
    out.string
  end

  before do
    allow(ActiveFedora::Base).to receive(:find).with(work_id).and_return(work)
    index_work(work_id, '2020-02-11T19:45:17Z')
  end

  it 'reports a value over the limit with the date Solr last indexed the work' do
    expect(report).to include(
      "#{work_id}: Article abstract is #{limit + 1} bytes; Solr last indexed 2020-02-11T19:45:17Z"
    )
  end

  it 'reports a work over the limit that is missing from Solr' do
    index_work(work_id, nil)

    expect(report).to include("#{work_id}: Article abstract is #{limit + 1} bytes; not in Solr")
  end

  it 'does not report a value exactly at the limit' do
    work.abstract = ['a' * limit]

    expect(report).not_to include('abstract is')
  end

  it 'counts bytes, not characters' do
    # Two bytes each in UTF-8, so under the limit in characters but over it in bytes
    work.abstract = ['é' * ((limit / 2) + 1)]

    expect(report).to include("Article abstract is #{limit + 2} bytes")
  end

  it 'checks properties other than abstract' do
    work.abstract = []
    work.description = ['d' * (limit + 1)]

    expect(report).to include("#{work_id}: Article description is #{limit + 1} bytes")
  end

  it 'reports a work that is gone and keeps checking the rest' do
    allow(ActiveFedora::Base).to receive(:find).with('gone12345').and_raise(Ldp::Gone)

    expect(report(ids: "gone12345,#{work_id}")).to include('gone12345: not found')
      .and include("#{work_id}: Article abstract is")
  end

  it 'lists the works over the limit as IDS' do
    small = build_work('small1234', abstract: ['short'])
    allow(ActiveFedora::Base).to receive(:find).with('small1234').and_return(small)

    expect(report(ids: "small1234 #{work_id}")).to include('Checked 2 works; 1 has a value over the limit')
      .and include("IDS=#{work_id}")
  end

  it 'says when no work is over the limit' do
    work.abstract = ['short']

    expect(report).to include('Checked 1 works; 0 have a value over the limit')
  end

  it 'reports progress so a long run can be followed' do
    stub_const("#{described_class}::PROGRESS_EVERY", 1)

    expect(report).to include('Progress: 1 of 1')
  end

  context 'when no ids are given' do
    let(:other) { build_work('other1234', abstract: ['short']) }

    before do
      allow(ActiveFedora::Base).to receive(:find).with('other1234').and_return(other)
      add_sipity_entity('Article', work_id)
      add_sipity_entity('Dataset', 'other1234')
    end

    it 'checks every work with a Sipity entity' do
      expect(report(ids: nil)).to include('Checked 2 works; 1 has a value over the limit')
        .and include("IDS=#{work_id}")
    end
  end
end
