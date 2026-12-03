defmodule AshOperations.Transport do
  @moduledoc """
  The one module per provider that speaks HTTP.

  `request/2` receives a built request and the operation's metadata and returns
  the provider's status and decoded body, or a typed
  `AshOperations.Error`. Retrying, classification and
  telemetry are the transport's job; `AshOperations.Http`
  implements all three over `Req` and is what a provider transport normally
  `use`s.

  A query value is a string, or a list of strings for an `explode: false` param:
  one key whose elements are joined by a comma that is not encoded
  (`?ids=a,b`), each element encoded on its own. Only such a param produces a
  list. A transport that implements this behaviour itself, rather than through
  `AshOperations.Http`, must send it that way.

  `meta.call` describes the call itself: the action's `actor` and `tenant`, and
  `context_params`, the values of the operation's `in: :context` params by name.
  None of it is on the request. Treat it as input for choosing a destination or a
  credential; never copy it into telemetry or an error.

  `meta.correlation_id` names the call (a UUID, never derived from `meta.call`). A transport
  puts it on its telemetry and its errors, and reads nothing else to correlate a call.

  `meta.execution_context` is the call's `AshOperations.ExecutionContext`. The section's
  `transport` only ever sees `:live`. A section's `stub` implements this same behaviour and
  sees `:scenario`, `:eval` or `:shadow`; it answers from the request alone and never
  reaches outside the application.
  """

  alias AshOperations.Error

  @type request :: %{
          required(:method) => :get | :post | :put | :patch | :delete,
          required(:path) => String.t(),
          required(:query) => [{String.t(), String.t() | [String.t()]}],
          required(:body) => nil | {:json, map()} | {:multipart, list()}
        }

  @type meta :: %{
          required(:provider) => atom(),
          required(:operation) => atom(),
          required(:method) => atom(),
          required(:effect) => :read | :write,
          required(:idempotent?) => boolean(),
          required(:timeout) => pos_integer(),
          optional(:max_attempts) => pos_integer() | nil,
          required(:response) => :json | :binary | :none,
          required(:telemetry_prefix) => [atom()],
          required(:correlation_id) => String.t(),
          required(:execution_context) => AshOperations.ExecutionContext.t(),
          optional(:call) => call()
        }

  @type call :: %{
          actor: term(),
          tenant: term(),
          context_params: %{optional(atom()) => term()}
        }

  @type response :: %{
          required(:status) => pos_integer(),
          required(:body) => term(),
          required(:headers) => map(),
          optional(:request_id) => String.t() | nil
        }

  @callback request(request(), meta()) :: {:ok, response()} | {:error, Error.t()}
end
