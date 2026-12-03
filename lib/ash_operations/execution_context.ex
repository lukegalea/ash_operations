defmodule AshOperations.ExecutionContext do
  @moduledoc """
  The execution context a call is made in: `:live`, `:scenario`, `:eval` or `:shadow`.

  Only a `:live` call goes to the provider. In any other context the call is answered by
  the section's declared `stub`, or refused with reason `:effect_refused`.

  | Context | What it is |
  |---|---|
  | `:live` | real work, with real effects |
  | `:scenario` | a what-if over a declared hypothetical |
  | `:shadow` | a candidate run beside live work, to compare |
  | `:eval` | a candidate run over fixtures |

  The code that starts the work sets it, in the action's context, and every call that work
  makes carries it on:

      Provider.Api.list_files(%{}, actor: actor, context: %{execution_context: :live})

  ## Never assumed live

  A missing context is not `:live`. Neither is a value outside the four, nor one that is
  not a value at all (`%Ash.NotLoaded{}`, `%Ash.ForbiddenField{}`, any other struct, or an
  `{:error, _}` from a lookup). Each of those is refused, even when a stub is declared, so a
  host that has not yet set the context where its live work starts finds out at the first
  call rather than by a call that should not have gone out.
  """

  @contexts [:live, :scenario, :eval, :shadow]

  @typedoc "An execution context."
  @type t :: :live | :scenario | :eval | :shadow

  @typedoc "Why a context could not be used."
  @type problem :: :missing | :unknown | :unreadable

  @doc "The four contexts, `:live` first."
  @spec values() :: [t()]
  def values, do: @contexts

  @doc """
  Reads the context from an action's context map, at `execution_context`.

  An atom must be one of the four; a string must be one of their names (job args arrive as
  JSON, so they hold strings). A string is compared with the four names, never made an atom.
  """
  @spec read(map()) :: {:ok, t()} | {:error, problem()}
  def read(context) when is_map(context), do: cast(Map.get(context, :execution_context))

  defp cast(nil), do: {:error, :missing}
  defp cast(context) when context in @contexts, do: {:ok, context}
  defp cast(%_{}), do: {:error, :unreadable}
  defp cast({:error, _reason}), do: {:error, :unreadable}

  defp cast(context) when is_binary(context) do
    case Enum.find(@contexts, &(Atom.to_string(&1) == context)) do
      nil -> {:error, :unknown}
      found -> {:ok, found}
    end
  end

  defp cast(_context), do: {:error, :unknown}
end
