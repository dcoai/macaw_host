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
      "a recorded exception (#33): migrate/1 reads the host application's own :ecto_repos and config/3 its own :data_dir, the app named by the caller. The release tasks run as the host application, at its edge (bin/<app> eval), and spec/00 §4.4 rule 3 lets an application read its own configuration there"
  },
  %{
    file: "test/macaw/host/health_test.exs",
    call: "Process.sleep",
    count: 6,
    reason:
      "the health checks under test: a slow check sleeps 150 ms and a stuck one 10 s, so the report's deadline, which is time itself, has something to cut off. Kept (#33): a check that answers late but inside the deadline is only slow in time, and only a clock tells it from a fast one"
  },
  %{
    file: "test/macaw/host/health_test.exs",
    call: "System.monotonic_time",
    count: 4,
    reason:
      "the deadline is the behavior: the report must return within it however its checks hang (rule 1's exception, when time itself is the behavior). Kept (#33): counting the checks cut off can't replace the bound, because checks waited on one after another, each given the whole deadline (macaw_compose#70), cut off the same checks and answer N deadlines late; only the elapsed time tells the report's one deadline from N"
  }
]
