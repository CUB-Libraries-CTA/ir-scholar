# frozen_string_literal: true

# Find the works to clean with scholar:solr:oversized_values. See Scholar::AbstractCleanup
# for what is changed.
namespace :scholar do
  namespace :abstracts do
    desc 'Show what cleaning the HTML of these works\' abstracts would change. IDS=id1,id2'
    task preview_cleanup: :environment do
      Scholar::AbstractCleanup.run(ids: ENV['IDS'], dry_run: true)
    end

    desc 'Clean the HTML of these works\' abstracts and reindex them, keeping the originals in tmp/. IDS=id1,id2'
    task clean: :environment do
      Scholar::AbstractCleanup.run(ids: ENV['IDS'], dry_run: false)
    end
  end
end
