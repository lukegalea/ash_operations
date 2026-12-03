defmodule AshOperations.SignedLinkTest do
  use ExUnit.Case, async: true

  alias AshOperations.SignedLink

  @url "https://files.example.com/bucket/report.pdf?Signature=test-signature"
  @event [:ash_operations, :test, :signed_link]

  defp opts(extra \\ []) do
    Keyword.merge(
      [
        allowed?: &match?(%URI{host: "files.example.com"}, &1),
        max_bytes: 100,
        event: @event,
        req_options: [plug: {Req.Test, __MODULE__}]
      ],
      extra
    )
  end

  defp stub(fun), do: Req.Test.stub(__MODULE__, fun)

  test "fetches the body, sends no credentials and logs no URL" do
    test = self()

    stub(fn conn ->
      send(test, {:headers, Map.new(conn.req_headers)})
      Plug.Conn.send_resp(conn, 200, "%PDF-1.7 body")
    end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, "%PDF-1.7 body"} = SignedLink.fetch(@url, opts())
      end)

    assert_receive {:headers, headers}
    refute Map.has_key?(headers, "authorization")
    refute Map.has_key?(headers, "x-api-key")
    refute log =~ "Signature"
    refute log =~ "files.example.com"
  end

  test "refuses a URL the caller does not allow, or one not https, before any request" do
    test = self()

    stub(fn conn ->
      send(test, :requested)
      Plug.Conn.send_resp(conn, 200, "x")
    end)

    assert {:error, :untrusted_host} = SignedLink.fetch("https://evil.example.com/x", opts())
    assert {:error, :untrusted_host} = SignedLink.fetch("http://files.example.com/x", opts())
    assert {:error, :untrusted_host} = SignedLink.fetch("files.example.com/x", opts())
    assert {:error, :untrusted_host} = SignedLink.fetch(nil, opts())
    refute_received :requested
  end

  test "a refused link is :expired, any other status :download_failed" do
    for status <- [400, 401, 403, 404] do
      stub(fn conn -> Plug.Conn.send_resp(conn, status, "") end)
      assert {:error, :expired} = SignedLink.fetch(@url, opts())
    end

    stub(fn conn -> Plug.Conn.send_resp(conn, 500, "") end)
    assert {:error, :download_failed} = SignedLink.fetch(@url, opts())
  end

  test "a redirect is not followed" do
    stub(fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "https://evil.example.com/")
      |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, :download_failed} = SignedLink.fetch(@url, opts())
  end

  test "a body over max_bytes is :output_too_large" do
    stub(fn conn -> Plug.Conn.send_resp(conn, 200, String.duplicate("x", 11)) end)
    assert {:error, :output_too_large} = SignedLink.fetch(@url, opts(max_bytes: 10))
  end

  test "the caller's req_options cannot turn redirects back on or lift the byte cap" do
    loose = opts(req_options: [plug: {Req.Test, __MODULE__}, redirect: true, into: :self])

    stub(fn
      %{host: "evil.example.com"} = conn ->
        Plug.Conn.send_resp(conn, 200, "elsewhere")

      conn ->
        conn
        |> Plug.Conn.put_resp_header("location", "https://evil.example.com/")
        |> Plug.Conn.send_resp(302, "")
    end)

    assert {:error, :download_failed} = SignedLink.fetch(@url, loose)

    stub(fn conn -> Plug.Conn.send_resp(conn, 200, String.duplicate("x", 101)) end)
    assert {:error, :output_too_large} = SignedLink.fetch(@url, loose)
  end

  test "telemetry on the caller's event carries the size and status only" do
    ref = :telemetry_test.attach_event_handlers(self(), [@event])
    stub(fn conn -> Plug.Conn.send_resp(conn, 200, "12345") end)

    assert {:ok, "12345"} = SignedLink.fetch(@url, opts())

    assert_receive {@event, ^ref, measurements, metadata}
    assert measurements == %{byte_size: 5}
    assert metadata == %{status: 200}
  end
end
