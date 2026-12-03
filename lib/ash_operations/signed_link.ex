defmodule AshOperations.SignedLink do
  @moduledoc """
  Fetches a file from a provider's signed storage link.

  Providers often answer with a link instead of the bytes: a presigned S3 URL, a signed Google
  Cloud Storage URL. That link is not one of the provider's operations. It is storage, it is
  not in the provider's spec, it carries its own signature, and it must **never** receive the
  provider's credential. So it is not fetched through a transport (`AshOperations.Http`): it is
  fetched here, with no credentials and no headers of ours, and the caller says which links it
  trusts.

  `fetch/2` refuses before any request a link that is not `https` or that the caller's
  `allowed?` refuses. It follows no redirect and retries nothing (retries belong to the
  caller's job). The body is streamed into memory under `max_bytes`.

  **The link, its query and the bytes are never logged.** Errors carry only an atom, not an
  `AshOperations.Error`, since there is no declared operation, provider or credential to name:

  - `:untrusted_host`: not `https`, not a URL, or refused by `allowed?`.
  - `:output_too_large`: the body passed `max_bytes`.
  - `:expired`: storage refused the link (400, 401, 403, 404); ask the provider for a new one.
  - `:download_failed`: any other status or failure, a redirect included.

  The caller's telemetry `event` carries `byte_size` and `status` only.

      AshOperations.SignedLink.fetch(url,
        allowed?: &match?(%URI{host: "storage.googleapis.com", path: "/my-bucket/" <> _}, &1),
        max_bytes: 25_000_000,
        event: [:my_app, :acme, :report_link]
      )
  """

  @type error :: :untrusted_host | :output_too_large | :expired | :download_failed

  @type option ::
          {:allowed?, (URI.t() -> boolean())}
          | {:max_bytes, pos_integer()}
          | {:event, [atom()]}
          | {:req_options, keyword()}

  @doc """
  Fetches the file `url` points to. `opts` (all required but `req_options`):

  - `:allowed?`: whether the parsed link may be fetched (its host, its bucket).
  - `:max_bytes`: the largest body accepted.
  - `:event`: the telemetry event to report on.
  - `:req_options`: more request options (tests put a `Req.Test` plug here). They cannot replace
    the ones `fetch/2` sets, so they cannot turn redirects or retries back on or lift the byte cap.
  """
  @spec fetch(term(), [option()]) :: {:ok, binary()} | {:error, error()}
  def fetch(url, opts) when is_binary(url) do
    with :ok <- trusted(URI.parse(url), Keyword.fetch!(opts, :allowed?)) do
      url |> request(opts) |> outcome(Keyword.fetch!(opts, :event))
    end
  end

  def fetch(_other, _opts), do: {:error, :untrusted_host}

  defp trusted(%URI{scheme: "https", host: host} = uri, allowed?) when is_binary(host) do
    if allowed?.(uri), do: :ok, else: {:error, :untrusted_host}
  end

  defp trusted(_uri, _allowed?), do: {:error, :untrusted_host}

  defp request(url, opts) do
    max = Keyword.fetch!(opts, :max_bytes)

    options =
      Keyword.merge(Keyword.get(opts, :req_options, []),
        url: url,
        method: :get,
        redirect: false,
        retry: false,
        receive_timeout: 60_000,
        decode_body: false,
        compressed: false,
        into: &collect(&1, &2, max)
      )

    try do
      Req.request(Req.new(options))
    rescue
      _ -> {:error, :download_failed}
    end
  end

  defp collect({:data, data}, {req, resp}, max) do
    size = Req.Response.get_private(resp, :signed_link_size, 0) + byte_size(data)
    buffer = Req.Response.get_private(resp, :signed_link_buffer, [])

    if size > max do
      {:halt, {req, Req.Response.put_private(resp, :signed_link_over, true)}}
    else
      resp =
        resp
        |> Req.Response.put_private(:signed_link_size, size)
        |> Req.Response.put_private(:signed_link_buffer, [data | buffer])

      {:cont, {req, resp}}
    end
  end

  defp outcome({:ok, %Req.Response{} = resp}, event) do
    cond do
      Req.Response.get_private(resp, :signed_link_over, false) ->
        report(event, nil, resp.status)
        {:error, :output_too_large}

      resp.status == 200 ->
        body =
          resp
          |> Req.Response.get_private(:signed_link_buffer, [])
          |> Enum.reverse()
          |> IO.iodata_to_binary()

        report(event, byte_size(body), 200)
        {:ok, body}

      resp.status in [400, 401, 403, 404] ->
        report(event, nil, resp.status)
        {:error, :expired}

      true ->
        report(event, nil, resp.status)
        {:error, :download_failed}
    end
  end

  defp outcome(_error, event) do
    report(event, nil, nil)
    {:error, :download_failed}
  end

  defp report(event, bytes, status),
    do: :telemetry.execute(event, %{byte_size: bytes || 0}, %{status: status})
end
