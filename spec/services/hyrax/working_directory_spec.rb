# frozen_string_literal: true

require 'rails_helper'

# Covers the CUBL patch in config/initializers/hacks/working_directory.rb
RSpec.describe Hyrax::WorkingDirectory do
  let(:dir) { Dir.mktmpdir }
  let(:id) { 'abcdefghi' }
  let(:working_path) { File.join(dir, 'ab', 'cd', 'ef', 'gh', id, 'paper.pdf') }
  # An instance_double raises if #content is called, so these prove the file isn't read into memory
  let(:file) { instance_double(Hydra::PCDM::File, id: "#{id}/files/1", original_name: 'paper.pdf', stream: body) }
  let(:body) { %w[first- second- third].to_enum }

  before { allow(Hyrax.config).to receive(:working_path).and_return(dir) }
  after { FileUtils.remove_entry(dir) }

  def leftovers
    Dir.glob(File.join(dir, '**', '*.partial'))
  end

  it 'streams the file from Fedora to the working directory' do
    expect(described_class.copy_repository_resource_to_working_directory(file, id)).to eq working_path
    expect(File.read(working_path)).to eq 'first-second-third'
    expect(leftovers).to be_empty
  end

  it 'leaves nothing at the working path when the stream is cut short' do
    broken_body = Enumerator.new do |y|
      y << 'first-'
      raise EOFError, 'end of file reached'
    end
    allow(file).to receive(:stream).and_return(broken_body)

    expect { described_class.copy_repository_resource_to_working_directory(file, id) }.to raise_error(EOFError)
    expect(File.exist?(working_path)).to be false
    expect(leftovers).to be_empty
  end

  it 'is what find_or_retrieve uses when there is no working copy yet' do
    allow(Hydra::PCDM::File).to receive(:find).with(file.id).and_return(file)

    expect(described_class.find_or_retrieve(file.id, id)).to eq working_path
    expect(File.read(working_path)).to eq 'first-second-third'
  end
end
