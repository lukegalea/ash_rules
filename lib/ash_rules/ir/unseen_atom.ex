# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.Ir.UnseenAtom do
  @moduledoc """
  The runtime value of an `:atom` fact with no `one_of` whose name is not an
  atom on this node.

  `AshRules.Ir.Fact.decode_value/2` decodes runtime fact values, and never makes
  an atom: a string that names an existing atom becomes that atom, and any other
  string becomes `%AshRules.Ir.UnseenAtom{name: string}`.

  Such a value cannot equal any value in a decoded or compiled bundle, because a
  bundle's atoms exist already. So it evaluates exactly as a fresh atom would:

    * it is present, so `has` with another value does not match, `neg` matches,
      and absence semantics never apply to it;
    * two unseen values with the same name are equal, so a variable bound to
      one matches the other;
    * `AshRules.Facts.prepare/2` turns it into the atom when the atom exists by
      the time the facts are evaluated (a bundle decoded after the facts, say),
      looking each name up once, so every fact in one evaluation spells a name
      the same way;
    * messages render it as its name, it sorts among atoms by its name, and it
      encodes to JSON as its name, as an atom does.
  """

  defstruct [:name]

  @type t() :: %__MODULE__{name: String.t()}

  @doc """
  The atom named `name` if it exists, or an unseen value. Never makes an atom.
  """
  @spec from_string(String.t()) :: atom() | t()
  def from_string(name) when is_binary(name) do
    String.to_existing_atom(name)
  rescue
    ArgumentError -> %__MODULE__{name: name}
  end

  @doc "The atom for an unseen value whose atom now exists, or the value unchanged."
  @spec resolve(term()) :: term()
  def resolve(%__MODULE__{name: name}), do: from_string(name)
  def resolve(value), do: value

  defimpl String.Chars do
    def to_string(%{name: name}), do: name
  end

  defimpl Jason.Encoder do
    def encode(%{name: name}, opts), do: Jason.Encode.string(name, opts)
  end
end
