# Recent, the app's front door at `/`: the files you changed lately, your projects that are not
# archived, and what needs attention. Every list is bounded and ordered by an existing column; there
# is no activity table, and page_query_budget_test.rb asserts the query count is constant in N.
class HomeController < ApplicationController
  # "Edit in <Addon>" for the recent-file tiles, as on the Files and project pages.
  include AddonOrigins

  RECENT_PROJECTS = 6
  RECENT_FILES = 16
  ATTENTION_PRINTS = 5
  # A failed print shows for a week, and only while it is still the model's latest answer: logging a
  # later print or changing the model's status clears it. The work itself is the dismissal, so there
  # is no flag to store.
  ATTENTION_WINDOW = 7.days
  ATTENTION_STOCK = 5
  # "The model's latest run", in PrintRun#sync_model_status's ordering (printed_on, then id), as a
  # correlated NOT EXISTS so the list stays one query.
  LATEST_RUN = <<~SQL.squish.freeze
    NOT EXISTS (SELECT 1 FROM print_runs later
                WHERE later.model_id = print_runs.model_id
                  AND (later.printed_on > print_runs.printed_on
                       OR (later.printed_on = print_runs.printed_on AND later.id > print_runs.id)))
  SQL

  def index
    # A new account sees the onboarding wizard first, from here only, since sign-in lands here.
    # Never the demo account, whose visitor came to look around.
    return redirect_to(welcome_path) if current_user.onboarding_pending? && !Tinkerex::Demo.demo?(current_user)

    # `includes(:file_attachments)` is load-bearing: cover_node_id falls back to the attachments, a
    # query per project without it. Every project that is not archived: the web knows no other
    # state (2026-12-11), so a project the desktop client marked `done` is listed too.
    @recent_projects = current_user.projects.where.not(status: "archived")
                                   .includes(:file_attachments)
                                   .order(updated_at: :desc).limit(RECENT_PROJECTS).to_a
    @recent_files = current_user.nodes.present.where(kind: "file").visible_entries(false)
                                .order(updated_at: :desc).limit(RECENT_FILES).to_a
    @failed_prints = current_user.print_runs.includes(:model)
                                 .where(outcome: "failed")
                                 .where("printed_on >= ?", ATTENTION_WINDOW.ago.to_date)
                                 .joins(:model).where(models: { print_status: "failed" })
                                 .where(LATEST_RUN)
                                 .order(printed_on: :desc, id: :desc).limit(ATTENTION_PRINTS).to_a
    # Low stock: at or below a minimum the maker set (a minimum of 0 is none).
    @low_stock = current_user.inventory_items.low_stock.order(:name).limit(ATTENTION_STOCK).to_a
    @covers = Previews::ThumbnailMap.for(
      current_user, @recent_projects.filter_map(&:cover_node_id) + @recent_files.map(&:node_id)
    )
    @addon_origins = addon_origins_for(@recent_files.map(&:node_id))
    # No folder here, so Upload asks with the chooser, but it is this page's one action.
    upload_primary!
  end
end
