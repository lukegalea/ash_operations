defmodule AshOperations.Run do
  @moduledoc """
  The run step of every generated operation action:

  1. Read the call's execution context from the action's context
     (`context: %{execution_context: :live}`, see `AshOperations.ExecutionContext`).
     `:live` goes to the section's `transport`. `:scenario`, `:eval` and `:shadow` go to
     its `stub`, or fail with reason `:effect_refused` and `provider_code` `"not_live"`
     when none is declared. A missing, unknown or unreadable context fails with
     `:effect_refused` whether a stub is declared or not: it is never assumed live.
     A refusal sends nothing.
  2. Build the request from the declaration and the cast arguments. An argument
     that cannot go on the wire fails with reason `:bad_request`, its
     `provider_code` naming the argument (`AshOperations.Request`).
  3. For `discloses? true`, ask the section's disclosure gate, with the action's
     context, in every execution context. A refusal sends nothing.
  4. Hand the request to the transport (or the stub), with the call in `meta.call`:
     the action's actor and tenant, and the values of its `in: :context` params; and
     the execution context in `meta.execution_context`.

  Every call gets a `correlation_id` in `meta` (beside `meta.call`, never inside it): a UUID
  made for the call, or the one the caller put in the action's context
  (`context: %{correlation_id: id}`). It names the call on the request's telemetry and on
  every error the call returns, including the ones that send nothing. A `correlation_id`
  in the context that is not a UUID fails the call with reason `:bad_request` and
  `provider_code` `"invalid_correlation_id"`; nothing is sent.

  Returns `{:ok, body}` — the provider's decoded body — or
  `{:error, %AshOperations.Error{}}`.
  """

  use Ash.Resource.Actions.Implementation

  alias AshOperations.{Error, ExecutionContext, Info, Param, Request}

  @impl true
  def run(input, opts, context) do
    resource = input.resource
    operation = Info.operation(resource, Keyword.fetch!(opts, :operation))

    base = meta(resource, operation)

    with {:ok, correlation_id} <- correlation_id(input.context, base),
         meta =
           base
           |> Map.put(:correlation_id, correlation_id)
           |> Map.put(:call, call(operation, input.arguments, context)),
         {:ok, execution_context, sender} <- sender(resource, input.context, meta),
         meta = Map.put(meta, :execution_context, execution_context),
         {:ok, request} <- build(operation, input.arguments, meta),
         :ok <- gate(resource, operation, input.arguments, context, meta),
         {:ok, %{body: body}} <- sender.request(request, meta) do
      {:ok, body}
    end
  end

  # Who answers the call: the transport for `:live`, the declared stub for any other
  # context. Without a stub, or without a usable context, nobody does.
  defp sender(resource, context, meta) do
    case ExecutionContext.read(context) do
      {:ok, :live} ->
        {:ok, :live, Info.transport(resource)}

      {:ok, execution_context} ->
        case Info.stub(resource) do
          nil -> {:error, refused("not_live", execution_context, meta)}
          stub -> {:ok, execution_context, stub}
        end

      {:error, problem} ->
        {:error, refused("execution_context_#{problem}", nil, meta)}
    end
  end

  defp refused(code, execution_context, meta) do
    %{error(:effect_refused, code, meta) | execution_context: execution_context}
  end

  defp correlation_id(context, meta) do
    case Map.fetch(context, :correlation_id) do
      :error ->
        {:ok, Ecto.UUID.generate()}

      {:ok, id} ->
        # `Ecto.UUID.cast/1` also takes a 16-byte binary as the raw form, so a 16-character
        # string would pass: only the 36-character text form is accepted.
        with true <- is_binary(id) and byte_size(id) == 36,
             {:ok, uuid} <- Ecto.UUID.cast(id) do
          {:ok, uuid}
        else
          _ -> {:error, error(:bad_request, "invalid_correlation_id", meta)}
        end
    end
  end

  defp build(operation, arguments, meta) do
    case Request.build(operation, arguments) do
      {:ok, request} -> {:ok, request}
      {:error, {code, _message}} -> {:error, error(:bad_request, code, meta)}
    end
  end

  defp gate(_resource, %{discloses?: false}, _arguments, _context, _meta), do: :ok

  defp gate(resource, operation, arguments, context, meta) do
    subject = %{
      resource: resource,
      provider: meta.provider,
      operation: operation.name,
      effect: operation.effect,
      disclosure_ref: Map.fetch!(arguments, :disclosure_ref)
    }

    case Info.disclosure_gate(resource).authorize(subject, context) do
      :ok -> :ok
      {:error, code} when is_binary(code) -> {:error, error(:disclosure_refused, code, meta)}
    end
  end

  # What the transport may decide from, beside the request: who is calling, for which
  # tenant, and the arguments declared to stay off the wire.
  defp call(operation, arguments, context) do
    %{
      actor: Map.get(context, :actor),
      tenant: Map.get(context, :tenant),
      context_params:
        for %Param{in: :context, name: name} <- operation.params, into: %{} do
          {name, Map.get(arguments, name)}
        end
    }
  end

  defp meta(resource, operation) do
    %{
      provider: Info.provider(resource),
      operation: operation.name,
      method: operation.method,
      effect: operation.effect,
      idempotent?: operation.idempotent?,
      timeout: operation.timeout,
      max_attempts: operation.max_attempts,
      response: operation.response,
      telemetry_prefix: Info.telemetry_prefix(resource)
    }
  end

  defp error(reason, code, meta) do
    Error.exception(
      reason: reason,
      provider_code: code,
      provider: meta.provider,
      operation: meta.operation,
      correlation_id: Map.get(meta, :correlation_id)
    )
  end
end
