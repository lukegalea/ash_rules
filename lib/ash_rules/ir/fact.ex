# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.Ir.Fact do
  @moduledoc """
  One entry of a fact schema: what a predicate means, what shape its value has,
  and what absence of the fact means.

  * `type` — `:atom`, `:boolean`, `:string`, `:integer`, `:float`, `:number`,
    `:date`, `:utc_datetime` or `:any`. Fact values are type-checked against it
    at evaluation time and rule predicates against it at compile time.
  * `one_of` — for `:atom` facts, the closed vocabulary of allowed values.
  * `cardinality` — `:one` (the only supported value in 0.1): one value per
    subject-predicate pair. Enforcing it is the fact producer's duty; the
    schema declares it so consumers know what to expect.
  * `missing` — absence semantics:
      * `:false` — absence counts as the value `false`, and the absence is
        reported in the result's missing facts (an auditor wants to know that
        "no data" became "false").
      * `:unknown` — absence makes every rule probing the fact `:unknown`;
        never silently false.
      * `:no_fact` — absence is an expected, meaningful state: probes behave
        like `:false` but the absence is not reported as a data gap.
  * `sensitive?` — the value is PII or a secret; hosts should treat it
    accordingly when persisting results.
  * `tenant_scoped?` — values differ per tenant; bundles must not hard-code
    them.
  * `dependencies` — other predicates expected alongside this one.

  ## Decoding values

  A value arrives as decoded JSON in two places, and only one of them may make
  atoms:

    * **Bundle admission** (`decode_literal/2`, called by `AshRules.Ir.decode/1`):
      a predicate literal of an `:atom` fact with no `one_of` is vocabulary the
      bundle introduces, and becomes an atom through `open_name/1`.
    * **Runtime fact values** (`decode_value/2`): never make an atom. A value of
      an `:atom` fact with `one_of` resolves to the declared atom, and a string
      outside `one_of` is refused. A value of an `:atom` fact without `one_of`
      becomes the existing atom of that name, or else an
      `AshRules.Ir.UnseenAtom`, which no bundle value can equal. Evaluation
      results are the same as if the value had been made an atom: a fact with
      such a value is present with another value (so `has` on it does not match,
      `neg` does, and it is never missing), and two equal values bound to one
      variable still match.
  """

  alias AshRules.Ir.UnseenAtom

  defstruct [
    :name,
    :type,
    :one_of,
    :cardinality,
    :missing,
    :description,
    :source,
    :dependencies,
    :sensitive?,
    :tenant_scoped?,
    __spark_metadata__: nil
  ]

  @type value_type() ::
          :atom
          | :boolean
          | :string
          | :integer
          | :float
          | :number
          | :date
          | :utc_datetime
          | :any

  @type missing_semantics() :: false | :unknown | :no_fact

  @type cardinality() :: :one

  @type t() :: %__MODULE__{
          name: atom(),
          type: value_type(),
          one_of: [atom()] | nil,
          cardinality: cardinality(),
          missing: missing_semantics(),
          description: String.t() | nil,
          source: String.t() | nil,
          dependencies: [atom()],
          sensitive?: boolean(),
          tenant_scoped?: boolean()
        }

  @types [:atom, :boolean, :string, :integer, :float, :number, :date, :utc_datetime, :any]
  @missing_values [false, :unknown, :no_fact]
  @cardinalities [:one]

  # The closed vocabularies by their JSON spelling. Decoding looks a string up here and
  # never makes an atom of it.
  @type_names Map.new(@types, &{Atom.to_string(&1), &1})
  @missing_names Map.new(@missing_values, &{Atom.to_string(&1), &1})
  @cardinality_names Map.new(@cardinalities, &{Atom.to_string(&1), &1})

  @doc "The supported value types."
  @spec types() :: [value_type(), ...]
  def types, do: @types

  @doc "The supported absence semantics."
  @spec missing_values() :: [missing_semantics(), ...]
  def missing_values, do: @missing_values

  @doc "The supported cardinalities."
  @spec cardinalities() :: [cardinality(), ...]
  def cardinalities, do: @cardinalities

  @doc "Builds a fact entry with the house defaults (`missing: :false`)."
  @spec new(atom(), value_type(), keyword()) :: t()
  def new(name, type, opts \\ []) when is_atom(name) and type in @types do
    %__MODULE__{
      name: name,
      type: type,
      one_of: one_of(opts[:one_of]),
      cardinality: Keyword.get(opts, :cardinality, :one),
      missing: Keyword.get(opts, :missing, false),
      description: Keyword.get(opts, :description),
      source: Keyword.get(opts, :source),
      dependencies: List.wrap(Keyword.get(opts, :dependencies, [])),
      sensitive?: Keyword.get(opts, :sensitive?, false),
      tenant_scoped?: Keyword.get(opts, :tenant_scoped?, false)
    }
  end

  @doc "True if the value is a valid runtime value for this fact."
  @spec valid_value?(t(), term()) :: boolean()
  def valid_value?(%__MODULE__{type: type, one_of: one_of}, value) do
    type_ok?(type, value) and one_of_ok?(one_of, value)
  end

  @doc "True if the literal is a valid *compile-time* predicate value for this fact."
  @spec valid_literal?(t(), term()) :: boolean()
  def valid_literal?(%__MODULE__{} = fact, literal) do
    valid_value?(fact, literal)
  end

  @doc """
  Converts a decoded JSON runtime fact value to the fact's type. Never makes an
  atom, whatever the input.

  For an `:atom` fact:

    * given the fact entry and it declares `one_of`, a string that names a
      declared value resolves to that atom, and any other string is refused;
    * otherwise (no `one_of`, or only the type given), a string that names an
      existing atom becomes that atom, and any other string becomes an
      `AshRules.Ir.UnseenAtom`. It cannot equal any value in a decoded or
      compiled bundle, whose atoms exist already, and it evaluates exactly as a
      fresh atom would: present, unequal to every bundle value, and equal to
      another unseen value with the same name.

  Pass the fact entry rather than its type wherever the value comes from
  outside, so that `one_of` is checked here. `:date`/`:utc_datetime` values
  are parsed from ISO 8601. Anything already in shape passes through — the
  evaluators refuse what does not type-check.

  Bundle admission decodes predicate literals with `decode_literal/2` instead.
  """
  @spec decode_value(t() | value_type(), term()) :: {:ok, term()} | {:error, String.t()}
  def decode_value(%__MODULE__{type: :atom, one_of: one_of}, value)
      when is_list(one_of) and is_binary(value),
      do: resolve_one_of(one_of, value)

  def decode_value(%__MODULE__{type: type}, value), do: decode_value(type, value)

  def decode_value(:atom, value) when is_binary(value), do: {:ok, UnseenAtom.from_string(value)}

  def decode_value(:date, value) when is_binary(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> {:ok, date}
      {:error, _reason} -> {:error, "not an ISO 8601 date: #{inspect(value)}"}
    end
  end

  def decode_value(:utc_datetime, value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, datetime, _offset} -> {:ok, datetime}
      {:error, _reason} -> {:error, "not an ISO 8601 datetime: #{inspect(value)}"}
    end
  end

  def decode_value(_type, value), do: {:ok, value}

  @doc """
  Converts a predicate literal to the fact's type, while admitting a bundle.

  The same as `decode_value/2`, except that the value of an `:atom` fact with no
  `one_of` is part of the vocabulary the bundle introduces, and becomes an atom
  through `open_name/1`. Only the IR codec calls this, on bundle admission
  (`AshRules.Ir.decode/1`); runtime fact values go through `decode_value/2`.
  """
  @spec decode_literal(t() | value_type(), term()) :: {:ok, term()} | {:error, String.t()}
  def decode_literal(%__MODULE__{type: :atom, one_of: nil}, value) when is_binary(value),
    do: decode_literal(:atom, value)

  def decode_literal(%__MODULE__{} = fact, value), do: decode_value(fact, value)
  def decode_literal(:atom, value) when is_binary(value), do: {:ok, open_name(value)}
  def decode_literal(type, value), do: decode_value(type, value)

  @doc "The JSON object form, for the codec and canonical hashing."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = fact) do
    base = %{
      "name" => Atom.to_string(fact.name),
      "type" => Atom.to_string(fact.type),
      "cardinality" => Atom.to_string(fact.cardinality),
      "missing" => Atom.to_string(fact.missing),
      "dependencies" => Enum.map(fact.dependencies, &Atom.to_string/1),
      "sensitive?" => fact.sensitive?,
      "tenant_scoped?" => fact.tenant_scoped?
    }

    base
    |> put_if("one_of", fact.one_of && Enum.map(fact.one_of, &Atom.to_string/1))
    |> put_if("description", fact.description)
    |> put_if("source", fact.source)
  end

  @doc "Decodes the JSON object form, validating type and semantics names."
  @spec from_json(map()) :: {:ok, t()} | {:error, String.t()}
  #
  # `type`, `cardinality` and `missing` are closed sets, looked up by name. The
  # fact's name, its `one_of` values and its dependencies are the vocabulary the
  # bundle introduces, and become atoms through `open_name/1`.
  def from_json(%{"name" => name, "type" => type} = json) when is_binary(name) do
    with {:ok, type} <- closed_member("type", type, @type_names, @types),
         {:ok, cardinality} <-
           closed_member(
             "cardinality",
             json["cardinality"] || "one",
             @cardinality_names,
             @cardinalities
           ),
         {:ok, missing} <-
           closed_member("missing", json["missing"] || "false", @missing_names, @missing_values),
         :ok <- validate_one_of(json["one_of"]),
         :ok <- validate_names("dependencies", json["dependencies"] || []) do
      {:ok,
       %__MODULE__{
         name: open_name(name),
         type: type,
         one_of: json["one_of"] && Enum.map(json["one_of"], &open_name/1),
         cardinality: cardinality,
         missing: missing,
         description: json["description"],
         source: json["source"],
         dependencies: Enum.map(json["dependencies"] || [], &open_name/1),
         sensitive?: truthy(json["sensitive?"]),
         tenant_scoped?: truthy(json["tenant_scoped?"])
       }}
    end
  end

  def from_json(_), do: {:error, "a fact schema entry must have name and type"}

  defp one_of(nil), do: nil
  defp one_of(values), do: List.wrap(values)

  defp type_ok?(:atom, %UnseenAtom{}), do: true
  defp type_ok?(:atom, value), do: is_atom(value) and not is_boolean(value)
  defp type_ok?(:boolean, value), do: is_boolean(value)
  defp type_ok?(:string, value), do: is_binary(value)
  defp type_ok?(:integer, value), do: is_integer(value)
  defp type_ok?(:float, value), do: is_float(value)
  defp type_ok?(:number, value), do: is_number(value)
  defp type_ok?(:date, value), do: is_struct(value, Date)
  defp type_ok?(:utc_datetime, value), do: is_struct(value, DateTime)
  defp type_ok?(:any, _value), do: true

  defp one_of_ok?(nil, _value), do: true
  defp one_of_ok?(one_of, value), do: Enum.member?(one_of, value)

  defp resolve_one_of(one_of, value) do
    case Enum.find(one_of, &(Atom.to_string(&1) == value)) do
      nil ->
        {:error,
         "value #{inspect(value)} is outside one_of #{inspect(one_of)}. " <>
           "Use one of the declared values"}

      atom ->
        {:ok, atom}
    end
  end

  defp closed_member(field, value, names, values) do
    cond do
      is_binary(value) and is_map_key(names, value) -> {:ok, Map.fetch!(names, value)}
      is_atom(value) and value in values -> {:ok, value}
      true -> {:error, "#{field} #{inspect(value)} is not one of #{inspect(values)}"}
    end
  end

  @doc false
  # The one place the codec makes an atom from an open name, reached only while
  # admitting a bundle: a fact name, a `one_of` value or a dependency
  # (`from_json/1`); a variable name, or a predicate name when no fact schema is
  # given (`AshRules.Ir.Predicate.from_json/2`); and a predicate literal of an
  # `:atom` fact with no `one_of` (`decode_literal/2`). These are the vocabulary a
  # bundle introduces, so no allow-list exists to look them up in, and requiring
  # them to be atoms already would make decoding depend on which modules a node
  # has loaded. Admission is a trusted control-plane boundary (the bundle is
  # signed via its content hash). Runtime fact values never reach here: they go
  # through `decode_value/2`.
  @spec open_name(String.t()) :: atom()
  def open_name(value) when is_binary(value), do: String.to_atom(value)

  defp validate_one_of(nil), do: :ok

  defp validate_one_of(values) when is_list(values) do
    if Enum.all?(values, &is_binary/1) do
      :ok
    else
      {:error, "one_of must be a list of atom names"}
    end
  end

  defp validate_one_of(_), do: {:error, "one_of must be a list of atom names"}

  defp validate_names(_field, names) when is_list(names) do
    if Enum.all?(names, &is_binary/1), do: :ok, else: {:error, "predicate names must be strings"}
  end

  defp validate_names(field, _), do: {:error, "#{field} must be a list of predicate names"}

  defp truthy(nil), do: false
  defp truthy(value), do: value

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
