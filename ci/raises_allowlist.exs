# The raises macaw_host keeps, read by ci/raises.exs (#28, dco-tek/macaw/macaw#243,
# spec/00 §6). Each entry names one function that raises, its class and why:
#
#   %{at: {Module, :fun, arity}, class: :bang | :compile | :mix_task | :invariant, reason: "..."}
#
# A raise outside the list fails the check, and so does an entry that matches no raise.
# Prefer answering a value. A `!` twin raises `ArgumentError` with its value twin's words,
# exactly where the value twin answers an error.
[
  %{
    at: {Macaw.Host.Config, :load!, 3},
    class: :bang,
    reason:
      "load/3's twin, for a host's boot (class d): a broken config.exs or environment stops the boot naming every fault"
  },
  %{
    at: {Macaw.Host.Config.Literal, :read!, 1},
    class: :bang,
    reason: "read/1's twin: a literal file read where a fault should stop the caller"
  },
  %{
    at: {Macaw.Host.Config.Literal, :parse!, 2},
    class: :bang,
    reason: "parse/2's twin: literal text parsed where a fault should stop the caller"
  },
  %{
    at: {Macaw.Host.Config.Literal, :write!, 3},
    class: :bang,
    reason: "write/3's twin: a literal file written where a failed write should stop the caller"
  },
  %{
    at: {Macaw.Host.Secrets, :ensure!, 3},
    class: :bang,
    reason:
      "ensure/3's twin, for a host's boot (class d): a secret leaked by its mode, or unreadable, stops the boot rather than being used"
  },
  %{
    at: {Macaw.Host.Secrets, :put!, 3},
    class: :bang,
    reason: "put/3's twin: a restore from backup that should stop on a secret it can't write"
  },
  %{
    at: {Macaw.Host.Ctl.Description, :new!, 2},
    class: :bang,
    reason: "new/2's twin: a :ctl description written in an app's mix.exs"
  },
  %{
    at: {Macaw.Host.Config, :fetch!, 2},
    class: :invariant,
    reason:
      "get/2's and source/2's name is an atom in the app's own code, never a document's, a viewer's or a source's: an undeclared one is a typo, refused at its first call, not an input to answer"
  },
  %{
    at: {Macaw.Host.Health, :report, 3},
    class: :invariant,
    reason:
      "extra is the app's own code (its version and build), never a document's, a viewer's or a source's: setting :healthy or :checks is a programming error refused at the call, before any check runs, and the report is the answer, with no error to carry it"
  },
  %{
    at: {Macaw.Host.Health, :to_wire, 1},
    class: :invariant,
    reason:
      "its argument is a report report/3 built, in the app's own code; a map that isn't one is a programming error, and the wire form it would answer has no error shape"
  },
  %{
    at: {Macaw.Host.Health, :word, 2},
    class: :invariant,
    reason:
      "report/3 turns every check's answer that isn't a term into an {:error, detail} naming it, so no report it built holds one; only a hand-built map in the app's code reaches this"
  },
  %{
    at: {Mix.Tasks.Macaw.Host.Ctl, :run, 1},
    class: :mix_task,
    reason:
      "how mix macaw.host.ctl fails (class f): bad arguments, or the {:error, message} its logic beneath answers (Description.new/2, Ctl.generate/2)"
  },
  %{
    at: {Mix.Tasks.Macaw.Host.Ctl, :check, 2},
    class: :mix_task,
    reason:
      "how mix macaw.host.ctl --check fails (class f): the committed script can't be read or differs, the {:error, message} of Ctl.compare/2"
  },
  # The request plugs, merged in from macaw_plug (#54, spec/09 §5): every entry a ! twin.
  %{
    at: {Macaw.Plug.ClientIp, :config!, 1},
    class: :bang,
    reason:
      "config/1's twin, which init/1 answers: a malformed static trusted_proxies list fails where the pipeline is built"
  },
  %{
    at: {Macaw.Plug.RateLimit, :config!, 1},
    class: :bang,
    reason:
      "config/1's twin, which init/1 answers: a limiter's options written in a host's pipeline"
  },
  %{
    at: {Macaw.Plug.BasePath, :config!, 1},
    class: :bang,
    reason:
      "config/1's twin, which init/1 answers: the prefix check's options written in a host's pipeline"
  },
  %{
    at: {Macaw.Plug.Session, :config!, 1},
    class: :bang,
    reason:
      "config/1's twin, which init/1 calls: the session's options written in a host's endpoint"
  },
  %{
    at: {Macaw.Plug.RateLimit, :new!, 2},
    class: :bang,
    reason: "new/2's twin, for a limiter written in a host's code"
  },
  %{
    at: {Macaw.Plug.SecurityHeaders, :config!, 1},
    class: :bang,
    reason:
      "config/1's twin, which init/1 answers: an unknown option or a policy it can't write fails where the pipeline is built"
  },
  %{
    at: {Macaw.Plug.SecurityHeaders, :permissions_policy!, 1},
    class: :bang,
    reason: "permissions_policy/1's twin, for features written in a host's code"
  },
  %{
    at: {Macaw.Plug.SecurityHeaders, :policy!, 2},
    class: :bang,
    reason: "policy/2's twin, for directives written in a host's code"
  }
]
