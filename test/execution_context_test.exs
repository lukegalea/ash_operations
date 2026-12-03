defmodule AshOperations.ExecutionContextTest do
  @moduledoc """
  Only live calls go out. A call reads its execution context from the action's context
  (`context: %{execution_context: ...}`). Outside `:live` it is answered by the section's
  declared `stub`, or refused. A context that is missing, unknown or unreadable is refused,
  stub or not: it is never assumed live.

  The refusals come first. In every one of them nothing reaches the transport, the stub or
  the disclosure gate.
  """

  use ExUnit.Case, async: true

  alias AshOperations.{Error, ExecutionContext}
  alias AshOperations.Test.{Hooks, HooksTransport, Transport, Widgets}

  # Widgets declares a stub; Hooks does not.

  setup do
    test_pid = self()

    Req.Test.stub(Transport, fn conn ->
      send(test_pid, :sent)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, ~s({"id":"from-the-network"}))
    end)

    Req.Test.stub(HooksTransport, fn conn ->
      send(test_pid, :sent)

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(200, "{}")
    end)

    :ok
  end

  defp get_widget(opts), do: Widgets.get_widget(%{widget_id: "w1"}, [authorize?: false] ++ opts)

  defp create_widget(opts),
    do: Widgets.create_widget(%{name: "w", disclosure_ref: "ok"}, [authorize?: false] ++ opts)

  defp peek(opts), do: Hooks.peek(%{destination: "a"}, [authorize?: false] ++ opts)

  defp refused(result) do
    assert {:error, error} = result
    assert %Error{reason: :effect_refused} = error = Error.unwrap(error)
    error
  end

  defp assert_nothing_left do
    refute_received :sent
    refute_received {:stubbed, _, _}
    refute_received {:gate, _}
    refute_received {:config_call, _}
  end

  describe "a missing context is refused, never assumed live" do
    test "no execution_context in the action's context" do
      error = refused(get_widget([]))

      assert error.provider_code == "execution_context_missing"
      assert error.execution_context == nil
      assert error.provider == :widgets
      assert error.operation == :get_widget
      assert {:ok, _} = Ecto.UUID.cast(error.correlation_id)
      assert_nothing_left()
    end

    test "an explicit nil" do
      error = refused(get_widget(context: %{execution_context: nil}))
      assert error.provider_code == "execution_context_missing"
      assert_nothing_left()
    end

    test "a declared stub does not stand in for a missing context" do
      refused(get_widget(context: %{correlation_id: Ecto.UUID.generate()}))
      assert_nothing_left()
    end

    test "on a provider without a stub" do
      assert refused(peek([])).provider_code == "execution_context_missing"
      assert_nothing_left()
    end

    test "before the disclosure gate is asked" do
      assert refused(create_widget([])).provider_code == "execution_context_missing"
      assert_nothing_left()
    end
  end

  describe "an unknown context is refused" do
    for value <- [
          :sandbox,
          :operational,
          "LIVE",
          "Live",
          " live",
          "sandbox",
          "",
          1,
          true,
          [],
          %{}
        ] do
      test "#{inspect(value)}" do
        error = refused(get_widget(context: %{execution_context: unquote(Macro.escape(value))}))

        assert error.provider_code == "execution_context_unknown"
        assert error.execution_context == nil
        assert_nothing_left()
      end
    end

    test "on a provider without a stub" do
      error = refused(peek(context: %{execution_context: :sandbox}))
      assert error.provider_code == "execution_context_unknown"
      assert_nothing_left()
    end

    test "the value is never made an atom" do
      name = "no_such_context_#{System.unique_integer([:positive])}"
      refused(get_widget(context: %{execution_context: name}))
      assert_raise ArgumentError, fn -> String.to_existing_atom(name) end
    end
  end

  describe "an errored or unreadable context is refused" do
    for value <- [
          %Ash.NotLoaded{field: :execution_context, type: :attribute},
          %Ash.ForbiddenField{field: :execution_context, type: :attribute},
          {:error, :lookup_failed},
          %RuntimeError{message: "boom"}
        ] do
      test "#{inspect(value)}" do
        error = refused(get_widget(context: %{execution_context: unquote(Macro.escape(value))}))

        assert error.provider_code == "execution_context_unreadable"
        assert error.execution_context == nil
        assert_nothing_left()
      end
    end

    test "on a provider without a stub" do
      error = refused(peek(context: %{execution_context: {:error, :lookup_failed}}))
      assert error.provider_code == "execution_context_unreadable"
      assert_nothing_left()
    end
  end

  describe "outside :live with no stub declared" do
    for context <- [:scenario, :eval, :shadow, "scenario", "eval", "shadow"] do
      test "#{inspect(context)} is refused" do
        error = refused(peek(context: %{execution_context: unquote(context)}))

        assert error.provider_code == "not_live"
        assert Atom.to_string(error.execution_context) == to_string(unquote(context))
        assert error.provider == :hooks
        assert Exception.message(error) =~ "execution_context=#{unquote(context)}"
        assert_nothing_left()
      end
    end
  end

  describe "outside :live with a declared stub" do
    for context <- [:scenario, :eval, :shadow] do
      test "#{inspect(context)} is answered by the stub, and nothing is sent" do
        assert {:ok, %{"id" => "w1", "stubbed" => true}} =
                 get_widget(context: %{execution_context: unquote(context)})

        assert_received {:stubbed, request, meta}
        assert request.path == "/widgets/w1"
        assert meta.execution_context == unquote(context)
        assert meta.operation == :get_widget
        assert {:ok, _} = Ecto.UUID.cast(meta.correlation_id)
        refute_received :sent
      end
    end

    test "a context given as a string is read as the same context" do
      assert {:ok, %{"stubbed" => true}} = get_widget(context: %{execution_context: "eval"})
      assert_received {:stubbed, _request, %{execution_context: :eval}}
      refute_received :sent
    end

    test "the caller's correlation id names the stubbed call" do
      id = Ecto.UUID.generate()
      assert {:ok, _} = get_widget(context: %{execution_context: :eval, correlation_id: id})
      assert_received {:stubbed, _request, %{correlation_id: ^id}}
    end

    test "the stub's typed error is the call's error" do
      assert {:error, error} =
               Widgets.get_widget(%{widget_id: "missing"},
                 authorize?: false,
                 context: %{execution_context: :scenario}
               )

      assert Error.reason(error) == :not_found
      refute_received :sent
    end

    test "the disclosure gate is still asked, and its refusal reaches nothing" do
      assert {:error, error} =
               Widgets.create_widget(%{name: "w", disclosure_ref: "refuse"},
                 authorize?: false,
                 context: %{execution_context: :eval}
               )

      assert %Error{reason: :disclosure_refused} = Error.unwrap(error)
      assert_received {:gate, %{disclosure_ref: "refuse"}}
      refute_received {:stubbed, _, _}
      refute_received :sent

      assert {:ok, %{"stubbed" => true}} = create_widget(context: %{execution_context: :eval})
      assert_received {:gate, %{disclosure_ref: "ok"}}
    end

    test "a request that cannot be built is refused before the stub" do
      assert {:error, error} =
               Widgets.get_widget(%{widget_id: ".."},
                 authorize?: false,
                 context: %{execution_context: :eval}
               )

      assert Error.reason(error) == :bad_request
      refute_received {:stubbed, _, _}
    end
  end

  describe ":live is unchanged" do
    for context <- [:live, "live"] do
      test "#{inspect(context)} goes to the transport, never the stub" do
        assert {:ok, %{"id" => "from-the-network"}} =
                 get_widget(context: %{execution_context: unquote(context)})

        assert_received :sent
        refute_received {:stubbed, _, _}
      end
    end

    test "on a provider without a stub" do
      assert {:ok, %{}} = peek(context: %{execution_context: :live})
      assert_received :sent
      assert_received {:config_call, _call}
    end
  end

  describe "ExecutionContext.read/1" do
    test "the four contexts, live first" do
      assert ExecutionContext.values() == [:live, :scenario, :eval, :shadow]
    end

    test "reads a context map" do
      assert ExecutionContext.read(%{execution_context: :shadow}) == {:ok, :shadow}
      assert ExecutionContext.read(%{execution_context: "scenario"}) == {:ok, :scenario}
      assert ExecutionContext.read(%{}) == {:error, :missing}
      assert ExecutionContext.read(%{execution_context: nil}) == {:error, :missing}
      assert ExecutionContext.read(%{execution_context: :other}) == {:error, :unknown}
      assert ExecutionContext.read(%{execution_context: {:error, :x}}) == {:error, :unreadable}

      assert ExecutionContext.read(%{execution_context: %Ash.NotLoaded{}}) ==
               {:error, :unreadable}
    end
  end
end
