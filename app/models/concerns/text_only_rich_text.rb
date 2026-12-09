# Enforces on the server the text-only policy that `attachments="false"` states in the editor only.
#
# Lexxy is configured attachment-free so Active Storage is never used for user content (CLAUDE.md
# §15). That attribute governs the browser and nothing else: Action Text's sanitizer preserves
# <action-text-attachment>, so a body posted directly creates a real, rendering attachment.
#
# The element is removed rather than its attributes scrubbed, so no attachment survives a save
# whatever attributes a future Action Text or Lexxy emits.
#
# Deliberate consequence: Note and BuildLogEntry (which validate body presence) reject a body that
# was only an attachment, because it strips to empty. A test pins this so it is not read as a
# regression. Release's `notes` are optional, so there it strips to a blank changelog.
module TextOnlyRichText
  extend ActiveSupport::Concern

  ATTACHMENT_SELECTOR = "action-text-attachment".freeze

  included do
    # Which rich text attribute this model carries: `body` by default, `notes` on Release. One
    # strip for every model rather than a copy per model, because forgetting the policy is silent.
    class_attribute :text_only_rich_text_attribute, instance_writer: false, default: :body
    before_validation :strip_rich_text_attachments
  end

  private

  # Returns early when there is nothing to strip, saving a serialisation and an attribute write.
  def strip_rich_text_attachments
    attribute = text_only_rich_text_attribute
    content = public_send(attribute)&.body
    return if content.nil?

    # Mutates the live tree in place, which is safe only because of the replacement that follows.
    # `.body` returns a memoized Content, not a copy (ActionText::Fragment#update dups to avoid
    # exactly this). Replacing the attribute right after discards the mutated Content; do not move
    # that replacement away or reuse this fragment.
    fragment = content.fragment.source
    nodes = fragment.css(ATTACHMENT_SELECTOR)
    return if nodes.empty?

    nodes.each(&:remove)
    public_send("#{attribute}=", fragment.to_html)
  end
end
