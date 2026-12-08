namespace :packages do
  desc "Update the gems, CDN files, npm packages and actions to the newest releases out of the cooldown, adding a summary to SUMMARY (or printing it). SECTIONS='gems frontend npm actions' picks which"
  task update: :environment do
    PackageUpdates.update(ENV.fetch('SECTIONS', PackageUpdates::SECTIONS.join(' ')).split, summary: ENV.fetch('SUMMARY', nil))
  end
end
