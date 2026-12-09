module Public
  # GET /explore(?tag=): everyone's public projects, newest first, filterable by tag.
  #
  # `publicly_listed` on both the list and the chips: a chip counting an unlisted or private
  # project's tag would leak that the project exists.
  #
  # No covers here, on purpose: Previews::ThumbnailMap is per owner, so covers on a cross-user list
  # cost queries per distinct maker, linear in N. So `file_attachments` is not eager-loaded either.
  # Adding covers is a design decision (a per-maker map), not a line to add here.
  class ExploreController < BaseController
    PAGE = 60

    def index
      @tag = params[:tag].to_s.strip.downcase.presence
      scope = Project.publicly_listed.includes(:user, :tags)
      # tagged_with joins tags by name, not user-scoped, which is right for a cross-user list.
      scope = scope.tagged_with(@tag) if @tag
      # One past the page, in the same query, so the head can tell "these are all" from "these are
      # the newest". `id` breaks `updated_at` ties so the order is total.
      @projects = scope.order(updated_at: :desc, id: :desc).limit(PAGE + 1).to_a
      @more = @projects.size > PAGE
      @projects = @projects.first(PAGE)
      # Tag chips over listed projects only, most used first, capped: one grouped query,
      # {name => count}.
      @chips = Tag.joins(:taggings)
                         .where(taggings: { taggable_type: "Project",
                                                  taggable_id: Project.publicly_listed.select(:id) })
                         .group(:name).order(Arel.sql("COUNT(*) DESC"), :name).limit(30).count
    end
  end
end
