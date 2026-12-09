# The calculator modal and the Calculations panel.
module CalculationsHelper
  # The panel's rows for a project: the target CalculationsController#create's stream replaces, so a
  # save lands in the panel when that project's page is open.
  def calculation_rows_id(project) = "calculation-rows-#{project.id}"

  # The page's own project, for the save form to preselect. Anything else, including an ivar another
  # controller happened to name `@project`, is nil and the form asks.
  def calculator_project_id
    @project.id if @project.is_a?(Project) && @project.persisted?
  end

  # The keyboard shortcut as the maker's keyboard prints it: ⌥C on a Mac or iPad, Alt+C elsewhere.
  # calculator_controller.js listens for both, so a misread user agent costs a label, never the
  # shortcut. `aria-keyshortcuts` always takes Alt+C.
  CALCULATOR_KEYS = "Alt+C".freeze

  def calculator_shortcut
    request.user_agent.to_s.match?(/Macintosh|iPhone|iPad/) ? "⌥C" : CALCULATOR_KEYS
  end

  # What the calculator showed: the number to ten significant digits with its unit, or, for an inch
  # result saved at 1/16 or 1/32, the fraction (`≈` when it rounds). The same rules as lib/calc.js's
  # formatNumber and formatInches, restated because the panel renders without the engine;
  # calculations_test.rb pins the shared cases.
  def calculation_result_text(calculation)
    if calculation.unit == "in" && calculation.inch_fraction
      inch_fraction_text(calculation.result, calculation.inch_fraction)
    else
      number = calculation_number(calculation.result)
      case calculation.unit
      when "" then number
      when "°" then "#{number}°"
      else "#{number} #{calculation.unit}"
      end
    end
  end

  private

  def calculation_number(value)
    text = number_with_precision(value, precision: 10, significant: true, strip_insignificant_zeros: true)
    text == "-0" ? "0" : text
  end

  def inch_fraction_text(inches, denominator)
    steps = (inches * denominator).round
    whole, rest = steps.abs.divmod(denominator)
    common = rest.gcd(denominator)
    fraction = "#{rest / common}/#{denominator / common}" unless rest.zero?
    body = [ (whole unless whole.zero? && fraction), fraction ].compact.join(" ")
    sign = steps.negative? ? "-" : ""
    exact = ((steps.to_f / denominator) - inches).abs < 1e-9
    "#{"≈ " unless exact}#{sign}#{body} in"
  end
end
