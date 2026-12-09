module Settings
  # Every tag the user owns, with how many things wear it, and a Remove that takes the taggings
  # with the tag (Tag has_many :taggings, dependent: :destroy) and nothing else — the
  # project, model or item keeps everything but the chip.
  class TagsController < ApplicationController
    def index
      @tags = current_user.tags.order(:name).to_a
      @counts = current_user.taggings.group(:tag_id).count # ONE query
    end

    # Scoped through current_user, never Tag.find: a foreign id must 404.
    def destroy
      tag = current_user.tags.find(params[:id])
      tag.destroy!
      redirect_to settings_tags_path, notice: "Removed the tag #{tag.name}."
    end
  end
end
