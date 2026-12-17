module Projects
  # The project page's own panel layout: the editor's Save, and reset.
  #
  # It writes only keys from the project's own vocabulary, structurally: a document goes through
  # Project::LayoutDocument, which merges into the current layout and so can only name keys it
  # already holds. That keeps projects/show.html.erb's `render "projects/#{key}"` from ever being
  # handed an arbitrary partial name. Project::PanelLayout.layout_for filters again on the way out, for
  # rows this door did not write.
  #
  # PATCH takes `layout=<draft JSON>`, the editor's Save. Save also writes the cover, in one update
  # with the arrangement. Reset touches only the arrangement, never the cover.
  class PanelsController < ApplicationController
    include LayoutScoped

    def update
      return replace if params[:layout].present?

      head :bad_request
    end

    # Reset removes the override rather than writing the defaults, so the row holds only what the
    # maker chose.
    def destroy
      @project.update!(panels: nil)
      redirect_to project_path(@project), notice: "Reset the page layout to the defaults."
    end

    private

    # The editor's Save. The draft is validated against the layout as it is now, so a folder renamed
    # on disk mid-edit drops out with a note, while anything our browser would never send refuses the
    # whole write. Nothing is written on a refusal.
    def replace
      doc = document
      posted = parsed_layout
      result = doc.from_draft(posted)
      return refuse(result.errors) unless result.ok?

      held = held_by_browser(result.draft, posted)
      keys = mint_tab_keys(held)
      attrs = { panels: doc.column(held).transform_values { |value| rekey(value, keys) } }
      if (page = doc.page_from(held))
        attrs[:cover_node_id] = page["cover_node_id"]
      end
      begin
        @project.update!(attrs)
      rescue ActiveRecord::RecordInvalid => e
        return refuse([ e.record.errors.full_messages.join(", ") ])
      end
      saved([ "Saved the page layout.", *result.notes ].join(" "))
    end

    # The editor asks for JSON so a refusal is shown on the page that still holds the draft, never a
    # redirect that reloads the saved layout over unsaved changes. On success it sets the flash for
    # the page the editor then visits. HTML is listed first so an ambiguous Accept gets the redirect.
    def saved(notice)
      respond_to do |format|
        format.html { redirect_to project_path(@project), notice: }
        format.json do
          flash[:notice] = notice
          render json: { location: project_path(@project) }
        end
      end
    end

    # The message always ends with a full stop, because the editor appends a sentence after it and
    # `full_messages` carry none.
    def refuse(errors)
      message = "The layout was not saved: #{errors.join(' ')}"
      message = "#{message}." unless message.end_with?(".")
      respond_to do |format|
        format.html { redirect_to edit_layout_project_path(@project), alert: message }
        format.json { render json: { error: message, errors: }, status: :unprocessable_entity }
      end
    end

    # LayoutDocument#merge keeps entries a document does not name, so a pasted layout never deletes
    # a tab by omission. The editor, though, posts every slot it holds, so a kinded entry (a tab)
    # missing from the posted draft was deleted on purpose and is dropped here. Entries with no kind
    # (panels, folders) are untouched. One filtered draft feeds the column and the page.
    def held_by_browser(draft, posted)
      held = Array(posted["panels"]).filter_map { |e| e["key"].to_s if e.is_a?(Hash) && e["kind"].present? }.to_set
      draft.merge("panels" => draft["panels"].reject { |e| e["kind"] && !held.include?(e["key"]) })
    end

    # A new tab has no row, so its key is minted here: `tab:new-N` becomes `tab:<12 hex>` through
    # #rekey. The key's presence in the order is the tab.
    def mint_tab_keys(draft)
      draft["panels"].filter_map do |e|
        [ e["key"], Project::PanelLayout.tab_key(Project::PanelLayout.new_tab_key) ] if e["kind"] == "tab" && e["key"].to_s.match?(Project::PanelLayout::NEW_TAB_KEY)
      end.to_h
    end

    # Rewrites `new-` keys in arrays (`order`, `hidden`) and in hash keys (`widths`, the text maps).
    # The hashes matter: a new tab's name is a `titles` entry under its `new-` key.
    def rekey(value, keys)
      case value
      when Array then value.map { |k| keys.fetch(k, k) }
      when Hash then value.to_h { |k, v| [ keys.fetch(k, k), v ] }
      else value
      end
    end

    def parsed_layout
      JSON.parse(params[:layout].to_s)
    rescue JSON::ParserError
      nil
    end
  end
end
