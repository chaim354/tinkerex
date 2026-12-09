require "open3"

module Previews
  # One external program run under a wall-clock limit: its stdout, stderr and exit status, or the
  # caller's own error once the limit has passed.
  #
  # Only the Gerber pipeline runs under it, at both steps. resvg on a user's SVG, pdfium, f3d and
  # stl-thumbnailer are each handed one file the job has already capped at MAX_PREVIEW_BYTES. node
  # is handed decompressed, user-supplied geometry (up to GerberZip::MAX_EXTRACTED_BYTES), whose
  # cost is in the plotted geometry rather than the byte count, and resvg is then handed node's
  # output, which the job did not cap either. Without a limit a hung program wedges a worker
  # indefinitely, and the workers serve every queue (config/queue.yml), so a few bad files stop
  # every job in the app. A kill is retried as `failed`, not lost.
  #
  # `popen3` with stdout and stderr drained in their own threads, not "wait then read": output
  # can exceed a pipe buffer, and the child would block on the write while we block on `join`.
  # `join(timeout)` answers nil exactly when the child is still running.
  #
  # KILL, not TERM, and to the whole process group (`pgroup: true`, then `-pid`): a wedged program
  # may ignore TERM, and a grandchild inherits the stdout pipe, so killing only the child leaves
  # the reader thread blocked until the orphan exits. `Errno::ESRCH` is the benign race where the
  # group is already gone. The reap and both reader joins run before the raise: no zombie, no
  # thread reading a dead pipe.
  module Subprocess
    module_function

    # `timeout` is in seconds. `error` is the class raised when it passes and `name` is what the
    # message calls the program. A program that cannot be started raises Errno::ENOENT /
    # Errno::EACCES for the caller to map.
    def capture(*cmd, timeout:, error:, name:)
      Open3.popen3(*cmd, pgroup: true) do |stdin, stdout, stderr, wait_thr|
        stdin.close
        out_thread = Thread.new { stdout.read }
        err_thread = Thread.new { stderr.read }
        unless wait_thr.join(timeout)
          begin
            Process.kill("KILL", -wait_thr.pid)
          rescue Errno::ESRCH
            nil
          end
          wait_thr.join
          out_thread.join
          err_thread.join
          raise error, "#{name} timed out after #{timeout}s"
        end
        [ out_thread.value, err_thread.value, wait_thr.value ]
      end
    end
  end
end
