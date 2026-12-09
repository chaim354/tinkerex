require "tempfile"

# Parse a model's instructions PDF (via pdfium + PrintablesPdf) and fill only its empty fields.
# Never overwrites what the user typed, and safe to re-run. Reads bytes through the FileLayer port
# and writes none.
class ExtractPdfMetadataJob < ApplicationJob
  queue_as :default

  # A FetchError is transient (unmounted NAS, S3 5xx), so retry rather than forfeit the one-shot
  # auto-fill. NotFound is terminal and is a quiet no-op below.
  retry_on FileLayer::FetchError, wait: :polynomially_longer, attempts: 3

  def perform(model_id:, node_id:)
    model = Model.find_by(id: model_id)
    node  = model&.user&.nodes&.present&.find_by(node_id:)
    return unless node

    text = read_pdf_text(node)
    return if text.blank?

    data = PrintablesPdf.extract(text:, filename: node.name, title: model.title)
    apply(model, data)
  end

  private

  def read_pdf_text(node)
    return nil unless PdfText.available? # no pdfium -> skip the byte-read entirely
    bytes = node.read_bytes # FetchError propagates to retry_on
    return nil if bytes.blank?
    Tempfile.create([ "pdfmeta", ".pdf" ]) do |tmp|
      tmp.binmode
      tmp.write(bytes)
      tmp.flush
      PdfText.extract(tmp.path)
    end
  rescue FileLayer::NotFound # terminal (deleted file) -> quiet no-op
    nil
  end

  # Fill blanks only. Tags are additive (union) since they aren't a single "blank" value.
  def apply(model, data)
    %i[designer license source_url].each do |f|
      model[f] = data[f] if model[f].blank? && data[f].present?
    end
    model.notes = data[:description] if model.notes.blank? && data[:description].present?
    model.print_settings = data[:print_settings] if model.print_settings.blank? && data[:print_settings].present?
    if data[:tags].present?
      model.tag_list = (model.tags.map(&:name) + data[:tags]).uniq.join(", ")
    end
    model.save!
  end
end
