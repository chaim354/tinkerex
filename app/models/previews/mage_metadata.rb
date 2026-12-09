require "nokogiri"

module Previews
  # MillMage (`.mage`) XML -> a structured "recipe" Hash for the file page's CNC panel:
  # per-operation tool/feeds/speeds/depths + job size, machine, counts.
  #
  # A separate module from `LbrnMetadata`, not a branch of it: the formats share a geometry dialect
  # and nothing else. LightBurn has layers with speed/power/passes; MillMage has operations with an
  # endmill, feeds, spindle speed and depths. Merged, half the keys would always be nil.
  #
  # Best-effort and non-throwing, like LbrnMetadata: nil for a non-MillMage or malformed document,
  # and any unreadable field omitted, so it can never turn a renderable file into a failed preview.
  module MageMetadata
    module_function

    # Nokogiri returns strings; keep keys as strings so the Hash round-trips a JSON column.
    def parse(bytes)
      doc = Lbrn2.parse_document(bytes)
      root = doc.root
      return nil if root.nil? || root.name != "MillMageProject"

      # Pages exactly as LbrnMetadata reads them, the same walk, so the two panels cannot disagree
      # about what a page is (see Lbrn2.pages).
      job, pages = Lbrn2.page_metadata(doc)

      {
        "app_version"     => root["AppVersion"],
        "format_version"  => root["FormatVersion"],
        "machine"         => root["DeviceName"].presence,
        "material_height" => Lbrn2.num(root["MaterialHeight"]),
        "job"             => job,
        "pages"           => pages,
        "shape_count"     => Lbrn2.shape_count(doc),
        "operations"      => operations(doc).presence
      }.compact.presence
    rescue StandardError
      nil
    end

    def operations(doc)
      doc.xpath("//Operation").map do |op|
        tool = op.at_xpath("./ToolDef")
        {
          "type"          => op["type"].presence,
          "name"          => val(op, "name") || op["type"].presence,
          "tool"          => tool && val(tool, "name"),
          "tool_type"     => tool && val(tool, "type"),
          "tool_diameter" => num(effective(op, tool, "diameter")),
          "flutes"        => (f = num(effective(op, tool, "fluteCount"))) && f.to_i,
          "feed_rate"     => num(effective(op, tool, "feedRate")),
          "plunge_rate"   => num(effective(op, tool, "plungeRate")),
          "spindle_speed" => num(effective(op, tool, "spindleSpeed")),
          "pass_depth"    => num(effective(op, tool, "passDepth")),
          "step_over"     => num(effective(op, tool, "stepOver")),
          # Operation-only: how deep the job goes. With pass_depth it says how many passes run.
          "final_depth"   => num(val(op, "finalDepth"))
        }.compact
      end
    end

    # The Operation wins; the ToolDef is only the fallback. A ToolDef is a reusable library entry
    # with the tool's defaults, the Operation is what this job will run, and real files disagree.
    # Reading the ToolDef first would show a number the machine is not going to use.
    def effective(op, tool, key)
      val(op, key) || (tool && val(tool, key))
    end

    # A value stored either as an attribute or as a child (<key Value=".."/> or <key>text).
    # `at_xpath(key)` is the child axis, so an Operation lookup cannot reach into its own
    # <ToolDef>; that is what makes `effective` a real precedence rule.
    def val(node, key)
      node[key].presence || node.at_xpath(key)&.[]("Value").presence || node.at_xpath(key)&.text.presence
    end

    # Rounded to 3 dp, unlike Lbrn2's: MillMage writes tool values at full float precision
    # (`3.1749999523162842`), which would put binary noise in the panel and the JSON column.
    def num(str) = (v = Lbrn2.num(str)) && v.round(3)
  end
end
