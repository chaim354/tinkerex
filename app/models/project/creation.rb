# Start a project from a form: save it, make its `Projects/<slug>` folder, and say what happened
# in the maker's terms. Shared by both web create doors so they cannot drift (§14d). The MCP
# server's create_project keeps its own copy on purpose: its sentences are written for an
# assistant.
#
# The caller builds the project, so a door can refuse it before anything is saved and re-render
# the same object with its errors.
#
# A folder failure is not a create failure: the project stays saved, and `alert` says which
# problem it hit (FetchError: try again; anything else never succeeds on retry) as a sentence,
# never a class name. The class goes to the log. "The next time you open the project" is literal:
# ProjectsController#show re-ensures the folder on every render.
class Project::Creation
  UNREACHABLE = "The library could not be reached, so the project folder was not created yet. It is made " \
                "the next time you open the project while the library is available.".freeze
  REFUSED = "The project folder could not be made in the library; a file or folder there may already " \
            "have its name. It is tried again each time you open the project.".freeze

  Result = Data.define(:project, :failure) do
    def created? = project.persisted?

    # The folder is named from the slug, not looked up, which is exact here: a new project always
    # takes ensure_library_folder!'s minting branch, which builds [ROOT, slug].
    #
    # The failure is an alert beside the notice, never folded into it: a problem in a
    # `flash-notice` is drawn under the word "Done".
    def notice
      return "Created #{project.name}." if failure

      "Created #{project.name}. Its folder is #{Project::Folders::ROOT}/#{project.slug}."
    end

    def alert
      return if failure.nil?

      failure == :unreachable ? UNREACHABLE : REFUSED
    end
  end

  def self.call(user, project)
    return Result.new(project:, failure: nil) unless project.save

    Result.new(project:, failure: ensure_folder(user, project))
  end

  def self.ensure_folder(user, project)
    project.ensure_library_folder!(user)
    nil
  rescue FileLayer::FetchError => e
    log_failure(project, e)
    :unreachable
  rescue StandardError => e
    log_failure(project, e)
    :refused
  end

  def self.log_failure(project, error)
    Rails.logger.warn("[projects] folder ensure failed for #{project.slug}: #{error.class} #{error.message}")
  end
  private_class_method :ensure_folder, :log_failure
end
