module Projects
  # The second of the drawer's two read-only conversions (Projects::LayoutTextsController's header
  # covers both): YAML in, a draft plus notes and errors out.
  #
  # `parse` answers 200 with errors on purpose: the browser shows them beside the text, and a 4xx
  # would read as the endpoint failing rather than the text.
  class LayoutDraftsController < ApplicationController
    include LayoutScoped

    # The base is the browser's draft, not the saved row, so a panel hidden a moment ago survives an
    # Apply whose text does not name it. The draft is validated through #from_draft first, so a
    # hand-made or missing one falls back to the row.
    def create
      doc = document
      base = doc.from_draft(parsed_draft)
      result = doc.parse(params[:yaml].to_s, base: base.ok? ? base.draft : nil)
      render json: { draft: result.draft, notes: result.notes, errors: result.errors }
    end
  end
end
