defmodule AshOperations.SerialFilesGuardTest do
  # The checks are ScopedEnv.Guard.Case's (plain file reads, no database). Every list only
  # shrinks: make a file async, or move its write to ScopedEnv.Test, then delete its line.
  use ScopedEnv.Guard.Case,
    # Serial test files when the guard went in.
    serial_seed: [],
    # Async files that still write node-global state.
    global_write_allow: ~w(
      test/ash_operations_test.exs
      test/correlation_test.exs
      test/webhook_test.exs
    )
end
