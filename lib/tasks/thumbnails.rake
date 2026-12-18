# frozen_string_literal: true

# Run these on a pod that mounts the derivatives and upload volumes. A web pod keeps the
# rake process out of the worker's memory limit, which the derivative jobs repair queues
# also need. See Scholar::ThumbnailRepair for what is checked.
namespace :scholar do
  namespace :thumbnails do
    desc 'Report why FileSets and works have no thumbnail and what repair would do. IDS=id1,id2 checks only those'
    task diagnose: :environment do
      Scholar::ThumbnailRepair.run(ids: ENV['IDS'], dry_run: true)
    end

    desc 'Queue the jobs that give FileSets and works their thumbnails back. IDS=id1,id2 repairs only those'
    task repair: :environment do
      Scholar::ThumbnailRepair.run(ids: ENV['IDS'], dry_run: false)
    end
  end
end
