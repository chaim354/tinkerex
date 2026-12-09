module Projects
  # The second of the drawer's two read-only conversions (Projects::LayoutTextsController's header
  # covers both): YAML in, a draft plus notes and errors out.
  #
  # `parse` ANSWERS 200 WITH ERRORS, deliberately: the browser shows them beside the text, and a
  # 4xx would read as the endpoint failing rather than the text.
  class LayoutDraftsController < ApplicationController
    include LayoutScoped

    # THE BASE IS THE BROWSER'S DRAFT, NOT THE SAVED ROW (found by the browser suite): a hide made
    # with the eye a moment ago must survive an Apply whose text does not name that panel. The draft
    # is validated through #from_draft first, so a hand-made or missing one falls back to the row.
    def create
      doc = document
      base = doc.from_draft(parsed_draft)
      result = doc.parse(params[:yaml].to_s, base: base.ok? ? base.draft : nil)
      render json: { draft: result.draft, notes: result.notes, errors: result.errors }
    end
  end
end
