# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::AbstractCleanup do
  let(:out) { StringIO.new }
  let(:backup) { StringIO.new }
  let(:work_id) { 'work12345' }
  let(:word_html) { '<p><!-- [if gte mso 9]><xml><w:WordDocument/></xml><![endif]--></p><p class="MsoNormal">Text</p>' }
  let(:work) { build_work(work_id, abstract: [word_html]) }

  def build_work(id, attributes)
    Article.new(title: ['A title'], **attributes).tap do |w|
      allow(w).to receive(:id).and_return(id)
      allow(w).to receive(:save!)
    end
  end

  def clean(ids: work_id, dry_run: false)
    described_class.run(ids: ids, dry_run: dry_run, out: out, backup: backup)
    out.string
  end

  before { allow(ActiveFedora::Base).to receive(:find).with(work_id).and_return(work) }

  context 'with a dry run' do
    it 'reports the size before and after and the cleaned value' do
      expect(clean(dry_run: true)).to include("#{work_id}: abstract #{word_html.bytesize} -> 11 bytes")
        .and include("#{work_id}:   <p>Text</p>")
    end

    it 'changes nothing' do
      clean(dry_run: true)

      expect(work).not_to have_received(:save!)
      expect(work.abstract.to_a).to eq([word_html])
      expect(backup.string).to be_empty
    end

    it 'says how to apply the cleanup' do
      expect(clean(dry_run: true)).to include('1 of 1 works would be cleaned (dry run, nothing was changed)')
        .and include("bundle exec rake scholar:abstracts:clean IDS=#{work_id}")
    end
  end

  it 'saves the cleaned abstract' do
    clean

    expect(work.abstract.to_a).to eq(['<p>Text</p>'])
    expect(work).to have_received(:save!)
    expect(out.string).to include('1 of 1 works cleaned')
  end

  it 'writes the original abstract to the backup before saving' do
    allow(work).to receive(:save!) { expect(backup.string).to include(work_id) }

    clean

    expect(JSON.parse(backup.string)).to eq('id' => work_id, 'abstract' => [word_html])
  end

  it 'leaves plain-text abstracts alone' do
    work.abstract = ['Significant at p < 0.05']

    expect(clean).to include("#{work_id}: nothing to clean")
    expect(work).not_to have_received(:save!)
  end

  it 'cleans only the HTML values of a work with several abstracts' do
    work.abstract = [word_html, 'Plain & simple']

    clean

    expect(work.abstract.to_a).to contain_exactly('<p>Text</p>', 'Plain & simple')
  end

  it 'skips a work that would still be over the limit and says so' do
    work.abstract = ["<p>#{'a' * Scholar::OversizedValueReport::MAX_TERM_BYTES}</p>"]

    expect(clean).to include("#{work_id}: abstract is still over the limit after cleaning; shorten it by hand")
    expect(work).not_to have_received(:save!)
  end

  it 'reports a work that is gone and keeps cleaning the rest' do
    allow(ActiveFedora::Base).to receive(:find).with('gone12345').and_raise(Ldp::Gone)

    expect(clean(ids: "gone12345,#{work_id}")).to include('gone12345: not found')
      .and include('1 of 2 works cleaned')
  end

  it 'reports an error saving a work and keeps cleaning the rest' do
    other = build_work('other1234', abstract: [word_html])
    allow(ActiveFedora::Base).to receive(:find).with('other1234').and_return(other)
    allow(work).to receive(:save!).and_raise(RuntimeError, 'Solr rejected it')

    expect(clean(ids: "#{work_id} other1234")).to include("#{work_id}: error: RuntimeError: Solr rejected it")
      .and include('1 of 2 works cleaned')
  end

  it 'requires ids' do
    expect { clean(ids: '') }.to raise_error(ArgumentError, /IDS/)
  end
end
