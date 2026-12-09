# Who may read what through the sandbox door (SandboxController, docs/invariants/files-preview.md
# "The sandbox door"). A library HTML file runs its own scripts, so it is served from
# `/sandbox/<token>/<path>` under an enforcing CSP `sandbox` policy that gives the document an
# opaque origin. This class answers: is this token good, and which file does this path name.
#
# The token is the credential, never the session: a sandboxed document's requests are all
# cross-site and carry no `SameSite=Lax` cookie, so a cookie-checked door would refuse every file
# beside the HTML. The token names the owner, the HTML file and, on a visitor's page, the project.
# It is signed under its own purpose and expires in TTL; each page render mints a fresh one.
#
# A path names the HTML file or a file in its folder and below, never above. Resolved by parent
# edge and name, never a `storage_path` (chunk_remote nodes have none, and a moved child's path is
# stale until a scan; §14a). A segment that is empty, `..`, or starts with a dot is refused, never
# normalised: normalising `a/../b` would turn a refusal into a read of something else, and the dot
# rule keeps `.git`, `.trash` and every dot-file out.
#
# A public token re-asks the page's question for every file: the project must still be published
# and `Project::Publication#permits?` must pass. So unpublishing closes the door on the next
# request, and the door never serves a file the public file page would refuse.
class HtmlSandbox
  PURPOSE = "html_sandbox".freeze
  TTL = 12.hours

  # The catalog's size is the gate, before any read: the port's `read` takes no byte limit and holds
  # the whole file in memory. Room for mesh-heavy viewers without letting one request pull a
  # FileLayer::MAX_BYTES file through a Puma thread.
  MAX_BYTES = 32 * 1024 * 1024

  # What the frame may do: one string for the response header and the <iframe> attribute alike.
  # `allow-popups-to-escape-sandbox` lets an outbound link open a working site in a new tab; it
  # cannot reopen this door unsandboxed, because every response from it carries the header.
  #
  # Never `allow-same-origin`: it hands the document this app's origin back (the session, every
  # page), which is what the sandbox exists to withhold. sandbox_test.rb refuses it in both places.
  PERMISSIONS = %w[
    allow-scripts allow-forms allow-modals allow-popups allow-popups-to-escape-sandbox
    allow-downloads allow-pointer-lock
  ].join(" ").freeze

  # The page's own facts, read once per request: the file's owner, the HTML file the token names,
  # and the visitor's project (nil on the owner's own pages).
  Grant = Data.define(:owner, :html, :public_project)

  def self.token_for(owner:, node:, project: nil)
    verifier.generate({ "u" => owner.id, "n" => node.node_id, "p" => project&.id },
                      purpose: PURPOSE, expires_in: TTL)
  end

  # nil for anything that is not a live grant: a forged, expired or foreign token, an owner or file
  # gone since it was minted, an HTML file that is no longer HTML, a project that is no longer
  # published, or one that no longer permits the file. The door answers every one of them 404.
  def self.grant(token)
    data = verifier.verified(token.to_s, purpose: PURPOSE)
    return nil unless data.is_a?(Hash)

    owner = User.find_by(id: data["u"])
    html = owner&.nodes&.present&.find_by(node_id: data["n"].to_s, kind: "file")
    return nil unless html && FileAttachment.html?(html.name)

    pub = nil
    if data["p"]
      project = owner.projects.published.find_by(id: data["p"])
      return nil unless project

      pub = Project::Publication.new(project)
      return nil unless pub.permits?(html)
    end
    Grant.new(owner:, html:, public_project: pub)
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ArgumentError
    nil
  end

  # The node `path` names under this grant, or nil. `path` is the route's glob, already
  # percent-decoded by the router.
  def self.resolve(grant, path)
    segments = path.to_s.split("/", -1)
    return nil if segments.empty? || segments.any? { |s| s.empty? || s.start_with?(".") }

    nodes = grant.owner.nodes.present
    parent = grant.html.parent_node_id
    segments[0..-2].each do |name|
      dir = nodes.find_by(parent_node_id: parent, name:, kind: "dir")
      return nil unless dir

      parent = dir.node_id
    end
    node = nodes.find_by(parent_node_id: parent, name: segments.last, kind: "file")
    return nil unless node
    return nil if grant.public_project && !grant.public_project.permits?(node)

    node
  end

  # URL-safe because the token rides a path segment: standard base64's `/` would split it and `+`
  # would be read back as a space by anything form-decoding the path.
  def self.verifier
    @verifier ||= ActiveSupport::MessageVerifier.new(
      Rails.application.key_generator.generate_key(PURPOSE), digest: "SHA256", serializer: JSON, url_safe: true
    )
  end
end
