# The uses of a call spec/00 §4.4 bans that . keeps, read by ci/rules.exs
# (dco-tek/macaw/macaw#280). Each use names the file, the call, how many sites it allows,
# and why; a test_code entry names a file under lib/ that is test code that ships:
#
#   %{file: "test/x_test.exs", call: "Process.sleep", count: 1, reason: "..."}
#   %{test_code: "lib/x/conformance.ex", reason: "..."}
#
# More or fewer sites than `count` fail the check, so the list shrinks as uses go.
[
  %{
    file: "lib/macaw/host/release.ex",
    call: "Application.fetch_env!",
    count: 2,
    reason:
      "the release tasks read the host application's own :ecto_repos and :data_dir, named by its app, at the release's edge; exception or removal is decided in macaw_host's removal proposal (macaw#316)"
  },
  %{
    file: "test/macaw/host/health_test.exs",
    call: "Process.sleep",
    count: 6,
    reason:
      "the health checks under test: a slow check sleeps 150 ms and a stuck one 10 s, so the report's deadline, which is time itself, has something to cut off"
  },
  %{
    file: "test/macaw/host/health_test.exs",
    call: "System.monotonic_time",
    count: 4,
    reason:
      "the deadline is the behavior: the report must return within it however its checks hang (rule 1's exception, when time itself is the behavior)"
  }
]
