# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.Ir.Fact do
  @moduledoc """
  One entry of a fact schema: what a predicate means, what shape its value has,
  and what absence of the fact means.

  * `name` — the predicate name, a string. `new/3` and the DSL also accept an
    atom and convert it.
  * `type` — `:atom`, `:boolean`, `:string`, `:integer`, `:float`, `:number`,
    `:date`, `:utc_datetime` or `:any`. Fact values are type-checked against it
    at evaluation time and rule predicates against it at compile time.
    `:atom` means "a symbolic name, held as a string": its values are strings,
    and an atom given at an input edge (a DSL literal, a fact triple passed to
    `AshRules.Facts.prepare/2`) is converted with `Atom.to_string/1`. The type
    keeps its name so that the wire format and content hashes do not change.
  * `one_of` — for `:atom` and `:string` facts, the closed vocabulary of
    allowed values, as strings.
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
  * `dependencies` — other predicates expected alongside this one, as strings.

  Nothing here makes an atom: decoding keeps every open name and every value of
  an `:atom` fact a string.
  """

  alias AshRules.Ir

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
          name: String.t(),
          type: value_type(),
          one_of: [String.t()] | nil,
          cardinality: cardinality(),
          missing: missing_semantics(),
          description: String.t() | nil,
          source: String.t() | nil,
          dependencies: [String.t()],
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

  @doc """
  Builds a fact entry with the house defaults (`missing: :false`).

  The name, the `one_of` values and the dependencies may be atoms or strings, and
  are held as strings.
  """
  @spec new(atom() | String.t(), value_type(), keyword()) :: t()
  def new(name, type, opts \\ []) when (is_atom(name) or is_binary(name)) and type in @types do
    normalize(%__MODULE__{
      name: name,
      type: type,
      one_of: opts[:one_of] && List.wrap(opts[:one_of]),
      cardinality: Keyword.get(opts, :cardinality, :one),
      missing: Keyword.get(opts, :missing, false),
      description: Keyword.get(opts, :description),
      source: Keyword.get(opts, :source),
      dependencies: List.wrap(Keyword.get(opts, :dependencies, [])),
      sensitive?: Keyword.get(opts, :sensitive?, false),
      tenant_scoped?: Keyword.get(opts, :tenant_scoped?, false)
    })
  end

  @doc """
  Converts the open names of a fact entry given as atoms (its name, `one_of`
  values and dependencies) to strings. Idempotent; the DSL and
  `AshRules.Ir.Bundle.new/3` run every entry through it.
  """
  @spec normalize(t()) :: t()
  def normalize(%__MODULE__{} = fact) do
    %{
      fact
      | name: Ir.maybe_name(fact.name),
        one_of: fact.one_of && Enum.map(fact.one_of, &Ir.maybe_name/1),
        dependencies: Enum.map(fact.dependencies || [], &Ir.maybe_name/1)
    }
  end

  @doc """
  Converts a value given at an input edge to the fact's representation: for an
  `:atom` fact, an atom other than `nil`, `true` and `false` becomes its string.
  Every other value passes through unchanged, for `valid_value?/2` to judge.
  """
  @spec cast_value(t() | value_type(), term()) :: term()
  def cast_value(%__MODULE__{type: type}, value), do: cast_value(type, value)
  def cast_value(:atom, value), do: Ir.maybe_name(value)
  def cast_value(_type, value), do: value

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
  Converts a decoded JSON value (a runtime fact value, or a predicate literal on
  bundle admission) to the fact's type. Never makes an atom, whatever the input.

  The value of an `:atom` fact stays a string; an atom given here is converted to
  its string (`cast_value/2`). Given the fact entry and it declares `one_of`, a
  string outside it is refused. Pass the fact entry rather than its type wherever
  the value comes from outside, so that `one_of` is checked here.

  `:date`/`:utc_datetime` values are parsed from ISO 8601. Anything already in
  shape passes through — the evaluators refuse what does not type-check.
  """
  @spec decode_value(t() | value_type(), term()) :: {:ok, term()} | {:error, String.t()}
  def decode_value(%__MODULE__{type: type, one_of: one_of}, value) when is_list(one_of) do
    value = cast_value(type, value)

    if is_binary(value) and value not in one_of do
      {:error,
       "value #{inspect(value)} is outside one_of #{inspect(one_of)}. " <>
         "Use one of the declared values"}
    else
      decode_value(type, value)
    end
  end

  def decode_value(%__MODULE__{type: type}, value), do: decode_value(type, value)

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

  def decode_value(type, value), do: {:ok, cast_value(type, value)}

  @doc "The JSON object form, for the codec and canonical hashing."
  @spec to_json(t()) :: map()
  def to_json(%__MODULE__{} = fact) do
    base = %{
      "name" => Ir.name(fact.name),
      "type" => Atom.to_string(fact.type),
      "cardinality" => Atom.to_string(fact.cardinality),
      "missing" => Atom.to_string(fact.missing),
      "dependencies" => Enum.map(fact.dependencies, &Ir.name/1),
      "sensitive?" => fact.sensitive?,
      "tenant_scoped?" => fact.tenant_scoped?
    }

    base
    |> put_if("one_of", fact.one_of && Enum.map(fact.one_of, &Ir.maybe_name/1))
    |> put_if("description", fact.description)
    |> put_if("source", fact.source)
  end

  @doc "Decodes the JSON object form, validating type and semantics names."
  @spec from_json(map()) :: {:ok, t()} | {:error, String.t()}
  #
  # `type`, `cardinality` and `missing` are closed sets, looked up by name. The
  # fact's name, its `one_of` values and its dependencies are open names, and stay
  # strings.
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
         name: name,
         type: type,
         one_of: json["one_of"],
         cardinality: cardinality,
         missing: missing,
         description: json["description"],
         source: json["source"],
         dependencies: json["dependencies"] || [],
         sensitive?: truthy(json["sensitive?"]),
         tenant_scoped?: truthy(json["tenant_scoped?"])
       }}
    end
  end

  def from_json(_), do: {:error, "a fact schema entry must have name and type"}

  defp type_ok?(:atom, value), do: is_binary(value)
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

  defp closed_member(field, value, names, values) do
    cond do
      is_binary(value) and is_map_key(names, value) -> {:ok, Map.fetch!(names, value)}
      is_atom(value) and value in values -> {:ok, value}
      true -> {:error, "#{field} #{inspect(value)} is not one of #{inspect(values)}"}
    end
  end

  defp validate_one_of(nil), do: :ok

  defp validate_one_of(values) when is_list(values) do
    if Enum.all?(values, &is_binary/1) do
      :ok
    else
      {:error, "one_of must be a list of strings"}
    end
  end

  defp validate_one_of(_), do: {:error, "one_of must be a list of strings"}

  defp validate_names(_field, names) when is_list(names) do
    if Enum.all?(names, &is_binary/1), do: :ok, else: {:error, "predicate names must be strings"}
  end

  defp validate_names(field, _), do: {:error, "#{field} must be a list of predicate names"}

  defp truthy(nil), do: false
  defp truthy(value), do: value

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)
end
