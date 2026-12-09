module Public
  # GET /u/:handle/:slug/bom(.csv): the published bill of materials as a spreadsheet, the same bytes
  # the bundle adds as `bom.csv`.
  #
  # Stock, supplier and notes are left out, and Bom::Csv enforces that: a CSV carrying them would
  # publish the owner's inventory levels to anyone with the URL.
  class BomsController < BaseController
    def show
      pub = public_project!
      # A hidden BOM panel has no CSV at all: 404, not an empty document that would claim "no parts".
      # Raised rather than `head :not_found`, so it is the same 404 a missing project gets.
      raise ActiveRecord::RecordNotFound unless pub.panel_visible?("bom")

      send_data pub.bom_csv,
                type: "text/csv", disposition: "attachment",
                filename: "#{pub.project.slug}-bom.csv"
    end
  end
end
