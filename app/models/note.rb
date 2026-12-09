# A note attached to a file by node_id (a bare string, no FK — like FileAttachment).
# User-scoped; a file has many notes. The body is Action Text (Lexxy in the browser).
class Note < ApplicationRecord
  belongs_to :user

  has_rich_text :body
  include TextOnlyRichText

  validates :node_id, presence: true
  validates :body, presence: true
end
