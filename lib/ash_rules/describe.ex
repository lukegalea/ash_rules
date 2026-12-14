# SPDX-FileCopyrightText: 2026 Luke Galea
# SPDX-License-Identifier: MIT

defmodule AshRules.Describe do
  @moduledoc """
  Rules in plain sentences, for the person who has to approve one.

  Computed from the rule and its fact schema, never written by a model, so what
  a person reads is what will run. Each fact is named by its `description`,
  quoted, so a description can be a question, a claim or a noun; a fact with
  none is named by its predicate.

  A rule says, in order: when it applies, when it is not met, and what it does
  when a fact is missing, which is the part a condition does not show:

      iex> schema = [
      ...>   AshRules.Ir.Fact.new(:active, :boolean, description: "The customer is active"),
      ...>   AshRules.Ir.Fact.new(:visits, :integer, missing: :unknown)
      ...> ]
      iex> rule =
      ...>   AshRules.Ir.Rule.new(
      ...>     id: "r",
      ...>     name: "r",
      ...>     applicability: [AshRules.Ir.Predicate.new(:has, :customer, :active, true)],
      ...>     failure_conditions: [AshRules.Ir.Predicate.new(:neg, :customer, :visits, 3)]
      ...>   )
      iex> AshRules.Describe.rule(rule, schema)
      [
        "Applies when \\"The customer is active\\" is true.",
        "Not met when \\"visits\\" is not 3.",
        "No data on \\"The customer is active\\" counts as false.",
        "Cannot be decided while there is no data on \\"visits\\"."
      ]

  ## Options

    * `:translate`: `(key, bindings, english -> sentence)` for a host in
      another language. `templates/0` is every key with its English. A
      predicate is translated before the sentence it is part of, and arrives in
      its bindings.
  """

  alias AshRules.Ir
  alias AshRules.Ir.Bundle
  alias AshRules.Ir.Fact
  alias AshRules.Ir.Predicate
  alias AshRules.Ir.Rule
  alias AshRules.Ir.Var

  @templates %{
    always: "Always applies.",
    applies: "Applies when %{conditions}.",
    not_met: "Not met when %{conditions}.",
    never_fails: "Is never not met.",
    unknown: "Cannot be decided while there is no data on %{fact}.",
    counts_as_false: "No data on %{fact} counts as false.",
    is: "%{fact} is %{value}",
    is_not: "%{fact} is not %{value}",
    has_any: "there is a value for %{fact}, called %{name}",
    of: "for %{subject}, %{condition}",
    and: "%{first} and %{last}"
  }

  @type schema :: [Fact.t()] | %{facts: [Fact.t()]}

  @doc "Every sentence and phrase this module can say, by key, in English."
  @spec templates() :: %{atom() => String.t()}
  def templates, do: @templates

  @doc "Each rule of a bundle, in order, as `{rule, sentences}`."
  @spec bundle(Bundle.t(), keyword()) :: [{Rule.t(), [String.t()]}]
  def bundle(%Bundle{rules: rules, fact_schema: schema}, opts \\ []),
    do: Enum.map(rules, &{&1, rule(&1, schema, opts)})

  @doc "One rule, as a list of sentences. See the module doc."
  @spec rule(Rule.t(), schema(), keyword()) :: [String.t()]
  def rule(%Rule{} = rule, schema, opts \\ []) do
    facts = facts(schema)

    applies =
      if rule.applicability == [],
        do: say(:always, [], opts),
        else: say(:applies, [conditions: conditions(rule.applicability, facts, opts)], opts)

    fails =
      if rule.failure_conditions == [],
        do: say(:never_fails, [], opts),
        else: say(:not_met, [conditions: conditions(rule.failure_conditions, facts, opts)], opts)

    [applies, fails | missing(rule, facts, opts)]
  end

  defp facts(%{facts: facts}), do: facts(facts)
  defp facts(facts) when is_list(facts), do: Map.new(facts, &{&1.name, &1})

  # `:no_fact` is an absence the author expects, so there is nothing to warn of.
  defp missing(rule, facts, opts) do
    used = rule |> Rule.predicates() |> Enum.map(&Ir.name(&1.name)) |> Enum.uniq()

    for name <- used,
        key = missing_key(facts[name]),
        do: say(key, [fact: fact(name, facts)], opts)
  end

  defp missing_key(%Fact{missing: :unknown}), do: :unknown
  defp missing_key(%Fact{missing: false}), do: :counts_as_false
  defp missing_key(_expected_or_undeclared), do: nil

  defp conditions(predicates, facts, opts) do
    predicates
    |> Enum.map(&condition(&1, facts, opts))
    |> Enum.reduce(fn next, said -> say(:and, [first: said, last: next], opts) end)
  end

  defp condition(%Predicate{} = predicate, facts, opts) do
    said = probe(predicate, fact(Ir.name(predicate.name), facts), opts)

    # A rule is about one subject unless it names another by a variable.
    case predicate.subject do
      %Var{name: name} -> say(:of, [subject: name, condition: said], opts)
      _subject -> said
    end
  end

  defp probe(%Predicate{op: :has, value: %Var{name: name}}, fact, opts),
    do: say(:has_any, [fact: fact, name: name], opts)

  defp probe(%Predicate{op: :has, value: value}, fact, opts),
    do: say(:is, [fact: fact, value: value(value)], opts)

  defp probe(%Predicate{op: :neg, value: value}, fact, opts),
    do: say(:is_not, [fact: fact, value: value(value)], opts)

  defp fact(name, facts) do
    case facts[name] do
      %Fact{description: description} when is_binary(description) and description != "" ->
        ~s("#{description}")

      _none ->
        ~s("#{String.replace(name, "_", " ")}")
    end
  end

  defp value(%Var{name: name}), do: name
  defp value(value) when is_binary(value), do: value
  defp value(value) when is_atom(value) or is_number(value), do: to_string(value)
  defp value(%module{} = value) when module in [Date, DateTime], do: to_string(value)
  defp value(value), do: inspect(value)

  defp say(key, bindings, opts) do
    bindings = Map.new(bindings)

    # One pass, so a description that holds a placeholder is left as written.
    english =
      Regex.replace(~r/%\{(\w+)\}/, Map.fetch!(@templates, key), fn whole, name ->
        Enum.find_value(bindings, whole, fn {bound, text} ->
          if Atom.to_string(bound) == name, do: text
        end)
      end)

    case opts[:translate] do
      nil -> english
      translate when is_function(translate, 3) -> translate.(key, bindings, english)
    end
  end
end
