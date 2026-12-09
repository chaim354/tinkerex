# What a file's preview area may offer and how its save doors refuse: the editability rule, the HTML
# sandbox frame, and the JSON error shape. One concern, so a file cannot be editable on its page and
# read-only in its embed. `FilesController::EDITABLE_MAX_BYTES` resolves through the include, and
# other files read it there.
module FileEditing
  extend ActiveSupport::Concern

  # A truncated buffer is never editable, so the cap is enforced on the server too. The viewer
  # fetches at most this much and appends "… (truncated)"; saving that buffer would truncate the
  # file, and a refusal that lives only in JavaScript does not stop `curl`.
  EDITABLE_MAX_BYTES = 200_000

  # What may be edited where there is no undo. Inside a working tree, any text, because git is the
  # undo. Outside one, a save replaces the file for good, so only the two prose extensions: a writable
  # editor over a slicer's `.gcode` with no history is a worse offer than showing it read-only.
  # Deliberately not `FileAttachment.text?`, which decides what the viewer can display. Extensionless
  # text is read-only outside a repo for the same reason.
  EDITABLE_WITHOUT_HISTORY = %w[.md .txt].freeze

  private

  # The one editability answer: a text viewer, under the size cap, and either inside a working tree
  # or one of the prose extensions.
  def editable_here?(node, kind, repo_root)
    kind == :text && editable?(node) && editable_without_history?(node, repo_root)
  end

  # The sandbox URL for an HTML file with content, nil otherwise. A fresh token per render, so an open
  # page outlives it only by HtmlSandbox::TTL. The file's own name is the path, so the page's
  # relative links resolve inside its folder.
  def html_frame_url_for(node, info)
    return nil unless info&.content_token && FileAttachment.html?(node.name)

    sandbox_path(HtmlSandbox.token_for(owner: current_user, node:), node.name)
  end

  def editable_without_history?(node, repo_root)
    return true if repo_root.present?

    EDITABLE_WITHOUT_HISTORY.include?(File.extname(node.name.to_s).downcase)
  end

  def editable?(node)
    return false unless FileAttachment.text?(node.name)

    size = FileLayer.current.stat(current_user, node_id: node.node_id)&.size
    size.present? && size <= EDITABLE_MAX_BYTES
  end

  def render_save_error(status, message)
    render json: { ok: false, error: message }, status:
  end
end
