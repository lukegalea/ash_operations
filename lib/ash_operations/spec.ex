defmodule AshOperations.Spec do
  @moduledoc """
  A vendored OpenAPI 3.x JSON document, read at compile time.

  The file is pinned by sha-256 rather than by its `info.version`: providers
  often leave that at a placeholder, and the sha is what proves the bytes the
  declarations were checked against are the bytes in the repository.

  Each endpoint is indexed with its array query params: their `style` and
  effective `explode`. The path item's `parameters` apply to every operation
  under it, and an operation's own param of the same name replaces one of
  them. Local `$ref`s (`#/components/...`) are followed; any other `$ref` is
  left unread, so the param it names is not indexed. Nor is a param described
  by `content` rather than `schema`, or one whose schema reaches an array only
  through `allOf`, `oneOf` or `anyOf`. A param that is not indexed is not
  judged.
  """

  alias AshOperations.Operation

  @methods ~w(get post put patch delete)

  @type query_array :: %{style: String.t(), explode: boolean()}

  @type t :: %{
          sha256: String.t(),
          endpoints: %{{atom(), String.t()} => %{String.t() => query_array()}}
        }

  @doc """
  Read and index a spec file. A string path is relative to the current
  directory (the project root); a `{:priv, otp_app, path}` tuple names the file
  under that application's `priv` directory, so a package can vendor its spec.
  """
  @spec load(String.t() | {:priv, otp_app :: atom(), Path.t()}) ::
          {:ok, t()} | {:error, String.t()}
  def load({:priv, otp_app, path}), do: load(resolve({:priv, otp_app, path}))

  def load(path) do
    with {:ok, bytes} <- read(path),
         {:ok, doc} <- decode(path, bytes) do
      {:ok, %{sha256: sha256(bytes), endpoints: endpoints(doc)}}
    end
  end

  @doc """
  The path of a spec location: a string passes through; a `{:priv, otp_app,
  path}` tuple resolves to the file under that application's `priv` directory.
  """
  @spec resolve(String.t() | {:priv, atom(), Path.t()}) :: Path.t()
  def resolve({:priv, otp_app, path}), do: Path.join(:code.priv_dir(otp_app), path)
  def resolve(path) when is_binary(path), do: path

  @doc "Lowercase hex sha-256 of some bytes."
  def sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  @doc "Whether the spec publishes `method` on a path of this shape."
  def endpoint?(%{endpoints: endpoints}, method, path),
    do: Map.has_key?(endpoints, {method, Operation.path_shape(path)})

  @doc """
  How the spec sends the array query param `name` (its wire name) on `method`
  and a path of this shape, or nil when it does not list one as an array.
  """
  @spec query_array(t(), atom(), String.t(), String.t()) :: query_array() | nil
  def query_array(%{endpoints: endpoints}, method, path, name) do
    endpoints
    |> Map.get({method, Operation.path_shape(path)}, %{})
    |> Map.get(name)
  end

  defp read(path) do
    case File.read(path) do
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> {:error, "cannot read spec #{path}: #{:file.format_error(reason)}"}
    end
  end

  defp decode(path, bytes) do
    case Jason.decode(bytes) do
      {:ok, %{"paths" => paths} = doc} when is_map(paths) -> {:ok, doc}
      {:ok, _} -> {:error, "spec #{path} has no `paths` object"}
      {:error, _} -> {:error, "spec #{path} is not valid JSON"}
    end
  end

  defp endpoints(%{"paths" => paths} = doc) do
    for {path, item} <- paths,
        is_map(item),
        {method, op} <- item,
        method in @methods,
        into: %{} do
      {{String.to_existing_atom(method), Operation.path_shape(path)}, query_arrays(doc, item, op)}
    end
  end

  defp query_arrays(doc, item, op) do
    (list(item["parameters"]) ++ list(is_map(op) && op["parameters"]))
    |> Enum.map(&resolve(doc, &1))
    |> Enum.filter(&match?(%{"name" => name, "in" => "query"} when is_binary(name), &1))
    # Later wins: the operation's own param replaces the path item's.
    |> Map.new(&{&1["name"], &1})
    |> Enum.filter(fn {_name, param} -> array?(resolve(doc, param["schema"])) end)
    |> Map.new(fn {name, param} -> {name, serialization(param)} end)
  end

  # OpenAPI: `style` defaults to `form` for a query param, and `explode` to true for
  # `form` and false for every other style.
  defp serialization(param) do
    style = if is_binary(param["style"]), do: param["style"], else: "form"
    explode = if is_boolean(param["explode"]), do: param["explode"], else: style == "form"
    %{style: style, explode: explode}
  end

  # Only a schema that says `type: array` itself; `allOf`/`oneOf`/`anyOf` are not opened.
  defp array?(%{"type" => "array"}), do: true
  defp array?(%{"type" => types}) when is_list(types), do: "array" in types
  defp array?(_schema), do: false

  defp list(value) when is_list(value), do: value
  defp list(_value), do: []

  # A local reference chain is followed a few steps, so a cycle cannot hang the
  # compiler; what is left unresolved is simply not indexed.
  defp resolve(doc, value, hops \\ 8)

  defp resolve(doc, %{"$ref" => "#/" <> pointer}, hops) when hops > 0 do
    target =
      pointer
      |> String.split("/")
      |> Enum.reduce(doc, fn
        key, %{} = node -> Map.get(node, unescape(key))
        _key, _leaf -> nil
      end)

    resolve(doc, target, hops - 1)
  end

  defp resolve(_doc, %{"$ref" => _}, _hops), do: nil
  defp resolve(_doc, value, _hops), do: value

  # JSON Pointer (RFC 6901): `~1` is `/`, `~0` is `~`, in that order.
  defp unescape(key), do: key |> String.replace("~1", "/") |> String.replace("~0", "~")
end
