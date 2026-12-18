# frozen_string_literal: true

# Reads every work from Fedora, so a full run takes a while. See Scholar::OversizedValueReport
# for why these works can't be indexed.
namespace :scholar do
  namespace :solr do
    desc 'Report works with a metadata value too big for Solr to index. IDS=id1,id2 checks only those'
    task oversized_values: :environment do
      Scholar::OversizedValueReport.run(ids: ENV['IDS'])
    end
  end
end
