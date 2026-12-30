module Admin
  # Which of the two says what the owner has: the export a person uploads, or
  # the readings of StoreMate's API (#21; StoremateUpload.in_force). It is
  # the setting STOREMATE_SOURCE, saved as on the page "Settings". No action
  # writes stock, records a purchase or asks anybody.
  class StoremateSourcesController < BaseController
    SAID = {
      "api" => "Your units come from the app's own readings of StoreMate from now on. The export you uploaded stays, but is not used. No stock was written.",
      "upload" => "Your units come from the export you upload from now on. The app's own readings stay, but are not used. No stock was written."
    }.freeze

    def update
      source = text_param(:source)
      return back(alert: "StoreMate has not been read yet, so there is nothing to take your units from.") if source == "api" && StoremateUpload.reading.nil?

      result = FeedSettings::Save.new(by: current_admin, hosts: [ request.get_header("HTTP_HOST"), request.host ]).save("STOREMATE_SOURCE", source)
      result.ok? ? back(notice: SAID.fetch(FeedSettings.storemate_source)) : back(alert: result.message)
    end

    private

    def back(**message) = redirect_to(admin_storemate_uploads_path, **message)
  end
end
