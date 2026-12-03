defmodule AshOperations.Verifiers.SpecResolves do
  @moduledoc """
  With a section `spec`, proves the declarations against the vendored document:

    * the file's sha-256 equals `spec_sha256`, so the spec cannot change
      without a reviewed pin change;
    * every operation's method exists on a path of the same shape
      (`/files/{file_id}` matches the spec's `/files/{id}`);
    * every `in: :query` param of a list type that the spec lists as an array
      is sent the way the spec says: the spec's `style` is `form`, and its
      `explode` equals the param's.

  An endpoint the provider does not publish, or a list it reads another way,
  fails compilation. A param the spec does not list, or lists as a scalar, is
  not judged.
  """

  use Spark.Dsl.Verifier

  alias AshOperations.{Info, Operation, Param, Spec}
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl_state) do
    case Info.spec(dsl_state) do
      nil -> :ok
      path -> verify_spec(dsl_state, path, Info.spec_sha256(dsl_state))
    end
  end

  defp verify_spec(dsl_state, _path, nil),
    do: fail(dsl_state, [:operations, :spec_sha256], "`spec` needs `spec_sha256` to pin it.")

  defp verify_spec(dsl_state, path, pinned) do
    case Spec.load(path) do
      {:error, message} ->
        fail(dsl_state, [:operations, :spec], message)

      {:ok, %{sha256: actual}} when actual != pinned ->
        fail(
          dsl_state,
          [:operations, :spec_sha256],
          "#{path} has sha-256 #{actual}, but spec_sha256 pins #{pinned}. Review the " <>
            "provider's change, re-check the declarations, then update the pin."
        )

      {:ok, spec} ->
        dsl_state
        |> Info.operations()
        |> Enum.flat_map(&problems(&1, spec, path))
        |> case do
          [] -> :ok
          [{op, message} | _] -> fail(dsl_state, [:operations, :operation, op.name], message)
        end
    end
  end

  defp problems(%Operation{} = op, spec, path) do
    if Spec.endpoint?(spec, op.method, op.path) do
      for %Param{in: :query, type: {:array, _}} = p <- op.params,
          array = Spec.query_array(spec, op.method, op.path, Param.wire_name(p)),
          message = mismatch(op, p, array, path),
          do: {op, message}
    else
      [{op, "#{op.method |> to_string() |> String.upcase()} #{op.path} is not in #{path}."}]
    end
  end

  defp mismatch(op, p, %{style: style}, path) when style != "form" do
    "#{op.name}: param #{inspect(p.name)} is `style: #{style}` in #{path}; only a " <>
      "`style: form` list can be sent. Declare the param as a scalar the caller formats " <>
      "the spec's way, or drop it."
  end

  defp mismatch(op, %Param{explode: declared} = p, %{explode: explode}, path)
       when declared != explode do
    "#{op.name}: param #{inspect(p.name)} declares `explode: #{declared}`, but #{path} says " <>
      "`explode: #{explode}`. Declare what the spec says."
  end

  defp mismatch(_op, _p, _array, _path), do: nil

  defp fail(dsl_state, path, message) do
    {:error,
     DslError.exception(
       module: Verifier.get_persisted(dsl_state, :module),
       path: path,
       message: message
     )}
  end
end
