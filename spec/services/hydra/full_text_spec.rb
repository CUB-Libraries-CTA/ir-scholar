# frozen_string_literal: true

require 'rails_helper'
require 'webrick'

# Covers the CUBL patch in config/initializers/hacks/full_text.rb
RSpec.describe Hydra::Derivatives::Processors::FullText do
  subject(:processor) do
    described_class.new(source_path, { url: 'http://fedora/abcdefghi', container: 'extracted_text' },
                        output_file_service: output_file_service)
  end

  let(:dir) { Dir.mktmpdir }
  let(:source_path) { File.join(dir, 'paper.pdf').tap { |f| File.write(f, 'pdf bytes ' * 1000) } }
  let(:output_file_service) { class_double(Hyrax::PersistDirectlyContainedOutputFileService, call: nil) }
  let(:received) { {} }
  let(:solr_status) { 200 }

  # A stand-in for Solr's extract handler that records what it was sent
  around do |example|
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL),
                                     AccessLog: [])
    server.mount_proc('/solr/update/extract') do |request, response|
      received[:body] = request.body
      received[:content_length] = request['Content-Length']
      response.status = solr_status
      response['Content-Type'] = 'application/json; charset=UTF-8'
      response.body = { '' => "extracted text\n" }.to_json
    end
    thread = Thread.new { server.start }
    @solr_url = URI("http://127.0.0.1:#{server.config[:Port]}/solr/")
    example.run
  ensure
    server.shutdown
    thread.join
    FileUtils.remove_entry(dir)
  end

  before { allow(processor).to receive(:connection_url).and_return(@solr_url) }

  it 'streams the file to Solr instead of reading it into memory' do
    expect_any_instance_of(File).not_to receive(:read)
    expect(output_file_service).to receive(:call).with('extracted text', hash_including(container: 'extracted_text'))

    processor.process

    expect(received[:body]).to eq File.binread(source_path)
    expect(received[:content_length]).to eq File.size(source_path).to_s
  end

  context 'when Solr fails' do
    let(:solr_status) { 500 }

    it 'raises as before' do
      expect { processor.process }.to raise_error(/Solr Extract service was unsuccessful/)
    end
  end
end
