require "nokogiri"
require "set"

module Previews
  # LightBurn (.lbrn/.lbrn2) XML -> a structured "recipe" Hash for the file page's Laser
  # Settings panel: per-layer speed/power/passes/mode/colour + job size, machine, text, counts.
  #
  # Best-effort and non-throwing: parse returns nil for a non-LightBurn or malformed document and
  # omits any field it cannot read, so it can never turn a renderable file into a failed preview.
  # Reuses Lbrn2's colour and geometry helpers rather than re-deriving them.
  module LbrnMetadata
    module_function

    # Nokogiri returns strings; keep keys as strings so the Hash round-trips a JSON column.
    def parse(bytes)
      doc = Lbrn2.parse_document(bytes)
      root = doc.root
      return nil if root.nil? || root.name != "LightBurnProject"

      used = doc.xpath("//Shape").filter_map { |s| s["CutIndex"] }.to_set
      # Job size is measured by the same walk that draws the thumbnail, never a private copy. On a
      # multi-page file it is the saved page's size.
      job, pages = Lbrn2.page_metadata(doc)

      {
        "app_version"     => root["AppVersion"],
        "format_version"  => root["FormatVersion"],
        "machine"         => device_name(root),
        "material_height" => Lbrn2.num(root["MaterialHeight"]),
        "job"             => job,
        "pages"           => pages,
        "shape_count"     => Lbrn2.shape_count(doc),
        "text"            => text_strings(doc).presence,
        "layers"          => layers(doc, used).presence
      }.compact.presence
    rescue StandardError
      nil
    end

    def layers(doc, used)
      Lbrn2.cut_settings(doc).filter_map do |cs|
        idx = val(cs, "index")
        next if idx.nil? || !used.include?(idx.to_s)

        {
          "index"     => idx.to_s,
          "name"      => val(cs, "name"),
          # The file's own colour if it has one, else LightBurn's built-in palette for this index,
          # which is the ordinary case: real exports do not write <color>.
          "color"     => (c = val(cs, "color")).present? ? Lbrn2.normalize_color(c) : Lbrn2.layer_color(idx),
          # The colour's name, carried separately from "name" so the raw layer name stays
          # available. Only when the colour came from the palette: `Lbrn2.layer_name` names the
          # palette entry, so on a recoloured layer it would print "Blue" beside a green swatch.
          # No name is better than a wrong one; the view falls back to the index.
          "color_name" => (c.present? ? nil : Lbrn2.layer_name(idx)),
          "mode"      => mode(cs["type"]),
          "speed"     => Lbrn2.num(val(cs, "speed")),
          "power_max" => Lbrn2.num(val(cs, "maxPower")),
          "power_min" => Lbrn2.num(val(cs, "minPower")),
          # An absent `numPasses` means one pass, not unknown: LightBurn writes only values that
          # differ from its defaults. nil would be dropped by `.compact` and leave the Passes cell
          # empty on almost every real layer.
          #
          # Not extended to other sometimes-absent fields: `minPower` has no flat default (it
          # tracks maxPower unless the layer ramps), so a guess there would invent data.
          "passes"    => (p = Lbrn2.num(val(cs, "numPasses"))) ? p.to_i : 1
        }.compact
      end.sort_by { |l| l["index"].to_i }
    end

    # LightBurn 'Scan' is labelled 'Fill' in the UI; 'Cut'/'Image' pass through. Unknown -> nil.
    def mode(type)
      case type
      when "Cut"   then "Cut"
      when "Scan"  then "Fill"
      when "Image" then "Image"
      else type.presence
      end
    end

    # A value stored either as an attribute (cs["speed"]) or a child (<speed Value="..">/<speed>text).
    # Mirrors Lbrn2#cut_colors so both real-export forms parse.
    def val(node, key)
      node[key].presence || node.at_xpath(key)&.[]("Value").presence || node.at_xpath(key)&.text.presence
    end

    def device_name(root)
      root["DeviceName"] ||
        root.at_xpath(".//DeviceName")&.[]("Value") ||
        root.at_xpath(".//DeviceName")&.text.presence
    end

    def text_strings(doc)
      doc.xpath("//Shape[@Type='Text']").filter_map do |s|
        (s["Str"] || s.at_xpath("Str")&.[]("Value") || s.at_xpath("Str")&.text).to_s.strip.presence
      end
    end
  end
end
