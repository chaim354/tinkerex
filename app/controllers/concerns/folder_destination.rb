# Where the top bar's Upload and New menu put what they make: the folder the maker is looking at,
# set by the action that renders that folder and by nothing else. Nothing here reads session or user
# state. A page with no folder leaves this nil, and Upload asks with the folder chooser.
# architecture_invariants_test.rb forbids the retired global "current project" names.
module FolderDestination
  extend ActiveSupport::Concern

  # `path` is root-relative with no leading slash, and "" at the library root (Library::Tree#path_for's
  # spelling). `primary` is whether Upload is this screen's accent action
  # (docs/invariants/design-system.md rule 13).
  Destination = Data.define(:node_id, :path, :primary) do
    def caption = path.presence || "the library root"
  end

  included do
    helper_method :folder_destination, :upload_primary?, :upload_return
  end

  private

  def folder_destination = @folder_destination

  # A page that shows no folder (Recent) makes Upload primary here; this changes Upload's weight,
  # never its destination. It is a separate flag because a Destination with a nil node_id means the
  # library root, not "ask".
  def upload_primary? = @upload_primary || @folder_destination&.primary || false
  def upload_primary! = (@upload_primary = true)

  def use_folder_destination(node_id, path:, primary: false)
    @folder_destination = Destination.new(node_id:, path: path.to_s, primary:)
  end

  # Where a successful top-bar upload goes next, on the one page that changes it (the onboarding
  # wizard's Files step). `flag` is the allowlisted `return_to` the share/s3 form posts; `url` is the
  # chunk uploader's redirectUrl. nil on every other page.
  UploadReturn = Data.define(:flag, :url)

  def upload_return = @upload_return
  def use_upload_return(flag, url:) = (@upload_return = UploadReturn.new(flag:, url:))
end
