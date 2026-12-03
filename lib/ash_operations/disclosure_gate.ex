defmodule AshOperations.DisclosureGate do
  @moduledoc """
  The host's decision on whether a `discloses? true` operation may send.

  Called inside the generated action, after the arguments are cast and before
  the transport is called, with the action's context (actor, tenant). A refusal
  sends nothing and fails the action with reason `:disclosure_refused`;
  `code` becomes the error's `provider_code`, so it must be a short code, never
  data.

  The gate decides from the host's own records (the `disclosure_ref` names one);
  it never inspects the payload.

  It is asked in every execution context, so a call the section's `stub` answers outside
  `:live` is refused exactly when the live call would be. It is not asked when the call is
  refused for its execution context (`:effect_refused`), since nothing would be sent.
  """

  @type subject :: %{
          resource: module(),
          provider: atom(),
          operation: atom(),
          effect: :read | :write,
          disclosure_ref: String.t()
        }

  @callback authorize(subject(), context :: struct() | map()) ::
              :ok | {:error, code :: String.t()}
end
