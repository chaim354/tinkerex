module Previews
  # The colours every server-rendered thumbnail is drawn in: ink on paper.
  #
  # Every render paints a pure-white ground, and "pure" is load-bearing. The browser multiplies a
  # thumbnail onto a themed card (`--thumb-stage`, design-system.md), so white becomes the card in
  # both themes, and pictures we did not draw (LightBurn's embedded thumbnail, a PDF page) sit on
  # the same ground. A ground a shade off white survives the multiply as a tinted square.
  #
  # INK equals Paper's `--fg` (application.css's first `:root` block).
  #
  # MATERIAL is the one mesh colour, for the STL thumbnailer, F3D's fallback and the 3D viewer's
  # default (`--model-material`). It is not per theme because it clears 3:1 contrast on every
  # ground a mesh meets in both themes; a per-theme colour would repaint the model on a theme switch.
  #
  # The crate cannot read this file: `tools/stl-thumbnailer/src/lib.rs` spells PAPER and MATERIAL
  # as its own `BG`/`MATERIAL`. `palette_test.rb` holds those, these and the CSS tokens equal
  # statically, because the CI image bakes the binary and no Ruby test may assert STL pixels.
  #
  # ACCENT is Paper's `--accent`, drawn only by `HtmlThumb` (the card is light in both themes).
  #
  # Changing a value here is a re-render: bump the `THUMBNAIL_REVISION` of every renderer that
  # paints it (§14h) — `Stl` (and `ThreeMf` with it), `Mesh`, `TextThumb`, `HtmlThumb` — or the
  # library keeps the old picture forever. A MATERIAL change also needs the crate rebuilt; ship
  # both or neither.
  module Palette
    PAPER = "#ffffff".freeze
    INK = "#1b1c19".freeze
    MATERIAL = "#7f7b73".freeze
    ACCENT = "#c2410c".freeze
  end
end
