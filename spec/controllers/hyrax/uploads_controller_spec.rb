# frozen_string_literal: true

require 'rails_helper'

# Covers the chunked upload support added in config/initializers/hacks/uploads_controller.rb
RSpec.describe Hyrax::UploadsController, type: :controller do
  routes { Hyrax::Engine.routes }
  render_views

  let(:user) { User.new(email: 'uploader@example.com', guest: false) { |u| u.save!(validate: false) } }
  let(:other_user) { User.new(email: 'other@example.com', guest: false) { |u| u.save!(validate: false) } }
  let(:upload_dir) { Dir.mktmpdir }
  let(:content) { Random.new(42).bytes(25) }

  before do
    # ApplicationController#default_url_options builds its host from ROOT_URL
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('ROOT_URL').and_return('http://test.host')
    allow(Hyrax.config).to receive(:upload_path).and_return(-> { Pathname.new(upload_dir) + 'uploads' })
    allow(Hyrax.config).to receive(:cache_path).and_return(-> { Pathname.new(upload_dir) + 'cache' })
    sign_in_as(user)
  end

  after { FileUtils.remove_entry(upload_dir) }

  # devise_for is only routed in development and production, so Devise's sign_in helper and
  # current_user don't exist in this environment; give the controller its own current_user
  def sign_in_as(account)
    controller.define_singleton_method(:current_user) { account }
  end

  # Builds an uploaded file holding bytes [first, last] of content, as jQuery File Upload sends it
  def chunk(first, last)
    tempfile = Tempfile.new('chunk')
    tempfile.binmode
    tempfile.write(content[first..last])
    tempfile.rewind
    Rack::Test::UploadedFile.new(tempfile.path, 'application/octet-stream', true, original_filename: 'big.bin')
  end

  def post_chunk(first, last, total: content.bytesize, upload_id: nil)
    request.headers['Content-Range'] = "bytes #{first}-#{last}/#{total}"
    params = { files: [chunk(first, last)], format: :json }
    params[:upload_id] = upload_id if upload_id
    post :create, params: params
  end

  def json
    JSON.parse(response.body)['files'].first
  end

  describe 'POST #create without Content-Range' do
    it 'stores the whole file like stock Hyrax' do
      post :create, params: { files: [chunk(0, 24)], format: :json }

      expect(response).to have_http_status(:ok)
      upload = Hyrax::UploadedFile.find(json['id'])
      expect(upload.user).to eq user
      expect(File.binread(upload.file.path)).to eq content
    end
  end

  describe 'POST #create with Content-Range' do
    it 'creates the upload from the first chunk' do
      expect { post_chunk(0, 9) }.to change(Hyrax::UploadedFile, :count).by(1)

      expect(response).to have_http_status(:ok)
      expect(json['name']).to eq 'big.bin'
      expect(json['size']).to eq 10
      expect(response.headers['Range']).to eq 'bytes=0-9'
    end

    it 'appends later chunks and assembles the full file' do
      post_chunk(0, 9)
      id = json['id']

      expect { post_chunk(10, 19, upload_id: id) }.not_to change(Hyrax::UploadedFile, :count)
      expect(response.headers['Range']).to eq 'bytes=0-19'
      post_chunk(20, 24, upload_id: id)

      expect(response).to have_http_status(:ok)
      expect(json['id']).to eq id
      expect(json['size']).to eq 25
      expect(File.binread(Hyrax::UploadedFile.find(id).file.path)).to eq content
    end

    it 'rejects a chunk whose offset does not match the bytes already stored' do
      post_chunk(0, 9)
      id = json['id']

      post_chunk(20, 24, upload_id: id)

      expect(response).to have_http_status(:range_not_satisfiable)
      expect(response.headers['Range']).to eq 'bytes=0-9'
      expect(File.size(Hyrax::UploadedFile.find(id).file.path)).to eq 10
    end

    it 'acknowledges a repeated chunk without appending it again' do
      post_chunk(0, 9)
      id = json['id']
      post_chunk(10, 19, upload_id: id)

      # e.g. the client retries because the first response was lost
      post_chunk(10, 19, upload_id: id)

      expect(response).to have_http_status(:ok)
      expect(response.headers['Range']).to eq 'bytes=0-19'
      expect(json['size']).to eq 20
      expect(File.binread(Hyrax::UploadedFile.find(id).file.path)).to eq content[0..19]
    end

    it 'rejects a chunk that overlaps the end of the stored bytes' do
      post_chunk(0, 9)
      id = json['id']

      post_chunk(5, 14, upload_id: id)

      expect(response).to have_http_status(:range_not_satisfiable)
      expect(response.headers['Range']).to eq 'bytes=0-9'
      expect(File.size(Hyrax::UploadedFile.find(id).file.path)).to eq 10
    end

    it "does not let a user append to someone else's upload" do
      post_chunk(0, 9)
      id = json['id']
      sign_in_as(other_user)

      post_chunk(10, 19, upload_id: id)

      expect(response).to have_http_status(:not_found)
      expect(File.size(Hyrax::UploadedFile.find(id).file.path)).to eq 10
    end

    it 'rejects a file larger than the configured maxFileSize' do
      too_big = Hyrax.config.uploader[:maxFileSize] + 1

      expect { post_chunk(0, 9, total: too_big) }.not_to change(Hyrax::UploadedFile, :count)
      expect(response).to have_http_status(:payload_too_large)
    end

    it 'rejects a chunk whose size does not match its Content-Range' do
      request.headers['Content-Range'] = 'bytes 0-19/25'

      expect { post :create, params: { files: [chunk(0, 9)], format: :json } }
        .not_to change(Hyrax::UploadedFile, :count)
      expect(response).to have_http_status(:bad_request)
    end

    it 'rejects an upload_id without a Content-Range' do
      post_chunk(0, 9)
      id = json['id']
      request.headers['Content-Range'] = nil

      post :create, params: { files: [chunk(10, 19)], upload_id: id, format: :json }

      expect(response).to have_http_status(:bad_request)
      expect(File.size(Hyrax::UploadedFile.find(id).file.path)).to eq 10
    end

    it 'rejects a chunk without an upload_id that does not start at byte 0' do
      expect { post_chunk(10, 19) }.not_to change(Hyrax::UploadedFile, :count)
      expect(response).to have_http_status(:bad_request)
    end

    it 'rejects a chunk that ends past its total, so appends stay within maxFileSize' do
      post_chunk(0, 9)
      id = json['id']

      post_chunk(10, 19, total: 15, upload_id: id)

      expect(response).to have_http_status(:bad_request)
      expect(File.size(Hyrax::UploadedFile.find(id).file.path)).to eq 10
    end

    it 'returns not found, without recreating the file, when the stored file is missing' do
      # e.g. the chunk reached a pod that doesn't share the upload volume
      post_chunk(0, 9)
      id = json['id']
      path = Hyrax::UploadedFile.find(id).file.path
      File.delete(path)

      post_chunk(10, 19, upload_id: id)

      expect(response).to have_http_status(:not_found)
      expect(File.exist?(path)).to be false
    end
  end
end
