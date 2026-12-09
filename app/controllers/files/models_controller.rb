module Files
  # The Library's 3D models view: every catalogued model as a cover tile. A tile links to
  # model_path, which decides at click time whether to land on the model's folder, so the grid needs
  # no liveness query per tile.
  #
  # Its own path, not `?view=models` on FilesController: `view` is the Library's list/grid toggle
  # (the `files_view` cookie), and this page's `q`/`sort` mean different things from the Library's.
  class ModelsController < ApplicationController
    SORTS = { "recent" => { updated_at: :desc }, "title" => { title: :asc },
              "status" => { print_status: :asc, title: :asc } }.freeze

    # Each filter is a String or absent. A crafted `?q[a]=b` arrives as a hash, and echoed into the
    # status chips' URLs it raises a 500. ModelsController#index's redirect applies the same rule.
    FILTERS = %w[q status tag sort].freeze

    def index
      @filters = FILTERS.to_h { |key| [ key.to_sym, (params[key] if params[key].is_a?(String)) ] }.compact
      models = current_user.models.catalogued.includes(:file_attachments)
      models = models.by_status(@filters[:status])
      # The app's search idiom: LOWER on both sides, `ESCAPE '\'` (SQLite has no default escape
      # character, so sanitize_sql_like does nothing without it), capped like every search box.
      # /search's preview must match what its "See all" lands on here.
      q = @filters[:q].to_s.strip.first(80)
      if q.present?
        models = models.where("LOWER(title) LIKE ? ESCAPE '\\'", "%#{ActiveRecord::Base.sanitize_sql_like(q.downcase)}%")
      end
      if @filters[:tag].present?
        models = models.tagged_with(@filters[:tag])
      end
      @models = models.order(SORTS.fetch(@filters[:sort], SORTS["recent"])).to_a
      # An auto model with no attachments is an emptied folder: hidden, not dismissed or destroyed,
      # so it keeps its title and tags and returns when a file does. FileAttachment::Reaper clears the
      # rows on its own schedule; this is a display rule, not a second reaper. Filtered in Ruby off
      # the loaded include so it agrees with what the cards render and costs no query.
      @models.reject!(&:hollow?)
      # Where each model sits, read once: the group a card is under and the folder it names are the
      # same answer. An empty page reads no folder at all.
      if @models.any?
        tree = current_user.library_tree
        places = Model.placements(current_user, @models, tree:)
      end
      # Grouped after every filter and the sort, so an empty group never renders and the sort holds
      # inside each group. The sort orders the projects too: recent leads with the project whose
      # model changed last; title and status keep projects A to Z, as neither is a project property.
      order = SORTS.key?(@filters[:sort]) && @filters[:sort] != "recent" ? :name : :listed
      @groups = Model.group_by_project(current_user, @models, tree:, places:, order:)
      @covers = Previews::ThumbnailMap.for(current_user, @models.map(&:cover_node_id))
      # Read here, not in the view, so the page's queries are the controller's to count.
      @card_facts = Model.card_facts(current_user, @models, tree:, places:)
      @all_tags = current_user.tags.order(:name).pluck(:name)
      @status = @filters[:status]
    end
  end
end
