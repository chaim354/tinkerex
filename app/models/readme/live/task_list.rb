class Readme
  module Live
    # `tasks`: the to-dos as a GFM task list in position order: `- [x]` done, `- [ ]` open. A
    # "doing" task (the desktop client still makes them) is open and unmarked, as on the page.
    # kramdown's GFM parser renders these as disabled checkboxes.
    module TaskList
      def self.call(_args, context:, mode:)
        tasks = context.tasks
        return Live.note("No to-dos yet.") if tasks.empty?

        tasks.map do |task|
          box = task.done? ? "x" : " "
          "- [#{box}] #{Live.cell(task.title)}"
        end.join("\n")
      end
    end
  end
end
