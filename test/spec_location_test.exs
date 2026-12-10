defmodule AshOperations.SpecLocationTest do
  @moduledoc """
  A `spec` may name a file under another application's `priv` directory with a
  `{:priv, otp_app, path}` tuple — how a package vendors a provider spec.
  """

  use ExUnit.Case, async: true

  @sha "3691644230e72c39bd86380b12abde1059ec1e3aa855668dbc3b09c1eecd0c94"
  @location ~s({:priv, :ash_operations, "test/acme_widgets.openapi.json"})

  test "Spec.resolve turns the tuple into the priv path and passes a string through" do
    path = AshOperations.Spec.resolve({:priv, :ash_operations, "test/acme_widgets.openapi.json"})

    assert path ==
             Path.join(:code.priv_dir(:ash_operations), "test/acme_widgets.openapi.json")

    assert AshOperations.Spec.resolve("a/b.json") == "a/b.json"
  end

  test "Spec.load reads the priv location" do
    assert {:ok, %{sha256: @sha}} =
             AshOperations.Spec.load({:priv, :ash_operations, "test/acme_widgets.openapi.json"})
  end

  test "a resource pinning the tuple compiles, and Info.spec returns what was declared" do
    module = :"Elixir.OperationsPrivSpecFixture#{System.unique_integer([:positive])}"

    code = """
    defmodule #{inspect(module)} do
      use Ash.Resource,
        domain: nil,
        validate_domain_inclusion?: false,
        extensions: [AshOperations]

      resource do
        require_primary_key? false
      end

      operations do
        provider :fixture
        transport AshOperations.Test.Transport
        spec #{@location}
        spec_sha256 "#{@sha}"

        operation :list_files do
          method :get
          path "/files"
        end
      end
    end
    """

    {_result, diagnostics} =
      Code.with_diagnostics(fn ->
        try do
          Code.compile_string(code)
        after
          :code.purge(module)
          :code.delete(module)
        end
      end)

    assert diagnostics == [],
           "expected a clean compile, got: #{inspect(diagnostics)}"

    assert AshOperations.Info.spec(module) == {:priv, :ash_operations, "test/acme_widgets.openapi.json"}
  end
end
