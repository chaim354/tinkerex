module Settings
  # The extension map the intake sweep files by: the doors behind the Shelves page's extension chips
  # (Settings::ShelvesController#index), every one landing back there. Removing a rule never breaks
  # anything: an extension with no rule files into "other" (Project::Folders.folder_for).
  #
  # #update has no control on the page, on purpose: moving an extension is Remove, then Add. The
  # action stays because it is a real verb a later control can use.
  #
  # A refusal re-renders the Shelves page with 422 (Settings::ShelvesPage): an add's error in the
  # card it was typed into, #update's at the head of the page.
  class FilingRulesController < ApplicationController
    include Settings::ShelvesPage

    def create
      rule = current_user.filing_rules.new(filing_rule_params)
      if rule.save
        redirect_to settings_shelves_path, notice: "Added .#{rule.ext} to the #{rule.folder}/ shelf."
      else
        @new_rule = rule
        render_shelves_refusal
      end
    end

    # Folder only: the extension is the row's key (unique on `(user_id, ext)`), so changing it would
    # collide or lose the row's identity. Renaming is Remove, then Add.
    #
    # Scoped through current_user, never FilingRule.find: a foreign id must 404.
    def update
      rule = current_user.filing_rules.find(params[:id])
      if rule.update(params.require(:filing_rule).permit(:folder))
        redirect_to settings_shelves_path, notice: "Moved .#{rule.ext} to the #{rule.folder}/ shelf."
      else
        @failed_rule = rule
        render_shelves_refusal
      end
    end

    # Scoped through current_user, never FilingRule.find: a foreign id must 404.
    def destroy
      rule = current_user.filing_rules.find(params[:id])
      rule.destroy!
      redirect_to settings_shelves_path, notice: "Removed .#{rule.ext} from the #{rule.folder}/ shelf."
    end

    private

    def filing_rule_params
      params.require(:filing_rule).permit(:ext, :folder)
    end
  end
end
