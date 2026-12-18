# frozen_string_literal: true

## CUBL Change:
# Stream the file to Solr's extract handler from disk instead of reading it all into
# memory (File.open(source_path).read), which got workers OOM-killed on large PDFs and
# office documents. Content-Length is already set from the file size, so Net::HTTP sends
# the body straight from the open file. fetch is overridden too because the original
# rewinds file_content afterwards, which would read the whole file anyway.
Hydra::Derivatives::Processors::FullText.class_eval do
  private

  def fetch
    resp = http_request
    unless resp.code == '200'
      raise "Solr Extract service was unsuccessful. '#{uri}' returned code #{resp.code} for #{source_path}\n#{resp.body}"
    end

    resp.body.force_encoding(resp.type_params['charset']) if resp.type_params['charset']
    resp.body
  end

  def http_request
    File.open(source_path, 'rb') do |file|
      Net::HTTP.start(uri.host, uri.port, use_ssl: check_for_ssl) do |http|
        req = Net::HTTP::Post.new(uri.request_uri, request_headers)
        req.basic_auth uri.user, uri.password unless uri.password.nil?
        req.body_stream = file
        http.request req
      end
    end
  end
end
