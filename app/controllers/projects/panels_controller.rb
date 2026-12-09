module Projects
  # The project page's own panel layout: the inline view toggle, the editor's Save, and reset.
  #
  # It writes only keys from the project's own vocabulary, structurally: a view pair is checked
  # against this project's keys and what that panel offers, and a document goes through
  # Project::LayoutDocument, which merges into the current layout and so can only name keys it
  # already holds. That keeps projects/show.html.erb's `render "projects/#{key}"` from ever being
  # handed an arbitrary partial name. Project::Kind.layout_for filters again on the way out, for
  # rows this door did not write.
  #
  # One PATCH, two shapes: `view[<key>]=<view>` is a panel's toggle and saves at once;
  # `layout=<draft JSON>` is the editor's Save. Save also writes content (`project_blocks` rows, the
  # description, the cover) in one transaction, so one bad block leaves every row as it was. Reset
  # touches only the arrangement, never the maker's writing.
  class PanelsController < ApplicationController
    include LayoutScoped

    def update
      return update_view if params[:view].present?
      return replace if params[:layout].present?

      head :bad_request
    end

    # Reset removes the override rather than writing the current preset: a written preset would
    # freeze today's defaults onto the row and stop the project following its kind.
    def destroy
      @project.update!(panels: nil)
      redirect_to project_path(@project), notice: "Reset the page layout to the #{kind_label} defaults."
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
      begin
        @project.transaction do
          keys = write_blocks(doc.blocks_from(held)).merge(mint_tab_keys(held))
          attrs = { panels: doc.column(held).transform_values { |value| rekey(value, keys) } }
          if (page = doc.page_from(held))
            attrs[:description] = page["description"]
            attrs[:cover_node_id] = page["cover_node_id"]
          end
          @project.update!(attrs)
        end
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
    # a block by omission. The editor, though, posts every slot it holds, so a kinded entry (a block
    # or a tab) missing from the posted draft was deleted on purpose and is dropped here. Entries with
    # no kind (panels, folders) are untouched. One filtered draft feeds the rows, the column and the
    # page, so the order cannot name a block the rows no longer hold.
    def held_by_browser(draft, posted)
      held = Array(posted["panels"]).filter_map { |e| e["key"].to_s if e.is_a?(Hash) && e["kind"].present? }.to_set
      draft.merge("panels" => draft["panels"].reject { |e| e["kind"] && !held.include?(e["key"]) })
    end

    # Creates rows for new keys, updates existing ones, destroys the rest, inside the caller's
    # transaction. Returns { "block:new-1" => "block:<minted key>" } so the column's placeholder keys
    # can be rewritten to real rows. `blocks` must be the pre-write read (LayoutScoped memoises it and
    # `document` has already forced it).
    def write_blocks(drafted)
      existing = blocks.index_by(&:layout_key)
      keys = {}
      drafted.each do |b|
        attrs = b.except("key")
        if existing.key?(b["key"])
          existing.delete(b["key"]).update!(attrs)
        else
          keys[b["key"]] = @project.blocks.create!(attrs.merge("user" => current_user)).layout_key
        end
      end
      existing.each_value(&:destroy!)
      # Backs up the document's own cap check, raising like every other refusal so one rescue covers all.
      if @project.blocks.count > ProjectBlock::CAP
        over = @project.blocks.new(kind: "text")
        over.errors.add(:base, "That would leave more than #{ProjectBlock::CAP} blocks on the page.")
        raise ActiveRecord::RecordInvalid.new(over)
      end
      keys
    end

    # A new tab has no row, so its key is minted here: `tab:new-N` becomes `tab:<12 hex>` through the
    # same rekey as a block. The key's presence in the order is the tab.
    def mint_tab_keys(draft)
      draft["panels"].filter_map do |e|
        [ e["key"], Project::Kind.tab_key(Project::Kind.new_tab_key) ] if e["kind"] == "tab" && e["key"].to_s.match?(Project::Kind::NEW_TAB_KEY)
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

    # One panel's view. An invalid pair writes nothing rather than raising. It merges into the stored
    # views, because one click is about one panel.
    def update_view
      key, view = view_pair
      # No anchor on a refusal: echoing an unvalidated key into the URL is what this refuses.
      return redirect_to(project_path(@project)) unless key

      # The open folders ride along so a view switch keeps every panel where it was. Strings only;
      # ProjectsController#panel_paths re-validates each, so a hand-made entry opens nothing.
      at = params[:at].is_a?(ActionController::Parameters) ? params[:at].to_unsafe_h.select { |_k, v| v.is_a?(String) } : {}
      # Before the write, because #in_place asks which view the panel had.
      back = project_path(@project, **in_place(key, view), at: at.presence, anchor: key)
      # A stored `unstacked` is retired (Project#stacking? replaced it) and is dropped on any write.
      @project.update!(panels: stored.except("unstacked").merge("views" => stored_views.merge(key => view)))
      redirect_to back
    end

    # Where a press made on the page goes back to. The page's buttons send `in_place`, and the
    # redirect names the panel so ProjectsController#show answers Turbo with a stream replacing that
    # one section; without JavaScript it is an ordinary redirect to the anchor.
    #
    # This door still renders nothing: a panel needs everything #show loads, and a second copy of
    # those loads here is how a panel would come back different from the page's own.
    #
    # `files` says a second panel changed: the Files panel's "Recently changed" row leaves out a
    # browsed folder's files, so entering or leaving the browser view changes it too. The old view is
    # the layout's answer, never the stored one.
    #
    # The editor's buttons send no `in_place`: a stream replacing a panel under a draft would leave
    # the two disagreeing.
    def in_place(key, view)
      return {} unless params[:in_place] == "1"

      browsed = (current_layout.view_for(key) == "browser") != (view == "browser")
      browsed ? { panel: key, files: "1" } : { panel: key }
    end

    def view_pair
      raw = params[:view]
      return [ nil, nil ] unless raw.is_a?(ActionController::Parameters)

      pairs = raw.to_unsafe_h
      # Exactly one pair; with two, one would be silently dropped. The value is checked against what
      # this panel offers (Project::Kind.offered_views), not the global vocabulary.
      return [ nil, nil ] unless pairs.size == 1

      key, view = pairs.first
      # `current_layout.order` is the vocabulary, so the door and the document read one list.
      return [ nil, nil ] unless current_layout.order.include?(key.to_s) && Project::Kind.offered_views(key).include?(view.to_s)

      [ key.to_s, view.to_s ]
    end

    def stored = @project.panels.is_a?(Hash) ? @project.panels : {}

    def stored_views = stored["views"].is_a?(Hash) ? stored["views"] : {}
  end
end
