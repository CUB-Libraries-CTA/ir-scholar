# frozen_string_literal: true

# Solr picks the works to check unless IDS is given; FULL=true checks every work in Fedora
# instead, which takes hours. See Scholar::DuplicateMemberProxies for how the duplicates
# were made. Output is unbuffered so progress shows up when it is sent to a log file.
namespace :scholar do
  namespace :fedora do
    desc 'Report works with more than one proxy for the same member. IDS=id1,id2 checks only those, FULL=true all'
    task duplicate_member_proxies: :environment do
      $stdout.sync = true
      Scholar::DuplicateMemberProxies.run(ids: ENV['IDS'], full: ENV['FULL'] == 'true', dry_run: true)
    end

    desc 'Delete all but the oldest proxy for each member of a work. IDS=id1,id2 cleans only those, FULL=true all'
    task delete_duplicate_member_proxies: :environment do
      $stdout.sync = true
      Scholar::DuplicateMemberProxies.run(ids: ENV['IDS'], full: ENV['FULL'] == 'true', dry_run: false)
    end
  end
end
