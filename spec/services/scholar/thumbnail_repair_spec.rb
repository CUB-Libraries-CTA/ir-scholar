# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Scholar::ThumbnailRepair do
  subject(:repair) { described_class.new(dry_run: dry_run) }

  let(:dry_run) { false }
  let(:dir) { Dir.mktmpdir }
  let(:fs_id) { 'abcdefghi' }
  let(:work_id) { 'work12345' }
  let(:download_path) { "/downloads/#{fs_id}?file=thumbnail" }
  let(:original_file) do
    instance_double(Hydra::PCDM::File, id: "#{fs_id}/files/1", original_name: 'paper.pdf', size: 4)
  end
  let(:file_set) do
    instance_double(FileSet, id: fs_id, uri: RDF::URI("http://fedora/#{fs_id}"), file_set?: true,
                             original_file: original_file, mime_type: 'application/pdf', parent: work)
  end
  let(:work) do
    instance_double(Article, id: work_id, file_set?: false, work?: true, thumbnail_id: fs_id,
                             representative_id: fs_id)
  end

  def thumbnail_path(id)
    Hyrax::DerivativePath.derivative_path_for_reference(id, 'thumbnail')
  end

  def write_thumbnail(id)
    FileUtils.mkdir_p(File.dirname(thumbnail_path(id)))
    File.write(thumbnail_path(id), 'jpg')
  end

  def working_copy_path
    Hyrax::WorkingDirectory.send(:full_filename, fs_id, 'paper.pdf')
  end

  def index_work_thumbnail(path)
    allow(ActiveFedora::SolrService).to receive(:query)
      .with("{!field f=id}#{work_id}", fl: 'thumbnail_path_ss', rows: 1)
      .and_return([{ 'thumbnail_path_ss' => path }])
  end

  before do
    allow(work).to receive(:file_sets).and_return([file_set])
    allow(Hyrax.config).to receive(:derivatives_path).and_return(File.join(dir, 'derivatives'))
    allow(Hyrax.config).to receive(:working_path).and_return(File.join(dir, 'uploads'))
    allow(ActiveFedora::Base).to receive(:find).with(fs_id).and_return(file_set)
    allow(ActiveFedora::Base).to receive(:find).with(work_id).and_return(work)
    allow(Hyrax::WorkThumbnailPathService).to receive(:call).with(work).and_return(download_path)
    index_work_thumbnail(download_path)
    allow(Hyrax::UploadedFile).to receive(:find_by).and_return(nil)
  end

  after { FileUtils.remove_entry(dir) }

  context 'when the FileSet has no file in Fedora' do
    let(:original_file) { nil }
    let(:uploaded_file) do
      instance_double(Hyrax::UploadedFile, id: 7, user: instance_double(User),
                                           uploader: instance_double(Hyrax::UploadedFileUploader, path: upload_path))
    end
    let(:upload_path) { File.join(dir, 'upload.pdf').tap { |f| File.write(f, 'data') } }

    it 're-ingests from the upload, which AttachFilesToWorkJob would skip' do
      allow(Hyrax::UploadedFile).to receive(:find_by).with(file_set_uri: "http://fedora/#{fs_id}").and_return(uploaded_file)
      wrapper = instance_double(JobIoWrapper)
      expect(JobIoWrapper).to receive(:create_with_varied_file_handling!)
        .with(user: uploaded_file.user, file: uploaded_file, relation: :original_file, file_set: file_set)
        .and_return(wrapper)
      expect(IngestJob).to receive(:perform_later).with(wrapper)

      expect(repair.repair(fs_id)).to include(/re-ingest upload 7/)
    end

    it 'reports the FileSet when the upload is gone' do
      expect(IngestJob).not_to receive(:perform_later)
      expect(repair.repair(fs_id)).to include(/upload the file again/)
    end
  end

  it 'characterizes again when the file type was not identified' do
    allow(file_set).to receive(:mime_type).and_return('application/octet-stream')
    expect(CharacterizeJob).to receive(:perform_later).with(file_set, original_file.id)

    expect(repair.repair(fs_id)).to include(/not identified/)
  end

  it 'deletes a working copy that does not match Fedora and characterizes again' do
    FileUtils.mkdir_p(File.dirname(working_copy_path))
    File.write(working_copy_path, 'tr')
    expect(CharacterizeJob).to receive(:perform_later).with(file_set, original_file.id)

    expect(repair.repair(fs_id)).to include(/working copy/)
    expect(File.exist?(working_copy_path)).to be false
  end

  it 'keeps a working copy that matches Fedora' do
    FileUtils.mkdir_p(File.dirname(working_copy_path))
    File.write(working_copy_path, 'data')
    write_thumbnail(fs_id)

    expect(repair.repair(fs_id)).to be_empty
    expect(File.exist?(working_copy_path)).to be true
  end

  it 'creates derivatives from the original file only when the thumbnail is missing' do
    expect(CreateDerivativesJob).to receive(:perform_later).with(file_set, original_file.id).once

    expect(repair.repair(fs_id)).to include(/no thumbnail on disk/)
  end

  it 'leaves file types that get no thumbnail alone' do
    allow(file_set).to receive(:mime_type).and_return('application/zip')
    expect(CreateDerivativesJob).not_to receive(:perform_later)

    expect(repair.repair(fs_id)).to include(%r{no thumbnail is made for application/zip})
  end

  context 'when the work has no thumbnail' do
    before do
      write_thumbnail(fs_id)
      allow(work).to receive(:thumbnail_id).and_return(nil)
      allow(work).to receive(:representative_id).and_return(nil)
    end

    it 'points the work at the FileSet' do
      expect(work).to receive(:thumbnail=).with(file_set)
      expect(work).to receive(:representative=).with(file_set)
      expect(work).to receive(:save!)

      expect(repair.repair(work_id)).to include(/work has no thumbnail -> use #{fs_id}/o)
    end

    it 'sets the thumbnail before queuing derivatives, so the job reindexes the work' do
      File.delete(thumbnail_path(fs_id))
      allow(work).to receive(:thumbnail=)
      allow(work).to receive(:representative=)
      expect(work).to receive(:save!).ordered
      expect(CreateDerivativesJob).to receive(:perform_later).ordered

      repair.repair(fs_id)
    end

    context 'with dry_run' do
      let(:dry_run) { true }

      it 'changes nothing' do
        expect(work).not_to receive(:save!)
        expect(repair.repair(work_id)).to include(/would use #{fs_id}/o)
      end
    end
  end

  it 'replaces a thumbnail that points at a deleted FileSet' do
    write_thumbnail(fs_id)
    allow(work).to receive(:thumbnail_id).and_return('gone12345')
    allow(ActiveFedora::Base).to receive(:find).with('gone12345').and_raise(Ldp::Gone)
    expect(work).to receive(:thumbnail=).with(file_set)
    expect(work).not_to receive(:representative=)
    expect(work).to receive(:save!)

    expect(repair.repair(work_id)).to include(/gone12345 has no file/)
  end

  it 'reindexes a work whose index shows the wrong thumbnail' do
    write_thumbnail(fs_id)
    index_work_thumbnail('/assets/work.png')
    expect(work).to receive(:update_index)

    expect(repair.repair(work_id)).to include(/reindex/)
  end

  it 'finds the work through Solr when in_works is empty' do
    write_thumbnail(fs_id)
    allow(file_set).to receive(:parent).and_return(nil)
    allow(ActiveFedora::SolrService).to receive(:query)
      .with("{!field f=member_ids_ssim}#{fs_id}", fl: ActiveFedora.id_field)
      .and_return([{ 'id' => work_id }])
    index_work_thumbnail('/assets/work.png')
    expect(work).to receive(:update_index)

    repair.repair(fs_id)
  end

  it 'reports a FileSet that is not in any work' do
    write_thumbnail(fs_id)
    allow(file_set).to receive(:parent).and_return(nil)
    allow(ActiveFedora::SolrService).to receive(:query)
      .with("{!field f=member_ids_ssim}#{fs_id}", fl: ActiveFedora.id_field).and_return([])

    expect(repair.repair(fs_id)).to include(/not a member of any work/)
  end

  describe '.run' do
    let(:out) { StringIO.new }

    before do
      write_thumbnail(fs_id)
      allow(ActiveFedora::Base).to receive(:find).with('zipfile01').and_return(zip_file_set)
    end

    let(:zip_file_set) do
      instance_double(FileSet, id: 'zipfile01', file_set?: true, original_file: original_file,
                               mime_type: 'application/zip', parent: work)
    end

    it 'ends a dry run with the repair command for the ids that need it' do
      index_work_thumbnail('/assets/work.png')
      described_class.run(ids: "#{fs_id},zipfile01", dry_run: true, out: out)

      expect(out.string.lines.last).to eq "bundle exec rake scholar:thumbnails:repair IDS=#{fs_id}\n"
    end

    it 'says so when nothing needs repair' do
      described_class.run(ids: 'zipfile01', dry_run: true, out: out)

      expect(out.string).to end_with("Nothing to repair\n")
    end

    it 'leaves the command out of a repair run' do
      index_work_thumbnail('/assets/work.png')
      allow(work).to receive(:update_index)
      described_class.run(ids: fs_id, dry_run: false, out: out)

      expect(out.string).not_to include('IDS=')
    end
  end

  describe '.candidate_ids' do
    it 'finds FileSets missing a thumbnail and works showing none' do
      write_thumbnail('hasthumb1')
      allow(ActiveFedora::SolrService).to receive(:count).and_return(5)
      allow(ActiveFedora::SolrService).to receive(:query)
        .with('has_model_ssim:FileSet', fl: 'id,mime_type_ssi', rows: 5)
        .and_return([{ 'id' => 'nothumb01', 'mime_type_ssi' => 'application/pdf' },
                     { 'id' => 'hasthumb1', 'mime_type_ssi' => 'application/pdf' },
                     { 'id' => 'nochar001' },
                     { 'id' => 'zipfile01', 'mime_type_ssi' => 'application/zip' }])
      allow(ActiveFedora::SolrService).to receive(:query)
        .with(/member_ids_ssim:\[\* TO \*\]/, fl: 'id,thumbnail_path_ss', rows: 5)
        .and_return([{ 'id' => 'defaultw1', 'thumbnail_path_ss' => '/assets/work-123.png' },
                     { 'id' => 'goodwork1', 'thumbnail_path_ss' => '/downloads/x?file=thumbnail' },
                     { 'id' => 'audiowrk1', 'thumbnail_path_ss' => '/assets/audio-123.png' }])

      expect(described_class.candidate_ids).to eq %w[nothumb01 nochar001 defaultw1]
    end
  end
end
