defmodule AshOperations.Test.Stub do
  @moduledoc """
  The synthetic provider's declared stub: what answers a call made outside `:live`.
  Reports each call to the test process as `{:stubbed, request, meta}` and answers
  from the request alone, never from the network.
  """
  @behaviour AshOperations.Transport

  alias AshOperations.Error

  @impl true
  def request(request, meta) do
    send(self(), {:stubbed, request, meta})

    case {meta.operation, request.path} do
      {:get_widget, "/widgets/missing"} ->
        {:error,
         Error.exception(
           reason: :not_found,
           provider: meta.provider,
           operation: meta.operation,
           correlation_id: meta.correlation_id
         )}

      {:get_widget, "/widgets/" <> id} ->
        {:ok, %{status: 200, body: %{"id" => id, "stubbed" => true}, headers: %{}}}

      {_operation, _path} ->
        {:ok, %{status: 200, body: %{"stubbed" => true}, headers: %{}}}
    end
  end
end
