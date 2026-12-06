defmodule AshOperations.CorrelationTest do
  @moduledoc """
  A call names itself: `meta.correlation_id` (a UUID, beside `meta.call`, never taken from it)
  is on the request's telemetry and on every error, whichever way the call ends, and the
  provider's `x-request-id` is on the stop event and the error.
  """

  use ExUnit.Case, async: true

  alias AshOperations.Error
  alias AshOperations.Test.{Hooks, HooksTransport, Transport, Widgets}

  @stub Transport

  defp attach(prefix) do
    id = "corr-#{System.unique_integer([:positive])}"
    test_pid = self()

    :telemetry.attach_many(
      id,
      for(event <- [:start, :stop, :exception], do: prefix ++ [event]),
      fn event, _m, metadata, _ ->
        # Handlers are global and tests run concurrently: keep only this test's own calls.
        if self() == test_pid, do: send(test_pid, {:telemetry, List.last(event), metadata})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(id) end)
  end

  defp json(conn, status, raw, headers \\ []) do
    conn = Plug.Conn.put_resp_content_type(conn, "application/json")
    conn = Enum.reduce(headers, conn, fn {k, v}, c -> Plug.Conn.put_resp_header(c, k, v) end)
    Plug.Conn.send_resp(conn, status, raw)
  end

  defp uuid?(value), do: match?({:ok, _}, Ecto.UUID.cast(value))

  describe "success" do
    test "start and stop carry the same generated correlation id, and the stop the request id" do
      attach([:operations_test, :request])

      Req.Test.stub(@stub, fn conn ->
        json(conn, 200, ~s({"id":"w1"}), [{"x-request-id", "req-abc"}])
      end)

      assert {:ok, _} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert_received {:telemetry, :start, %{correlation_id: id}}
      assert uuid?(id)
      assert_received {:telemetry, :stop, %{correlation_id: ^id, request_id: "req-abc"}}
    end

    test "a response without a request id leaves it nil" do
      attach([:operations_test, :request])
      Req.Test.stub(@stub, fn conn -> json(conn, 200, ~s({"id":"w1"})) end)

      assert {:ok, _} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert_received {:telemetry, :stop, %{request_id: nil}}
    end

    test "each call has its own id" do
      attach([:operations_test, :request])
      Req.Test.stub(@stub, fn conn -> json(conn, 200, ~s({"id":"w1"})) end)

      assert {:ok, _} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert {:ok, _} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert_received {:telemetry, :stop, %{correlation_id: first}}
      assert_received {:telemetry, :stop, %{correlation_id: second}}
      assert first != second
    end

    test "the caller's own id names the call" do
      attach([:operations_test, :request])
      Req.Test.stub(@stub, fn conn -> json(conn, 200, ~s({"id":"w1"})) end)
      mine = Ecto.UUID.generate()

      assert {:ok, _} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live, correlation_id: mine}
               )

      assert_received {:telemetry, :start, %{correlation_id: ^mine}}
      assert_received {:telemetry, :stop, %{correlation_id: ^mine}}
    end
  end

  describe "every outcome is joinable" do
    test "a provider error carries the call's id and the provider's request id" do
      attach([:operations_test, :request])
      Req.Test.stub(@stub, fn conn -> json(conn, 404, ~s({"code":"NOT_FOUND"})) end)

      assert {:error, error} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{reason: :not_found, correlation_id: id} = Error.unwrap(error)
      assert uuid?(id)
      assert_received {:telemetry, :stop, %{correlation_id: ^id, reason: :not_found}}
    end

    test "a response header names the request of an error the classifier did not" do
      Req.Test.stub(@stub, fn conn ->
        json(conn, 404, ~s({"code":"NOT_FOUND"}), [{"x-request-id", "req-404"}])
      end)

      assert {:error, error} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{request_id: "req-404"} = Error.unwrap(error)
    end

    test "a call nothing answered still has the id" do
      attach([:operations_test, :request])
      Req.Test.stub(@stub, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

      assert {:error, error} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{reason: :transport, correlation_id: id, request_id: nil} = Error.unwrap(error)
      assert_received {:telemetry, :stop, %{correlation_id: ^id, request_id: nil}}
    end

    test "a transport's refusal before anything is sent carries the id" do
      attach([:operations_test, :hooks])
      Req.Test.stub(HooksTransport, fn _conn -> flunk("nothing may be sent") end)

      assert {:error, error} =
               Hooks.deliver(%{destination: "unknown", event: "e1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{reason: :not_configured, correlation_id: id} = Error.unwrap(error)
      assert_received {:telemetry, :stop, %{correlation_id: ^id}}
    end

    test "a disclosure refusal sends nothing and carries the id" do
      Req.Test.stub(@stub, fn _conn -> flunk("nothing may be sent") end)

      assert {:error, error} =
               Widgets.create_widget(%{name: "w", disclosure_ref: "refuse"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{reason: :disclosure_refused, correlation_id: id} = Error.unwrap(error)
      assert uuid?(id)
    end

    test "arguments that cannot build a request carry the id" do
      assert {:error, error} =
               Widgets.get_widget(%{widget_id: ".."},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert %Error{reason: :bad_request, correlation_id: id} = Error.unwrap(error)
      assert uuid?(id)
    end

    test "the message names the correlation id" do
      Req.Test.stub(@stub, fn conn -> json(conn, 404, ~s({})) end)

      assert {:error, error} =
               Widgets.get_widget(%{widget_id: "w1"},
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      %Error{correlation_id: id} = unwrapped = Error.unwrap(error)
      assert Exception.message(unwrapped) =~ "correlation_id=#{id}"
    end
  end

  describe "a correlation id from the context that is not a UUID" do
    for {label, value} <- [
          {"a name", "ada@example.test"},
          {"an empty string", ""},
          {"an integer", 42},
          {"nil", nil}
        ] do
      test "#{label} fails the call and sends nothing" do
        Req.Test.stub(@stub, fn _conn -> flunk("nothing may be sent") end)

        assert {:error, error} =
                 Widgets.get_widget(%{widget_id: "w1"},
                   authorize?: false,
                   context: %{
                     execution_context: :live,
                     correlation_id: unquote(Macro.escape(value))
                   }
                 )

        unwrapped = Error.unwrap(error)
        assert %Error{reason: :bad_request, provider_code: "invalid_correlation_id"} = unwrapped
        refute inspect(unwrapped) =~ "ada@example.test"
        assert unwrapped.correlation_id == nil or uuid?(unwrapped.correlation_id)
      end
    end
  end

  describe "never from meta.call" do
    test "the id is beside the call, and the call's actor and tenant stay out of telemetry and errors" do
      attach([:operations_test, :hooks])
      Req.Test.stub(HooksTransport, fn conn -> Plug.Conn.send_resp(conn, 500, "") end)
      actor = %{id: "actor-pii-1", email: "ada@example.test"}

      assert {:error, error} =
               Hooks.deliver(%{destination: "a", event: "e1"},
                 actor: actor,
                 tenant: "tenant-pii-1",
                 authorize?: false,
                 context: %{execution_context: :live}
               )

      assert_received {:config_call, call}
      refute Map.has_key?(call, :correlation_id)
      refute Map.has_key?(call, :request_id)

      assert_received {:telemetry, :stop, metadata}
      unwrapped = Error.unwrap(error)

      for text <- [inspect(metadata), inspect(unwrapped), Exception.message(unwrapped)] do
        refute text =~ "ada@example.test"
        refute text =~ "actor-pii-1"
        refute text =~ "tenant-pii-1"
      end

      assert uuid?(unwrapped.correlation_id)
      assert metadata.correlation_id == unwrapped.correlation_id
    end
  end
end
