# frozen_string_literal: true

# Overrides Hyrax 3.6: its version runs Wings::ActiveFedoraConverter.convert, which rewrites
# the work's collection proxies in Fedora on every GET and adds another member proxy for
# each of its FileSets (see Scholar::DuplicateMemberProxies).
@curation_concern = ActiveFedora::Base.find(@curation_concern.id.to_s) if @curation_concern.is_a? Hyrax::Resource

json.extract! @curation_concern, *[:id] + @curation_concern.class.fields.reject { |f| [:has_model].include? f }
json.version @curation_concern.try(:etag)
