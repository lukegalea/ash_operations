defmodule AshOperations.Request do
  @moduledoc """
  Builds a transport request for a declared operation from the action's
  arguments: path placeholders filled (each value exactly one encoded path
  segment), query parameters under their provider names, and a JSON or
  multipart body.

  An argument that cannot be put on the wire returns `{:error, {code, message}}`
  and nothing is built. `code` names the argument, never its value:
  `"invalid_path_param:<name>"`, `"invalid_query_param:<name>"` or
  `"invalid_part:<name>"`. The generated action puts it in the error's
  `provider_code`.
  """

  alias AshOperations.{Operation, Param, Transport}

  @spec build(Operation.t(), map()) ::
          {:ok, Transport.request()} | {:error, {code :: String.t(), message :: String.t()}}
  def build(%Operation{} = operation, arguments) do
    with {:ok, path} <- fill_path(operation, arguments),
         {:ok, query} <- query(operation, arguments),
         {:ok, body} <- body(operation, arguments) do
      {:ok, %{method: operation.method, path: path, query: query, body: body}}
    end
  end

  defp fill_path(%Operation{path: path} = operation, arguments) do
    by_name = Map.new(operation.params, &{Atom.to_string(&1.name), &1})

    Operation.placeholder_regex()
    |> Regex.split(path, include_captures: true)
    |> Enum.reduce_while({:ok, []}, fn segment, {:ok, acc} ->
      case fill_segment(segment, by_name, arguments) do
        {:ok, part} -> {:cont, {:ok, [part | acc]}}
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, parts} -> {:ok, parts |> Enum.reverse() |> Enum.join()}
      error -> error
    end
  end

  defp fill_segment(segment, by_name, arguments) do
    with [name] <- Regex.run(Operation.placeholder_regex(), segment, capture: :all_but_first),
         :error <- path_segment(Map.get(arguments, by_name[name].name)) do
      {:error, {"invalid_path_param:#{name}", "invalid value for path param #{name}"}}
    else
      nil -> {:ok, segment}
      {:ok, encoded} -> {:ok, encoded}
    end
  end

  # One value is exactly one segment: `/` is encoded and dot segments refused,
  # so an argument can never walk the request to another endpoint.
  defp path_segment(value) when is_binary(value) and value not in ["", ".", ".."],
    do: {:ok, URI.encode(value, &URI.char_unreserved?/1)}

  defp path_segment(value) when is_integer(value), do: {:ok, Integer.to_string(value)}
  defp path_segment(_), do: :error

  defp query(%Operation{params: params}, arguments) do
    params
    |> Enum.filter(&(&1.in == :query))
    |> Enum.reduce_while({:ok, []}, fn p, {:ok, acc} ->
      case query_values(p, Map.get(arguments, p.name)) do
        {:ok, values} ->
          {:cont, {:ok, [Enum.map(values, &{Param.wire_name(p), &1}) | acc]}}

        {:error, why} ->
          {:halt,
           {:error,
            {"invalid_query_param:#{p.name}", "invalid value for query param #{p.name}: #{why}"}}}
      end
    end)
    |> case do
      {:ok, pairs} -> {:ok, pairs |> Enum.reverse() |> Enum.concat()}
      error -> error
    end
  end

  # `explode: false` (OpenAPI `style: form, explode: false`): a list is one key whose
  # elements the transport joins with a comma it does not encode, instead of one
  # repeated key per element, so the list is handed over as a list. An element
  # holding a comma is refused: on the wire it would read as two elements. That holds
  # even though `AshOperations.Http` encodes it as `%2C`: a provider that decodes the
  # query before splitting still reads two (see `Http`'s `query_value/1`).
  #
  # A `nil` element is refused for any list: it has no wire form (it would go out as
  # `"nil"`). Ash refuses one when casting unless the param allows `nil_items?`. An
  # omitted argument (`nil` itself) sends nothing.
  defp query_values(_param, []), do: {:ok, []}

  defp query_values(param, items) when is_list(items) do
    if Enum.any?(items, &is_nil/1),
      do: {:error, "an element is nil"},
      else: list_values(param, Enum.map(items, &scalar/1))
  end

  defp query_values(_param, value), do: {:ok, value |> List.wrap() |> Enum.map(&scalar/1)}

  defp list_values(%Param{explode: false}, values) do
    if Enum.any?(values, &String.contains?(&1, ",")),
      do: {:error, "an element contains the separator"},
      else: {:ok, [values]}
  end

  defp list_values(_param, values), do: {:ok, values}

  defp body(%Operation{request: :none}, _arguments), do: {:ok, nil}

  defp body(%Operation{request: :json, params: params}, arguments) do
    {:ok,
     {:json,
      for %Param{in: :body} = p <- params, not is_nil(Map.get(arguments, p.name)), into: %{} do
        {Param.wire_name(p), json_value(Map.get(arguments, p.name))}
      end}}
  end

  defp body(%Operation{request: :multipart, params: params}, arguments) do
    params
    |> Enum.filter(&(&1.in == :part and not is_nil(Map.get(arguments, &1.name))))
    |> Enum.reduce_while({:ok, []}, fn p, {:ok, acc} ->
      case part(Map.get(arguments, p.name)) do
        {:ok, value} ->
          {:cont, {:ok, [{Param.wire_name(p), value} | acc]}}

        :error ->
          {:halt,
           {:error, {"invalid_part:#{p.name}", "invalid value for multipart part #{p.name}"}}}
      end
    end)
    |> case do
      {:ok, parts} -> {:ok, {:multipart, Enum.reverse(parts)}}
      error -> error
    end
  end

  defp part(value) when is_binary(value), do: {:ok, value}

  defp part(%{content: content, filename: filename} = file)
       when is_binary(content) and is_binary(filename) do
    {:ok,
     {content,
      filename: filename, content_type: Map.get(file, :content_type, "application/octet-stream")}}
  end

  defp part(%{"content" => content, "filename" => filename} = file),
    do: part(%{content: content, filename: filename, content_type: file["content_type"]})

  defp part(_), do: :error

  defp scalar(value) when is_binary(value), do: value
  defp scalar(value) when is_boolean(value), do: to_string(value)
  defp scalar(value) when is_atom(value), do: Atom.to_string(value)
  defp scalar(value) when is_integer(value), do: Integer.to_string(value)
  defp scalar(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp scalar(%Date{} = value), do: Date.to_iso8601(value)
  defp scalar(%Decimal{} = value), do: Decimal.to_string(value, :normal)
  defp scalar(value), do: to_string(value)

  defp json_value(value) when is_boolean(value) or is_nil(value), do: value
  defp json_value(value) when is_atom(value), do: Atom.to_string(value)
  defp json_value(%DateTime{} = value), do: DateTime.to_iso8601(value)
  defp json_value(%Date{} = value), do: Date.to_iso8601(value)
  # Jason would write a Decimal as a string; providers expect a number. A raw
  # fragment keeps every digit (no float on the way out).
  defp json_value(%Decimal{} = value), do: Jason.Fragment.new(Decimal.to_string(value, :normal))
  defp json_value(value) when is_list(value), do: Enum.map(value, &json_value/1)

  defp json_value(value) when is_map(value) and not is_struct(value),
    do: Map.new(value, fn {k, v} -> {to_string(k), json_value(v)} end)

  defp json_value(value), do: value
end
