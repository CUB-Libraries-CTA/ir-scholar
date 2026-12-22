# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::DuplicateMemberProxies do
  let(:out) { StringIO.new }
  let(:work_id) { 'work12345' }
  # fs1's oldest proxy is proxy1, to show the oldest is kept whatever order Fedora gives
  let(:work) { build_work(work_id, [['fs1', 1], ['fs1', 3], ['fs1', 2], ['fs2', 1]]) }

  # Stubs <work>/members to hold one proxy per [target_id, days_old] pair, in that order
  def build_work(id, proxies)
    container = instance_double(ActiveFedora::IndirectContainer, contained_ids: stub_proxies(id, proxies))
    Article.new(title: ['A title']).tap do |w|
      allow(w).to receive(:id).and_return(id)
      allow(w).to receive(:association).with(:members).and_return(double(container: container))
    end
  end

  def stub_proxies(id, proxies)
    proxies.each_with_index.map do |(target_id, days_old), index|
      stub_proxy("#{id}/members/proxy#{index}", target_id, days_old)
    end
  end

  # @return [RDF::URI] the proxy's URI, as IndirectContainer#contained_ids gives it
  def stub_proxy(proxy_id, target_id, days_old)
    proxy = instance_double(ActiveFedora::Aggregation::Proxy, target_id: target_id, delete: nil,
                                                              create_date: DateTime.now - days_old)
    allow(ActiveFedora::Aggregation::Proxy).to receive(:find).with(proxy_id).and_return(proxy)
    RDF::URI(ActiveFedora::Base.id_to_uri(proxy_id))
  end

  def proxy(proxy_id)
    ActiveFedora::Aggregation::Proxy.find(proxy_id)
  end

  def add_work(id, proxies)
    allow(ActiveFedora::Base).to receive(:find).with(id).and_return(build_work(id, proxies))
  end

  def add_sipity_entity(model, id)
    Sipity::Entity.new(proxy_for_global_id: "gid://scholar/#{model}/#{id}", workflow_id: 1).save!(validate: false)
  end

  def run(ids: work_id, dry_run: true, full: false)
    described_class.run(ids: ids, full: full, dry_run: dry_run, out: out)
    out.string
  end

  before do
    allow(ActiveFedora::Base).to receive(:find).with(work_id).and_return(work)
  end

  context 'with dry_run' do
    it 'reports each member with more than one proxy, and no other' do
      output = run

      expect(output).to include("#{work_id}: Article member fs1 has 3 proxies\n")
      expect(output).not_to include('member fs2')
    end

    it 'deletes nothing' do
      run

      4.times { |index| expect(proxy("#{work_id}/members/proxy#{index}")).not_to have_received(:delete) }
    end

    it 'counts the proxies beyond one per member' do
      add_work('other1234', [['fs3', 1], ['fs3', 2]])

      expect(run(ids: "#{work_id},other1234"))
        .to include('Checked 2 works; 2 have duplicate member proxies (3 extra in all) (dry run, nothing was changed)')
    end

    it 'gives the command to delete the extra proxies of the works that have them' do
      add_work('clean1234', [['fs3', 1], ['fs4', 1]])

      expect(run(ids: "clean1234 #{work_id}")).to include('Checked 2 works; 1 has duplicate member proxies')
        .and include("rake scholar:fedora:delete_duplicate_member_proxies IDS=#{work_id}\n")
    end

    it 'says when no work has duplicates' do
      add_work('clean1234', [['fs3', 1], ['fs4', 1]])
      output = run(ids: 'clean1234')

      expect(output).to include('Checked 1 works; 0 have duplicate member proxies (0 extra in all)')
      expect(output).not_to include('IDS=')
    end
  end

  context 'without dry_run' do
    it 'deletes all but the oldest proxy for each member' do
      run(dry_run: false)

      expect(proxy("#{work_id}/members/proxy0")).to have_received(:delete)
      expect(proxy("#{work_id}/members/proxy1")).not_to have_received(:delete)
      expect(proxy("#{work_id}/members/proxy2")).to have_received(:delete)
    end

    it 'keeps the only proxy of a member without duplicates' do
      run(dry_run: false)

      expect(proxy("#{work_id}/members/proxy3")).not_to have_received(:delete)
    end

    it 'says what was deleted, without the delete command' do
      output = run(dry_run: false)

      expect(output).to include("#{work_id}: Article member fs1 has 3 proxies; deleted all but the oldest")
        .and include('Checked 1 works; 1 has duplicate member proxies (2 extra in all), now deleted')
      expect(output).not_to include('IDS=')
    end

    it 'reports a proxy that could not be deleted and keeps going' do
      allow(proxy("#{work_id}/members/proxy0")).to receive(:delete).and_raise(Ldp::HttpError, 'refused')
      add_work('other1234', [['fs3', 1], ['fs3', 2]])

      expect(run(ids: "#{work_id},other1234", dry_run: false))
        .to include("#{work_id}: error: Ldp::HttpError: refused")
        .and include('other1234: Article member fs3 has 2 proxies; deleted all but the oldest')
    end
  end

  it 'handles a work with no members' do
    add_work('empty1234', [])

    expect(run(ids: 'empty1234')).to include('Checked 1 works; 0 have duplicate member proxies')
  end

  it 'reports a work that is gone and keeps checking the rest' do
    allow(ActiveFedora::Base).to receive(:find).with('gone12345').and_raise(Ldp::Gone)

    expect(run(ids: "gone12345,#{work_id}")).to include('gone12345: not found')
      .and include("#{work_id}: Article member fs1 has 3 proxies")
  end

  it 'reports an error reading a proxy and keeps checking the rest' do
    add_work('broken123', [['fs3', 1]])
    allow(ActiveFedora::Aggregation::Proxy).to receive(:find).with('broken123/members/proxy0')
                                                             .and_raise(Ldp::Gone, 'gone')

    expect(run(ids: "broken123,#{work_id}")).to include('broken123: error: Ldp::Gone: gone')
      .and include("#{work_id}: Article member fs1 has 3 proxies")
  end

  it 'reports progress so a long run can be followed' do
    stub_const("#{described_class}::PROGRESS_EVERY", 1)

    expect(run).to include('Progress: 1 of 1')
  end

  context 'when no ids are given' do
    # Solr's member proxies as [work, member] pairs: work12345 has fs1 twice; fs9 has one
    # proxy in each of two works, which isn't a duplicate
    let(:solr_proxies) { [[work_id, 'fs1'], [work_id, 'fs1'], [work_id, 'fs2'], %w[other1234 fs9], %w[third123 fs9]] }

    before do
      add_work('other1234', [['fs9', 1]])
      facet = solr_proxies.map(&:last).tally.select { |_, count| count > 1 }.flatten
      allow(ActiveFedora::SolrService).to receive(:get)
        .and_return('facet_counts' => { 'facet_fields' => { 'proxyFor_ssim' => facet } })
      allow(ActiveFedora::SolrService).to receive(:query) do |_, fq:, **|
        target_ids = fq.delete_prefix('{!terms f=proxyFor_ssim}').split(',')
        solr_proxies.select { |_, target| target_ids.include?(target) }.each_with_index.map do |(work, target), index|
          { 'id' => "#{work}/members/uuid#{index}", 'proxyFor_ssim' => [target] }
        end
      end
    end

    it 'checks the works Solr shows with more than one proxy for a member' do
      expect(run(ids: nil)).to include('Checked 1 works; 1 has duplicate member proxies')
        .and include("IDS=#{work_id}\n")
    end

    it 'asks Solr for every proxy of the duplicated members, in batches' do
      stub_const("#{described_class}::SOLR_BATCH", 1)
      run(ids: nil)

      expect(ActiveFedora::SolrService).to have_received(:query)
        .with(described_class::MEMBER_PROXY_QUERY, hash_including(fq: '{!terms f=proxyFor_ssim}fs1', rows: 2))
      expect(ActiveFedora::SolrService).to have_received(:query)
        .with(described_class::MEMBER_PROXY_QUERY, hash_including(fq: '{!terms f=proxyFor_ssim}fs9', rows: 2))
    end
  end

  it 'checks every work with a Sipity entity when full' do
    add_work('other1234', [['fs9', 1]])
    add_sipity_entity('Article', work_id)
    add_sipity_entity('Dataset', 'other1234')

    expect(run(ids: nil, full: true)).to include('Checked 2 works; 1 has duplicate member proxies')
      .and include("IDS=#{work_id}")
  end
end
